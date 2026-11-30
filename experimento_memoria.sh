#!/usr/bin/env bash
# Memoria de Redis en contenedores de laboratorio aislados; no toca el Redis de la aplicación.
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
sudo -n true 2>/dev/null || { echo 'ERROR: se necesita autorización sudo activa para escribir memory.high.' >&2; exit 1; }
stamp=$(ts); out="$RES/memoria_$stamp"; mkdir -p "$out"
current=''; monitor=''; cg=''
cleanup() {
  rc=$?; trap - EXIT
  if [ -n "$monitor" ]; then kill "$monitor" 2>/dev/null || true; wait "$monitor" 2>/dev/null || true; fi
  if [ -n "$cg" ] && [ -w "$cg/memory.high" ]; then printf 'max\n' > "$cg/memory.high" || true
  elif [ -n "$cg" ] && [ -f "$cg/memory.high" ]; then printf 'max\n' | sudo -n tee "$cg/memory.high" >/dev/null 2>&1 || true; fi
  if [ -n "$current" ] && [ "$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.memory-test" }}' "$current" 2>/dev/null || true)" = proyecto-ha ]; then docker rm -f "$current" >/dev/null 2>&1 || true; fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
for rep in 1 2 3; do
  echo "=== Memoria: repetición $rep de 3 ==="
  current="ha-mem-lab-$$-$rep"
  docker run -d --name "$current" --label proyecto-ha.memory-test=proyecto-ha --network none \
    --memory 128m --memory-swap 128m --pids-limit 64 --oom-score-adj 800 \
    redis:7.4 redis-server --save '' --appendonly no >/dev/null
  ready=0
  for i in $(seq 1 30); do docker exec "$current" redis-cli ping 2>/dev/null | grep -qx PONG && { ready=1; break; }; sleep 1; done
  [ "$ready" = 1 ] || { echo 'ERROR: el Redis aislado no arrancó.' >&2; exit 1; }
  cg=$(cg_path "$current") || { echo 'ERROR: no se encontró el cgroup del Redis aislado.' >&2; exit 1; }
  echo "Cgroup: $cg"
  {
    echo '== Base =='; cat "$cg/memory.current" "$cg/memory.high" "$cg/memory.max"; cat "$cg/memory.events"; cat "$cg/memory.pressure" 2>/dev/null || true
  } > "$out/rep${rep}_estado.txt"
  echo 'Carga inicial y medición base...'
  timeout 45 docker exec "$current" redis-benchmark -t set -n 8000 -d 1024 -r 100000000 --csv > "$out/rep${rep}_base.csv" 2>&1 || { echo 'No terminó la carga base; se registra la limitación.'; docker rm -f "$current" >/dev/null 2>&1 || true; current=''; cg=''; continue; }
  printf '%s\n' $((40*1024*1024)) | sudo -n tee "$cg/memory.high" >/dev/null
  echo 'Umbral memory.high establecido en 40 MiB; aumentando la carga...'
  (
    while [ -f "$cg/memory.current" ]; do
      printf 'epoch=%s current=%s ' "$(date +%s.%N)" "$(cat "$cg/memory.current" 2>/dev/null || echo x)"
      tr '\n' ' ' < "$cg/memory.events" 2>/dev/null || true
      printf '\n'; sleep 0.5
    done
  ) > "$out/rep${rep}_monitor.txt" 2>&1 & monitor=$!
  set +e
  timeout 60 docker exec "$current" redis-benchmark -t set -n 60000 -d 1024 -r 100000000 --csv > "$out/rep${rep}_high.csv" 2>&1
  bench_rc=$?
  set -e
  {
    echo '== Tras memory.high =='; cat "$cg/memory.current" "$cg/memory.high" "$cg/memory.max" 2>&1 || true; cat "$cg/memory.events" 2>&1 || true; cat "$cg/memory.pressure" 2>&1 || true
    echo "Código de la carga: $bench_rc"
  } >> "$out/rep${rep}_estado.txt"
  echo "Resultado de carga con memory.high: código $bench_rc"
  cat "$cg/memory.events" 2>/dev/null || true
  cat "$cg/memory.pressure" 2>/dev/null || true
  if [ -f "$cg/memory.high" ]; then printf 'max\n' | sudo -n tee "$cg/memory.high" >/dev/null; fi
  if [ "$bench_rc" -eq 124 ]; then
    echo 'Carga detenida por tiempo: no se fuerza OOM en esta repetición.'
  elif [ "$(docker inspect -f '{{.State.Running}}' "$current")" = true ]; then
    echo 'Llenando hasta intentar alcanzar memory.max...'
    set +e
    timeout 75 docker exec "$current" redis-benchmark -t set -n 250000 -d 1024 -r 100000000 --csv > "$out/rep${rep}_max.csv" 2>&1
    max_rc=$?
    set -e
    echo "Carga de límite duro: código $max_rc"
  fi
  kill "$monitor" 2>/dev/null || true; wait "$monitor" 2>/dev/null || true; monitor=''
  docker inspect -f 'Redis vivo={{.State.Running}} OOMKilled={{.State.OOMKilled}} ExitCode={{.State.ExitCode}}' "$current" | tee "$out/rep${rep}_docker.txt"
  sudo -n dmesg -T 2>&1 | grep -iE 'memory cgroup out of memory|oom-kill|killed process' | tail -12 > "$out/rep${rep}_dmesg.txt" || true
  echo "Evidencias de repetición $rep: $out"
  docker rm -f "$current" >/dev/null 2>&1 || true
  current=''; cg=''
done
echo "Resultados completos: $out"
