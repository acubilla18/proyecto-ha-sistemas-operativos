#!/usr/bin/env bash
# Detiene el primario Redis actual (segun Sentinel), mide la promocion y reincorpora el caido como replica. Repetible.
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
for c in lb redis-primary redis-replica sentinel1 sentinel2 sentinel3; do
  [ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || true)" = true ] || { echo "ERROR: $c no esta activo." >&2; exit 1; }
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
cleanup; trap - EXIT
cat "$log"; echo "Registro del sondeo: $log"
[ "$status" = 0 ] || { echo 'No se confirmo la promocion; el Redis caido queda detenido para revision.' >&2; exit "$status"; }
caido=''
for c in redis-primary redis-replica; do
  [ "$(docker inspect -f '{{.State.Running}}' "$c")" = false ] && caido=$c
done
[ -n "$caido" ] || { echo 'No se identifico el Redis caido.' >&2; exit 1; }
echo "Reiniciando $caido para que Sentinel lo reincorpore como replica..."
docker start "$caido" >/dev/null
for i in $(seq 1 120); do
  [ "$(docker exec "$caido" redis-cli --raw ROLE 2>/dev/null | head -n1 || true)" = slave ] && { echo "$caido es replica de nuevo."; exit 0; }
  sleep 1
done
echo "AVISO: $caido no se reincorporo como replica." >&2; exit 1
