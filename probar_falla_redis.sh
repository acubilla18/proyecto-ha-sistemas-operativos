#!/usr/bin/env bash
# Detiene el Redis primario y observa la promoción, con sondeo de la aplicación.
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
for c in lb redis-primary redis-replica sentinel1 sentinel2 sentinel3; do
  label=$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' "$c" 2>/dev/null || true)
  state=$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || true)
  [ "$label" = proyecto-ha ] && [ "$state" = true ] || { echo "ERROR: $c no está activo o no pertenece al proyecto." >&2; exit 1; }
done
log="$RES/sondeo_redis_$(ts).log"
bash ./sondeo.sh http://127.0.0.1:8080/item/1 0.05 > "$log" 2>&1 &
probe=$!
cleanup() { kill -TERM "$probe" 2>/dev/null || true; wait "$probe" 2>/dev/null || true; }
trap cleanup EXIT
sleep 3
status=0
bash ./falla.sh redis || status=$?
sleep 3
cleanup
trap - EXIT
cat "$log"
echo "Registro del sondeo: $log"
if [ "$status" != 0 ]; then
  echo 'No se confirmó la promoción. Se dejó el Redis anterior detenido para revisión.' >&2
  exit "$status"
fi
# Solo tras confirmar la promoción se vuelve a conectar el anterior primario.
echo 'Promoción confirmada. Reiniciando el Redis anterior para que Sentinel lo reincorpore como réplica...'
docker start redis-primary >/dev/null
joined=0
for i in $(seq 1 120); do
  role=$(docker exec redis-primary redis-cli --raw ROLE 2>/dev/null | head -n1 || true)
  if [ "$role" = slave ]; then joined=1; break; fi
  sleep 1
done
if [ "$joined" = 1 ]; then
  echo 'El Redis anterior figura como réplica; el primario actual es redis-replica.'
else
  echo 'AVISO: el Redis anterior no se reincorporó como réplica durante el tiempo de espera; revisar Sentinel.' >&2
  exit 1
fi
