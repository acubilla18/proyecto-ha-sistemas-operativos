#!/usr/bin/env bash
# cache_up.sh - Redis primario + réplica + 3 sentinels
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
RV=redis:7.4
docker volume create redis-primary-data >/dev/null
docker volume create redis-replica-data >/dev/null

# --io-threads: hilos de E/S de red (fijos). Además existen hilos bio_* (cerrar archivos, fsync AOF, lazy free).
docker run -d --label proyecto-ha.owner=proyecto-ha --name redis-primary --network "$NET" --ip "$IP_RP" $LIM_REDIS \
  -v redis-primary-data:/data $RV \
  redis-server --appendonly yes --appendfsync everysec --io-threads "${REDIS_IO_THREADS:-4}" >/dev/null

docker run -d --label proyecto-ha.owner=proyecto-ha --name redis-replica --network "$NET" --ip "$IP_RR" $LIM_REDIS \
  -v redis-replica-data:/data $RV \
  redis-server --replicaof "$IP_RP" 6379 --appendonly yes --appendfsync everysec \
  --io-threads "${REDIS_IO_THREADS:-4}" >/dev/null

for i in 1 2 3; do
  ipvar="IP_S$i"; ip="${!ipvar}"
  dir="$RUN/sentinel$i"
  mkdir -p "$dir"
  chmod 777 "$dir"
  conf="$dir/sentinel.conf"
  cat > "$conf" <<EOF
port 26379
sentinel monitor mymaster $IP_RP 6379 2
sentinel down-after-milliseconds mymaster 3000
sentinel failover-timeout mymaster 10000
sentinel parallel-syncs mymaster 1
EOF
  chmod 666 "$conf"     # Sentinel reescribe su propio archivo; el proceso corre como usuario 'redis'
  docker run -d --label proyecto-ha.owner=proyecto-ha --name "sentinel$i" --network "$NET" --ip "$ip" $LIM_SMALL \
    -v "$dir:/etc/redis/sentinel" $RV redis-sentinel /etc/redis/sentinel/sentinel.conf >/dev/null
done
sleep 4
echo "Primario según Sentinel:"
docker exec sentinel1 redis-cli -p 26379 sentinel get-master-addr-by-name mymaster
docker exec redis-primary redis-cli info replication | head -5
