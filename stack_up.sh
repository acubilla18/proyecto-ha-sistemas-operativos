#!/usr/bin/env bash
# stack_up.sh - despliega el stack completo. Uso: APP_REPLICAS=2 ./stack_up.sh
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
APP_REPLICAS=${APP_REPLICAS:-2}
case "$APP_REPLICAS" in 1|2|3) ;; *) echo "APP_REPLICAS debe ser 1, 2 o 3" >&2; exit 1 ;; esac
WORKERS=${WORKERS:-2}
UV_POOL=${UV_THREADPOOL_SIZE:-4}

echo "[1/6] comprobando conflictos"
for c in lb assets app1 app2 app3 app4 redis-primary redis-replica sentinel1 sentinel2 sentinel3 mysql-primary mysql-replica db-proxy; do
  if docker container inspect "$c" >/dev/null 2>&1; then
    echo "ERROR: ya existe el contenedor $c. No se modificó; revise el conflicto." >&2; exit 1
  fi
done
if docker network inspect "$NET" >/dev/null 2>&1; then
  echo "ERROR: la red $NET ya existe. No se modificó; revise el conflicto." >&2; exit 1
fi
for v in redis-primary-data redis-replica-data mysql-primary-data mysql-replica-data; do
  if docker volume inspect "$v" >/dev/null 2>&1; then
    echo "ERROR: ya existe el volumen $v. No se modificó; revise el conflicto." >&2; exit 1
  fi
done

echo "[2/6] red"
docker network create --label proyecto-ha.owner=proyecto-ha --subnet "$SUBNET" "$NET" >/dev/null

echo "[3/6] cache (Redis HA) y BD (MySQL HA)"
bash ./cache_up.sh
bash ./db_up.sh

echo "[4/6] assets"
mkdir -p assets
if [ ! -f assets/f001.bin ]; then
  for i in $(seq -w 1 100); do head -c 1048576 /dev/urandom > "assets/f$i.bin"; done
fi
docker run -d --label proyecto-ha.owner=proyecto-ha --name assets --network "$NET" --ip "$IP_ASSETS" $LIM_ASSETS \
  -v "$ROOT/assets:/usr/share/nginx/html:ro" \
  -v "$ROOT/conf/assets.conf:/etc/nginx/nginx.conf:ro" nginx:1.27-alpine >/dev/null

echo "[5/6] app x$APP_REPLICAS"
docker build -q -t ha-app:1 app >/dev/null
for n in $(seq 1 "$APP_REPLICAS"); do
  docker run -d --label proyecto-ha.owner=proyecto-ha --name "app$n" --network "$NET" --ip "$(app_ip "$n")" $LIM_APP \
    -e WORKERS="$WORKERS" -e UV_THREADPOOL_SIZE="$UV_POOL" \
    -e SENTINELS="$IP_S1:26379,$IP_S2:26379,$IP_S3:26379" -e REDIS_MASTER=mymaster \
    -e DB_HOST="$IP_DBX" ha-app:1 >/dev/null
done

echo "[6/6] LB (nginx)"
{
  echo "worker_processes ${LB_WORKERS:-2};"     # explícito: 'auto' lee las CPUs del host, no el cgroup
  echo "events { worker_connections 4096; }"
  echo "http {"
  echo "  access_log off;"
  echo "  upstream app {"
  for n in $(seq 1 "$APP_REPLICAS"); do
    echo "    server $(app_ip "$n"):3000 max_fails=1 fail_timeout=5s;"
  done
  echo "    keepalive 32;"
  echo "  }"
  cat <<EOF
  server {
    listen 80;
    location /static/ { proxy_pass http://$IP_ASSETS:80; }
    location / {
      proxy_pass http://app;
      proxy_http_version 1.1;
      proxy_set_header Connection "";
      proxy_connect_timeout 1s;
      proxy_read_timeout 5s;
      proxy_next_upstream error timeout http_502 http_503 http_504;
      proxy_next_upstream_tries 3;
    }
  }
}
EOF
} > "$RUN/lb.conf"
docker run -d --label proyecto-ha.owner=proyecto-ha --name lb --network "$NET" --ip "$IP_LB" $LIM_LB -p 8080:80 \
  -v "$RUN/lb.conf:/etc/nginx/nginx.conf:ro" nginx:1.27-alpine >/dev/null

echo "Esperando a que la aplicación responda..."
ready=0
for i in $(seq 1 60); do
  if curl -fsS --max-time 2 http://127.0.0.1:8080/health >/dev/null 2>&1; then ready=1; break; fi
  sleep 1
done
[ "$ready" = 1 ] || { echo "ERROR: el endpoint de salud no respondió" >&2; exit 1; }
echo "Estado:"; curl -fsS http://127.0.0.1:8080/health; echo
echo "Consulta de prueba:"; curl -fsS --max-time 15 http://127.0.0.1:8080/item/1; echo
echo "Stack arriba con $APP_REPLICAS réplicas."
