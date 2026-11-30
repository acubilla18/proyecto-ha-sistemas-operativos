#!/usr/bin/env bash
# snap.sh - lee métricas de cgroup v2 de todos los contenedores. Uso: ./snap.sh [etiqueta]
cd "$(dirname "$0")"; source lib/common.sh
L=${1:-snap}; OUT="$RES/${L}_$(ts).txt"
{
for c in $(docker ps --filter label=proyecto-ha.owner=proyecto-ha --format '{{.Names}}'); do
  p=$(cg_path "$c") || { echo "== $c (sin cgroup)"; continue; }
  echo "== $c  ($p)"
  echo "cpu.max:        $(cat $p/cpu.max)"
  echo "cpu.stat:";     grep -E 'usage_usec|nr_throttled|throttled_usec' $p/cpu.stat | sed 's/^/   /'
  echo "memory.max:     $(cat $p/memory.max)    memory.high: $(cat $p/memory.high)"
  echo "memory.current: $(cat $p/memory.current)"
  echo "memory.events:  $(tr '\n' ' ' < $p/memory.events)"
  [ -f $p/memory.pressure ] && echo "memory.pressure: $(head -1 $p/memory.pressure)"
  echo "pids.current:   $(cat $p/pids.current)    pids.max: $(cat $p/pids.max)"
  pid=$(cpid "$c"); echo "oom_score_adj:  $(cat /proc/$pid/oom_score_adj)    hilos(main pid): $(ls /proc/$pid/task | wc -l)"
done
} | tee "$OUT"
