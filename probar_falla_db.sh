#!/usr/bin/env bash
# Verifica el vigilante y prueba la promoción de MySQL. No reinicia el antiguo primario.
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
for c in lb app1 app2 db-proxy mysql-primary mysql-replica; do
  label=$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' "$c" 2>/dev/null || true)
  state=$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || true)
  [ "$label" = proyecto-ha ] && [ "$state" = true ] || { echo "ERROR: $c no está activo o no pertenece al proyecto." >&2; exit 1; }
done
[ -f "$RUN/dbwatch.pid" ] || { echo 'No existe el PID del vigilante.' >&2; exit 1; }
pid=$(cat "$RUN/dbwatch.pid")
[[ "$pid" =~ ^[0-9]+$ ]] && [ -r "/proc/$pid/cmdline" ] && tr '\0' ' ' < "/proc/$pid/cmdline" | grep -Fq 'dbwatch.sh' || { echo 'No se identificó el vigilante anterior; no se hizo ningún cambio.' >&2; exit 1; }
kill -TERM "$pid"
for i in $(seq 1 30); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
kill -0 "$pid" 2>/dev/null && { echo 'El vigilante anterior no terminó.' >&2; exit 1; }
nohup bash ./dbwatch.sh >> "$RUN/dbwatch.log" 2>&1 </dev/null &
echo $! > "$RUN/dbwatch.pid"
sleep 1
kill -0 "$(cat "$RUN/dbwatch.pid")" 2>/dev/null || { echo 'El vigilante corregido no arrancó.' >&2; exit 1; }
log="$RES/sondeo_db_$(ts).log"
bash ./sondeo.sh http://127.0.0.1:8080/dbitem/1 0.05 > "$log" 2>&1 &
probe=$!
cleanup() { kill -TERM "$probe" 2>/dev/null || true; wait "$probe" 2>/dev/null || true; }
trap cleanup EXIT
sleep 3
status=0
bash ./falla.sh db || status=$?
sleep 3
cleanup
trap - EXIT
cat "$log"
echo "Registro del sondeo: $log"
echo 'El antiguo primario queda detenido para evitar que reciba escrituras; aún no se ha probado su reincorporación.'
exit "$status"
