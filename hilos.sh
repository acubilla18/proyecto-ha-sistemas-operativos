#!/usr/bin/env bash
# hilos.sh - Modulo I: procesos e hilos por contenedor (cgroup.procs, ps -L, top -H)
set -u
cd "$(dirname "$0")"; source lib/common.sh
out="$RES/hilos_$(ts).txt"
{
for c in $(docker ps --filter label=proyecto-ha.owner=proyecto-ha --format '{{.Names}}' | sort); do
  p=$(cg_path "$c") || continue
  procs=$(tr '\n' ' ' < "$p/cgroup.procs")
  echo "===== $c  procesos=$(wc -l < "$p/cgroup.procs")  tareas(hilos)=$(cat "$p/pids.current")  pids.max=$(cat "$p/pids.max")"
  ps -o pid,ppid,nlwp,rss,comm -p "$(echo $procs | tr ' ' ',')"
  echo "-- hilos por nombre:"
  for pid in $procs; do ps -L -p "$pid" -o comm=; done | sort | uniq -c | sort -rn
done
echo "===== top -H (una muestra)"
top -H -b -n 1 -w 200 | head -40
echo "===== MySQL: hilos"
mx mysql-primary -e "SHOW GLOBAL STATUS LIKE 'Threads_%'; SELECT TYPE, COUNT(*) FROM performance_schema.threads GROUP BY TYPE;" 2>&1
echo "===== Redis: io-threads"
docker exec redis-primary redis-cli CONFIG GET io-threads 2>&1
} | tee "$out"
