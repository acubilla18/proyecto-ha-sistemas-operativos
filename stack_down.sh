#!/usr/bin/env bash
set -u
cd "$(dirname "$0")"
if [ -f run/dbwatch.pid ]; then
  pid=$(cat run/dbwatch.pid)
  if [[ "$pid" =~ ^[0-9]+$ ]] && [ -r "/proc/$pid/cmdline" ] && tr '\0' ' ' < "/proc/$pid/cmdline" | grep -Fq "dbwatch.sh"; then kill "$pid" || true; fi
  rm -f run/dbwatch.pid
fi
for c in lb assets app1 app2 app3 redis-primary redis-replica sentinel1 sentinel2 sentinel3 mysql-primary mysql-replica db-proxy; do
  label=$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' "$c" 2>/dev/null || true)
  [ "$label" = proyecto-ha ] && docker rm -f "$c" >/dev/null
done
label=$(docker network inspect -f '{{ index .Labels "proyecto-ha.owner" }}' ha-net 2>/dev/null || true)
[ "$label" = proyecto-ha ] && docker network rm ha-net >/dev/null
exit 0
