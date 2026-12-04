#!/usr/bin/env bash
# stack_reset.sh - borra contenedores, red, volumenes y configs generadas del laboratorio.
set -u
cd "$(dirname "$0")"; source lib/common.sh
[ -f "$RUN/dbwatch.pid" ] && kill "$(cat "$RUN/dbwatch.pid")" 2>/dev/null || true
rm -f "$RUN/dbwatch.pid"
ids=$(docker ps -aq --filter label=proyecto-ha.owner=proyecto-ha)
[ -n "$ids" ] && docker rm -f $ids >/dev/null
for n in $(docker ps -a --format '{{.Names}}' | grep -E '^(db-reintento|ha-mem-)' || true); do docker rm -f "$n" >/dev/null; done
# sentinel.conf lo reescribe Redis (uid 999): se borra desde un contenedor para no pedir sudo
docker run --rm -v "$RUN:/r" --entrypoint sh nginx:1.27-alpine -c 'rm -rf /r/sentinel1 /r/sentinel2 /r/sentinel3' 2>/dev/null || true
docker network rm "$NET" >/dev/null 2>&1 || true
for v in redis-primary-data redis-replica-data mysql-primary-data mysql-replica-data $(docker volume ls -q | grep -E '^mysql-.*reintento' || true); do
  docker volume rm "$v" >/dev/null 2>&1 || true
done
echo "Laboratorio limpio. Contenedores restantes del proyecto: $(docker ps -aq --filter label=proyecto-ha.owner=proyecto-ha | wc -l)"
