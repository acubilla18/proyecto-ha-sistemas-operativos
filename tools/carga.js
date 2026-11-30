'use strict';
// Generador de carga HTTP sin dependencias. Se ejecuta dentro de Node en Docker.
const http = require('node:http');
const { performance } = require('node:perf_hooks');
const address = process.argv[2] || 'http://172.28.0.10/item/1';
const duration = Number(process.argv[3] || 20);
const concurrency = Number(process.argv[4] || 10);
if (!Number.isFinite(duration) || duration <= 0 || !Number.isInteger(concurrency) || concurrency < 1 || concurrency > 1000) {
  console.error('Duración o concurrencia inválida'); process.exit(1);
}
const start = performance.now();
const deadline = start + duration * 1000;
const latencies = [];
const status = {};
let completed = 0, errors = 0, active = 0;
const agent = new http.Agent({ keepAlive: true, maxSockets: concurrency });
function request() {
  if (performance.now() >= deadline) { if (active === 0) finish(); return; }
  active++;
  const t0 = performance.now();
  let done = false;
  const finishRequest = (code) => {
    if (done) return;
    done = true; active--; completed++;
    latencies.push((performance.now() - t0) / 1000);
    status[code] = (status[code] || 0) + 1;
    if (!(Number(code) >= 200 && Number(code) < 300)) errors++;
    setImmediate(request);
  };
  const req = http.get(address, { agent, timeout: 10000 }, res => {
    res.resume(); res.on('end', () => finishRequest(String(res.statusCode)));
    res.on('error', () => finishRequest('response_error'));
  });
  req.on('timeout', () => req.destroy(new Error('timeout')));
  req.on('error', () => finishRequest('connection_error'));
}
let emitted = false;
function finish() {
  if (emitted) return; emitted = true; agent.destroy();
  latencies.sort((a,b) => a-b);
  const p99 = latencies.length ? latencies[Math.ceil(latencies.length * .99) - 1] : null;
  const seconds = (performance.now() - start) / 1000;
  process.stdout.write(JSON.stringify({completed, errors, seconds, rps: completed / seconds, p99_s: p99, status}) + '\n');
}
for (let i=0; i<concurrency; i++) request();
