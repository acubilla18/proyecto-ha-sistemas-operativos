#!/usr/bin/env bash
# memoria_p99.sh - Redis aislado: ops/s y p99 ANTES y DURANTE memory.high (mismo estado de memoria). 3 repeticiones.
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
sudo -n true 2>/dev/null || { echo 'Ejecute "sudo -v" primero.' >&2; exit 1; }
out="$RES/memoria_p99_$(ts)"; mkdir -p "$out"; c=''
cleanup() { rc=$?; trap - EXIT; [ -n "$c" ] && docker rm -f "$c" >/dev/null 2>&1 || true; exit "$rc"; }
trap cleanup EXIT; trap 'exit 130' INT TERM
ops() { docker exec "$c" redis-cli INFO stats | awk -F: '/^total_commands_processed/{print $2+0}'; }
bench() {
  local o0 o1 t0 t1 rc
  o0=$(ops); t0=$(now)
  set +e; timeout 60 docker exec "$c" redis-benchmark -t set -n 3000 -c 10 -d 1024 -r 100000000 --csv > "$out/$1.csv" 2>&1; rc=$?; set -e
  t1=$(now); o1=$(ops)
  awk -v a="$t0" -v b="$t1" -v x="$o0" -v y="$o1" -v r="$rc" -v l="$1" \
    'BEGIN{printf "%s: ops/s=%.1f duracion=%.2f s codigo=%d (124 = no termino en 60 s)\n", l, (y-x)/(b-a), b-a, r}' | tee -a "$out/resumen.txt"
  tail -1 "$out/$1.csv" | tee -a "$out/resumen.txt"
}
for rep in 1 2 3; do
  c="ha-mem-p99-$$-$rep"
  docker run -d --name "$c" --label proyecto-ha.memory-test=proyecto-ha --network none \
    --memory 128m --memory-swap 128m redis:7.4 redis-server --save '' --appendonly no >/dev/null
  for i in $(seq 1 30); do docker exec "$c" redis-cli ping 2>/dev/null | grep -qx PONG && break; sleep 1; done
  cg=$(cg_path "$c")
  echo "=== repeticion $rep ===" | tee -a "$out/resumen.txt"
  docker exec "$c" redis-benchmark -t set -n 30000 -d 1024 -r 100000000 -q >/dev/null 2>&1
  echo "memory.current tras llenado: $(cat "$cg/memory.current")" | tee -a "$out/resumen.txt"
  bench "rep${rep}_antes"
  lim=$(( $(cat "$cg/memory.current") - 8*1024*1024 ))
  echo "$lim" | sudo -n tee "$cg/memory.high" >/dev/null
  echo "memory.high fijado 8 MiB por debajo del uso: $lim" | tee -a "$out/resumen.txt"
  bench "rep${rep}_durante"
  { echo "memory.current=$(cat "$cg/memory.current")"; tr '\n' ' ' < "$cg/memory.events"; echo; cat "$cg/memory.pressure"; } | tee -a "$out/resumen.txt"
  docker rm -f "$c" >/dev/null; c=''
done
echo "Resumen: $out/resumen.txt"
