#!/usr/bin/env bash
# Recupera el proxy de este laboratorio sin tocar bases de datos ni volúmenes.
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
label=$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' db-proxy 2>/dev/null || true)
state=$(docker inspect -f '{{.State.Running}}' db-proxy 2>/dev/null || true)
[ "$label" = proyecto-ha ] && [ "$state" = false ] || { echo 'ERROR: db-proxy no está detenido o no pertenece al proyecto.' >&2; exit 1; }
conf="$RUN/dbproxy.conf"
[ -f "$conf" ] || { echo 'ERROR: no existe la configuración del proxy.' >&2; exit 1; }
grep -q '^load_module modules/ngx_stream_module.so;$' "$conf" || { echo 'ERROR: la configuración no coincide con el problema observado.' >&2; exit 1; }
backup=$(mktemp "$RUN/dbproxy.conf.respaldo.XXXXXX")
cp "$conf" "$backup"
temp=$(mktemp "$RUN/dbproxy.conf.nuevo.XXXXXX")
sed '/^load_module modules\/ngx_stream_module.so;$/d' "$conf" > "$temp"
# Conservar el inode porque está montado en el contenedor detenido.
cat "$temp" > "$conf"
rm -f "$temp"
echo "Configuración original conservada en $backup"
# nginx:1.27-alpine incluye stream; validar antes de arrancar.
if ! docker run --rm --network none --entrypoint nginx -v "$conf:/etc/nginx/nginx.conf:ro" nginx:1.27-alpine -t; then
  cat "$backup" > "$conf"
  echo 'ERROR: nginx rechazó la configuración; se restauró la original.' >&2
  exit 1
fi
docker start db-proxy >/dev/null
sleep 2
[ "$(docker inspect -f '{{.State.Running}}' db-proxy)" = true ] || { docker logs --tail 30 db-proxy; exit 1; }
echo 'Proxy iniciado; probando la ruta completa:'
for i in $(seq 1 10); do
  if curl -fsS --max-time 15 http://127.0.0.1:8080/item/1; then echo; echo 'Consulta completada.'; exit 0; fi
  echo "Intento $i: esperando conexión..." >&2
  sleep 2
done
echo 'ERROR: la consulta sigue fallando. Registros del proxy:' >&2
docker logs --tail 30 db-proxy 2>&1
exit 1
