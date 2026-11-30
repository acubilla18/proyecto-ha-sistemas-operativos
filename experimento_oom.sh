#!/usr/bin/env bash
# Prueba el límite duro de memoria con Redis efímero en una red aislada.
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
sudo -n true 2>/dev/null || { echo 'ERROR: se necesita sudo para leer dmesg.' >&2; exit 1; }
out="$RES/oom_$(ts)"; mkdir -p "$out"
server=''; bench=''; monitor=''; cg=''
cleanup() {
  rc=$?; trap - EXIT
  if [ -n "$monitor" ]; then kill "$monitor" 2>/dev/null || true; wait "$monitor" 2>/dev/null || true; fi
  for c in "$bench" "$server"; do
    [ -n "$c" ] || continue
    label=$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.memory-test" }}' "$c" 2>/dev/null || true)
    [ "$label" = proyecto-ha ] && docker rm -f "$c" >/dev/null 2>&1 || true
  done
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
for rep in 1 2 3; do
  echo "=== OOM: repetición $rep de 3 ==="
  server="ha-oom-$$-$rep"; bench="ha-oom-carga-$$-$rep"
  docker run -d --name "$server" --label proyecto-ha.memory-test=proyecto-ha --network none \
    --memory 96m --memory-swap 96m --pids-limit 64 --oom-score-adj 800 \
    redis:7.4 redis-server --save '' --appendonly no >/dev/null
  ready=0
  for i in $(seq 1 30); do
    if docker exec "$server" redis-cli ping 2>/dev/null | grep -qx PONG; then ready=1; break; fi
    sleep 1
  done
  [ "$ready" = 1 ] || { echo 'ERROR: el Redis de prueba no arrancó.' >&2; exit 1; }
  cg=$(cg_path "$server") || { echo 'ERROR: no se pudo ubicar el cgroup de Redis.' >&2; exit 1; }
  echo "Límite duro: $(cat "$cg/memory.max") bytes; cgroup $cg"
  {
    echo '== Inicio =='; cat "$cg/memory.max" "$cg/memory.events"; cat "$cg/memory.pressure" 2>/dev/null || true
  } > "$out/rep${rep}_estado.txt"
  (
    while [ -f "$cg/memory.current" ]; do
      printf 'epoch=%s current=%s ' "$(date +%s.%N)" "$(cat "$cg/memory.current" 2>/dev/null || echo x)"
      tr '\n' ' ' < "$cg/memory.events" 2>/dev/null || true
      printf '\n'; sleep 0.1
    done
  ) > "$out/rep${rep}_monitor.txt" 2>&1 & monitor=$!
  start=$(now)
  docker run -d --name "$bench" --label proyecto-ha.memory-test=proyecto-ha \
    --network "container:$server" --memory 96m --memory-swap 96m --pids-limit 64 \
    redis:7.4 redis-benchmark -h 127.0.0.1 -t set -c 20 -n 300000 -d 1024 -r 100000000 --csv >/dev/null
  for i in $(seq 1 120); do
    [ "$(docker inspect -f '{{.State.Running}}' "$server" 2>/dev/null || true)" = true ] || break
    [ "$(docker inspect -f '{{.State.Running}}' "$bench" 2>/dev/null || true)" = true ] || break
    sleep 0.5
  done
  end=$(now)
  docker logs "$bench" > "$out/rep${rep}_benchmark.txt" 2>&1 || true
  kill "$monitor" 2>/dev/null || true; wait "$monitor" 2>/dev/null || true; monitor=''
  if [ -f "$cg/memory.events" ]; then cat "$cg/memory.events" >> "$out/rep${rep}_estado.txt"; fi
  docker inspect -f 'Redis vivo={{.State.Running}} OOMKilled={{.State.OOMKilled}} ExitCode={{.State.ExitCode}}' "$server" | tee "$out/rep${rep}_docker.txt"
  awk -v a="$start" -v b="$end" 'BEGIN {printf "Ventana observada: %.3f s\n", b-a}' | tee -a "$out/rep${rep}_docker.txt"
  sudo -n dmesg -T 2>&1 | grep -iE 'memory cgroup out of memory|oom-kill|killed process' | tail -20 > "$out/rep${rep}_dmesg.txt" || true
  if grep -q 'OOMKilled=true' "$out/rep${rep}_docker.txt"; then
    echo 'OOM confirmado por Docker en el Redis aislado.'
  else
    echo 'No se confirmó OOM en esta repetición; revisar los archivos de diagnóstico.'
  fi
  docker rm -f "$bench" "$server" >/dev/null 2>&1 || true
  bench=''; server=''; cg=''
done
echo "Resultados completos: $out"
