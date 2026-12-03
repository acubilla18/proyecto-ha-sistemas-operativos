'use strict';
const cluster = require('node:cluster');
const http = require('node:http');
const crypto = require('node:crypto');

const WORKERS = parseInt(process.env.WORKERS || '2', 10);   // explícito: os.cpus() NO respeta el límite del cgroup
const PORT = parseInt(process.env.PORT || '3000', 10);

if (cluster.isPrimary) {
  for (let i = 0; i < WORKERS; i++) cluster.fork();
  cluster.on('exit', (w) => {
    console.error(`worker ${w.process.pid} terminó, relanzando`);
    cluster.fork();
  });
} else {
  const Redis = require('ioredis');
  const mysql = require('mysql2/promise');

  const sentinels = (process.env.SENTINELS || '').split(',').filter(Boolean)
    .map((s) => { const [host, port] = s.split(':'); return { host, port: parseInt(port, 10) }; });

  const redis = new Redis({
    sentinels,
    name: process.env.REDIS_MASTER || 'mymaster',
    commandTimeout: 300,            // si Redis no responde rápido, caemos a MySQL
    maxRetriesPerRequest: 1,
    retryStrategy: (n) => Math.min(n * 100, 1000),
  });
  redis.on('error', () => {});      // no tumbar el worker por errores de Redis

  const pool = mysql.createPool({
    host: process.env.DB_HOST, port: 3306,
    user: process.env.DB_USER || 'app', password: process.env.DB_PASS || 'apppw',
    database: process.env.DB_NAME || 'appdb',
    connectionLimit: parseInt(process.env.DB_POOL || '10', 10),
    connectTimeout: 2000, enableKeepAlive: true, allowPublicKeyRetrieval: true,
  });

  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  async function q(sql, params, tries = 8) {          // tolera ~2.4 s de failover de BD
    for (let i = 0; i < tries; i++) {
      try { return await pool.query(sql, params); }
      catch (e) { if (i === tries - 1) throw e; await sleep(300); }
    }
  }

  const json = (res, code, obj) => {
    res.writeHead(code, { 'content-type': 'application/json' });
    res.end(JSON.stringify(obj));
  };

  const server = http.createServer(async (req, res) => {
    try {
      const url = new URL(req.url, 'http://x');
      const parts = url.pathname.split('/').filter(Boolean);

      if (url.pathname === '/health') {
        return json(res, 200, { ok: true, host: process.env.HOSTNAME, pid: process.pid });
      }
      if (url.pathname === '/cpu') {                   // carga de CPU pura (ms configurable)
        const ms = parseInt(url.searchParams.get('ms') || '20', 10);
        const end = Date.now() + ms; let x = 0;
        while (Date.now() < end) x += Math.sqrt(Math.random());
        return json(res, 200, { burned_ms: ms });
      }
      if (url.pathname === '/hash') {                  // usa el threadpool de libuv (pbkdf2 asíncrono)
        const it = parseInt(url.searchParams.get('it') || '50000', 10);
        crypto.pbkdf2('pw', 'salt', it, 32, 'sha256', (err, key) =>
          err ? json(res, 500, { err: String(err) }) : json(res, 200, { h: key.toString('hex').slice(0, 8) }));
        return;
      }
      if (parts[0] === 'item' && parts[1] && req.method === 'GET') {   // cache-aside
        const id = parseInt(parts[1], 10);
        const key = `item:${id}`;
        try {
          const hit = await redis.get(key);
          if (hit) return json(res, 200, { src: 'cache', ...JSON.parse(hit) });
        } catch (_) { /* Redis caído o lento: degradar a MySQL */ }
        const [rows] = await q('SELECT id, payload FROM items WHERE id = ?', [id]);
        if (!rows.length) return json(res, 404, { error: 'not found' });
        redis.set(key, JSON.stringify(rows[0]), 'EX', 60).catch(() => {});
        return json(res, 200, { src: 'db', ...rows[0] });
      }
      if (parts[0] === 'dbitem' && parts[1] && req.method === 'GET') {  // lectura directa a MySQL (sin cache), para sondeos de failover de BD
        const [rows] = await q('SELECT id, payload FROM items WHERE id = ?', [parseInt(parts[1], 10)]);
        return rows.length ? json(res, 200, { src: 'db', ...rows[0] }) : json(res, 404, { error: 'not found' });
      }
      if (parts[0] === 'item' && parts[1] && req.method === 'PUT') {   // escritura idempotente
        const id = parseInt(parts[1], 10);
        await q('INSERT INTO items (id, payload) VALUES (?, ?) ON DUPLICATE KEY UPDATE payload = VALUES(payload)',
          [id, `w-${Date.now()}`]);
        redis.del(`item:${id}`).catch(() => {});
        return json(res, 200, { ok: true, id });
      }
      return json(res, 404, { error: 'ruta desconocida' });
    } catch (e) {
      return json(res, 500, { error: String(e.message || e) });
    }
  });
  server.listen(PORT, '0.0.0.0');
}
