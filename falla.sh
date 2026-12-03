#!/usr/bin/env bash
# Ensayo manual: detiene un componente del laboratorio. No restaura la topologia.
# FALLA_MODO=kill (defecto): SIGKILL, T0 = instante del kill.
# FALLA_MODO=stop: parada ordenada; T0 se toma al retornar docker stop (sin contar los 5 s de gracia).
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
case ${1:-} in app|redis|db) tipo=$1;; *) echo 'Uso: ./falla.sh app|redis|db' >&2; exit 2;; esac
[ "$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' lb 2>/dev/null)" = proyecto-ha ] || { echo 'No se encontro el balanceador de este proyecto.' >&2; exit 1; }
mkdir -p "$RES"
registro="$RES/falla_${tipo}_$(ts).txt"
exec > >(tee "$registro") 2>&1
printf 'Experimento: %s\nInicio: %s\n' "$tipo" "$(date -Is)"
printf 'Antes del fallo se recomienda ejecutar sondeo.sh en otra terminal.\n'
ids=''
if [ "$tipo" = db ]; then
  base=$((10000000000 + $(date +%s) * 100))
  for i in $(seq 1 10); do
    id=$((base+i))
    if curl -fsS -m 8 -X PUT "http://127.0.0.1:8080/item/$id" >/dev/null; then ids="${ids:+$ids,}$id"; else echo "Escritura $id no confirmada; se detiene el experimento." >&2; exit 1; fi
  done
  echo "IDs confirmados antes del fallo: $ids"
fi
IP_NUEVO=''; NOM_NUEVO=''
case "$tipo" in app) target=app1;; db) target=mysql-primary;;
  redis)
    cur=$(docker exec sentinel1 redis-cli -p 26379 --raw sentinel get-master-addr-by-name mymaster | head -n 1)
    case "$cur" in "$IP_RP") target=redis-primary; IP_NUEVO=$IP_RR; NOM_NUEVO=redis-replica;;
                   "$IP_RR") target=redis-replica; IP_NUEVO=$IP_RP; NOM_NUEVO=redis-primary;;
                   *) echo "Primario Redis desconocido: $cur" >&2; exit 1;; esac;;
esac
label=$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' "$target" 2>/dev/null || true)
[ "$label" = proyecto-ha ] || { echo "El contenedor $target no pertenece al proyecto." >&2; exit 1; }
modo=${FALLA_MODO:-kill}
echo "Modo de fallo: $modo"
if [ "$modo" = stop ]; then
  docker stop -t 5 "$target" >/dev/null; start=$(now)
else
  start=$(now); docker kill "$target" >/dev/null
fi
echo "T0=$start; componente caido: $target"
ready=0
for i in $(seq 1 120); do
  case "$tipo" in
    app) curl -fsS -m 2 http://127.0.0.1:8080/health >/dev/null 2>&1 && ready=1 || true;;
    redis)
      new=$(docker exec sentinel1 redis-cli -p 26379 --raw sentinel get-master-addr-by-name mymaster 2>/dev/null | head -n1 || true)
      if [ "$new" = "$IP_NUEVO" ] && docker exec "$NOM_NUEVO" redis-cli --raw role 2>/dev/null | head -n1 | grep -qx master; then ready=1; fi;;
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
[ "$ready" = 1 ] || { echo 'Tiempo de espera agotado: no se confirmo la recuperacion.' >&2; exit 1; }
awk -v a="$start" -v b="$end" 'BEGIN{printf "T1=%s; recuperacion observada=%.3f s\n", b,b-a}'
if [ "$tipo" = db ]; then
  count=$(mx mysql-replica -N -e "SELECT COUNT(*) FROM $APP_DB.items WHERE id IN ($ids);" 2>/dev/null)
  echo "Escrituras confirmadas antes del fallo presentes despues: $count de 10"
  [ "$count" = 10 ] || { echo 'No se recuperaron todas las escrituras confirmadas.' >&2; exit 1; }
fi
echo "Resultado en $registro. La ausencia de errores del cliente se verifica con el sondeo, no con este tiempo."
