#!/usr/bin/env bash
# Ensayo manual: detiene un componente del laboratorio. No restaura la topología.
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
case ${1:-} in app|redis|db) tipo=$1;; *) echo 'Uso: ./falla.sh app|redis|db' >&2; exit 2;; esac
[ "$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' lb 2>/dev/null)" = proyecto-ha ] || { echo 'No se encontró el balanceador de este proyecto.' >&2; exit 1; }
mkdir -p "$RES"
registro="$RES/falla_${tipo}_$(ts).txt"
exec > >(tee "$registro") 2>&1
printf 'Experimento: %s\nInicio: %s\n' "$tipo" "$(date -Is)"
printf 'Antes del fallo se recomienda ejecutar sondeo.sh en otra terminal.\n'
ids=''
if [ "$tipo" = db ]; then
  # Una tanda de escrituras confirmadas se comprueba en la réplica promovida.
  base=$((10000000000 + $(date +%s) * 100))
  for i in $(seq 1 10); do
    id=$((base+i))
    if curl -fsS -m 8 -X PUT "http://127.0.0.1:8080/item/$id" >/dev/null; then ids="${ids:+$ids,}$id"; else echo "Escritura $id no confirmada; se detiene el experimento." >&2; exit 1; fi
  done
  echo "IDs confirmados antes del fallo: $ids"
fi
case "$tipo" in app) target=app1;; redis) target=redis-primary;; db) target=mysql-primary;; esac
label=$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' "$target" 2>/dev/null || true)
[ "$label" = proyecto-ha ] || { echo "El contenedor $target no pertenece al proyecto." >&2; exit 1; }
old=''
if [ "$tipo" = redis ]; then
  old=$(docker exec sentinel1 redis-cli -p 26379 --raw sentinel get-master-addr-by-name mymaster | head -n 1)
  [ "$old" = "$IP_RP" ] || { echo 'El primario Redis ya cambió; no se repite el fallo.' >&2; exit 1; }
fi
start=$(now)
echo "T0=$start; deteniendo $target"
docker stop -t 5 "$target" >/dev/null
ready=0
for i in $(seq 1 120); do
  case "$tipo" in
    app) curl -fsS -m 2 http://127.0.0.1:8080/health >/dev/null 2>&1 && ready=1 || true;;
    redis)
      new=$(docker exec sentinel1 redis-cli -p 26379 --raw sentinel get-master-addr-by-name mymaster 2>/dev/null | head -n1 || true)
      if [ "$new" = "$IP_RR" ] && docker exec redis-replica redis-cli --raw role 2>/dev/null | head -n1 | grep -qx master; then ready=1; fi;;
    db)
      val=$(mx mysql-replica -N -e 'SELECT @@global.read_only' 2>/dev/null || true)
      if [ "$val" = 0 ]; then
        uuid_replica=$(mx mysql-replica -N -e 'SELECT @@server_uuid' 2>/dev/null || true)
        uuid_proxy=$(docker exec -e MYSQL_PWD="$APP_PW" mysql-replica mysql --connect-timeout=2 -h "$IP_DBX" -u "$APP_USER" -D "$APP_DB" -N -e 'SELECT @@server_uuid' 2>/dev/null || true)
        if [ -n "$uuid_replica" ] && [ "$uuid_replica" = "$uuid_proxy" ]; then ready=1; fi
      fi;;
  esac
  [ "$ready" = 1 ] && break
  sleep 0.5
done
end=$(now)
[ "$ready" = 1 ] || { echo 'Tiempo de espera agotado: no se confirmó la recuperación.' >&2; exit 1; }
awk -v a="$start" -v b="$end" 'BEGIN{printf "T1=%s; recuperación observada=%.3f s\n", b,b-a}'
if [ "$tipo" = db ]; then
  count=$(mx mysql-replica -N -e "SELECT COUNT(*) FROM $APP_DB.items WHERE id IN ($ids);" 2>/dev/null)
  echo "Escrituras confirmadas antes del fallo presentes después: $count de 10"
  [ "$count" = 10 ] || { echo 'No se recuperaron todas las escrituras confirmadas.' >&2; exit 1; }
fi
echo "Resultado en $registro. La ausencia de errores del cliente se verifica con el sondeo, no con este tiempo."
