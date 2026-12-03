#!/usr/bin/env bash
# Prueba de la caída de app1 mientras se registran respuestas HTTP.
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
for c in app1 app2 lb; do
  label=$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' "$c" 2>/dev/null || true)
  state=$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || true)
  [ "$label" = proyecto-ha ] && [ "$state" = true ] || { echo "ERROR: $c no está activo o no pertenece al proyecto." >&2; exit 1; }
done
log="$RES/sondeo_app_$(ts).log"
bash ./sondeo.sh http://127.0.0.1:8080/health 0.05 > "$log" 2>&1 &
probe=$!
cleanup() { kill -TERM "$probe" 2>/dev/null || true; wait "$probe" 2>/dev/null || true; }
trap cleanup EXIT
sleep 3
status=0
bash ./falla.sh app || status=$?
sleep 3
cleanup
trap - EXIT
cat "$log"
echo "Registro del sondeo: $log"
# Restituir solamente la réplica detenida en este ensayo.
if [ "$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' app1 2>/dev/null || true)" = proyecto-ha ]; then
  echo 'Restaurando app1 para los ensayos siguientes...'
  docker start app1 >/dev/null
fi
exit "$status"
