#!/usr/bin/env bash
# Fotografía del laboratorio Linux; no modifica servicios ni límites.
set -u
cd "$(dirname "$0")"; source lib/common.sh
out="$RES/baseline_$(ts).txt"
{
  echo "== Datos del entorno =="
  date -Is; uname -a; printf 'Usuario: '; id -un
  echo '== Recursos =='; nproc; free -h; df -h; df -i
  echo '== Contenedores =='; docker ps -a --filter label=proyecto-ha.owner=proyecto-ha --format 'table {{.Names}}\t{{.Status}}'
  echo '== Procesos e hilos =='
  for c in lb assets app1 app2 redis-primary redis-replica sentinel1 sentinel2 sentinel3 mysql-primary mysql-replica db-proxy; do
    pid=$(docker inspect -f '{{.State.Pid}}' "$c" 2>/dev/null || true)
    [ -n "$pid" ] && [ "$pid" != 0 ] || continue
    printf '\n--- %s (PID %s) ---\n' "$c" "$pid"
    ps -L -p "$pid" -o pid,tid,comm,psr,%cpu 2>&1
    printf 'Hilos del proceso principal: '; ls "/proc/$pid/task" 2>/dev/null | wc -l
    docker top "$c" 2>&1
  done
  echo '== Almacenamiento =='; lsblk -o NAME,TYPE,SIZE,ROTA,MOUNTPOINT
  for f in /sys/block/*/queue/scheduler; do printf '%s: ' "$f"; cat "$f"; done
  echo '== Estadísticas de E/S =='
  if command -v iostat >/dev/null 2>&1; then iostat -dx 1 2; else echo 'iostat no disponible'; fi
  echo '== Memoria de página =='; grep -E '^(Cached|Dirty|Writeback):' /proc/meminfo
  echo '== Redis Sentinel =='; docker exec sentinel1 redis-cli -p 26379 --raw sentinel get-master-addr-by-name mymaster
  echo '== Redis roles =='
  for c in redis-primary redis-replica; do printf '%s: ' "$c"; docker exec "$c" redis-cli --raw ROLE 2>/dev/null | head -1; done
  echo '== MySQL semisíncrono y rol =='
  docker exec -e MYSQL_PWD="$MYSQL_ROOT_PW" mysql-replica mysql -uroot -e "SELECT @@server_uuid, @@read_only; SHOW STATUS LIKE 'Rpl_semi_sync%';" 2>&1
  echo '== HTTP =='; curl -sS -m 10 -w '\nHTTP %{http_code} tiempo=%{time_total}s\n' http://127.0.0.1:8080/item/1
  echo '== Eventos OOM accesibles sin sudo =='
  dmesg 2>&1 | grep -iE 'out of memory|killed process|operation not permitted' | tail -20 || true
} > "$out" 2>&1
printf 'Fotografía guardada en %s\n' "$out"
if bash ./snap.sh baseline_cgroups; then :; else echo 'No se completó el registro de cgroups.' >&2; fi
