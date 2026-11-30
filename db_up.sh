#!/usr/bin/env bash
# db_up.sh - MySQL primario + réplica (GTID + semi-sync) + db-proxy (nginx stream) + vigilante
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
MV=mysql:8.4
PRIMARY_VOLUME=${PRIMARY_VOLUME:-mysql-primary-data}
REPLICA_VOLUME=${REPLICA_VOLUME:-mysql-replica-data}
docker volume create "$PRIMARY_VOLUME" >/dev/null
docker volume create "$REPLICA_VOLUME" >/dev/null

common_cnf() { cat <<EOF
[mysqld]
server-id=$1
log_bin=mysql-bin
binlog_format=ROW
gtid_mode=ON
enforce_gtid_consistency=ON
max_connections=${DB_MAX_CONN:-200}
innodb_buffer_pool_size=128M
innodb_flush_log_at_trx_commit=1
sync_binlog=1
log_replica_updates=ON
plugin-load-add=semisync_source.so
plugin-load-add=semisync_replica.so
loose-rpl_semi_sync_source_timeout=2000
EOF
}
{ common_cnf 1; echo "loose-rpl_semi_sync_source_enabled=1"; } > "$RUN/mysql-primary.cnf"
{ common_cnf 2; echo "loose-rpl_semi_sync_replica_enabled=1"; } > "$RUN/mysql-replica.cnf"

docker run -d --label proyecto-ha.owner=proyecto-ha --name mysql-primary --network "$NET" --ip "$IP_MP" $LIM_MYSQL \
  -e MYSQL_ROOT_PASSWORD="$MYSQL_ROOT_PW" -v "$PRIMARY_VOLUME:/var/lib/mysql" \
  -v "$RUN/mysql-primary.cnf:/etc/mysql/conf.d/ha.cnf:ro" $MV >/dev/null
docker run -d --label proyecto-ha.owner=proyecto-ha --name mysql-replica --network "$NET" --ip "$IP_MR" $LIM_MYSQL \
  -e MYSQL_ROOT_PASSWORD="$MYSQL_ROOT_PW" -v "$REPLICA_VOLUME:/var/lib/mysql" \
  -v "$RUN/mysql-replica.cnf:/etc/mysql/conf.d/ha.cnf:ro" $MV >/dev/null

wait_mysql() { for i in $(seq 1 90); do
  docker exec -e MYSQL_PWD="$MYSQL_ROOT_PW" "$1" mysql --protocol=TCP -h 127.0.0.1 -uroot -N -e "SELECT 1" >/dev/null 2>&1 && return 0
  sleep 1; done; echo "MySQL $1 no arrancó"; return 1; }
wait_mysql mysql-primary; wait_mysql mysql-replica
# Activar solo después de la inicialización interna del contenedor.
mx mysql-replica -e "SET GLOBAL super_read_only=ON;"

# Esquema, usuarios y datos semilla (solo en el primario; se replica por GTID)
mx mysql-primary <<SQL
CREATE DATABASE IF NOT EXISTS $APP_DB;
CREATE TABLE IF NOT EXISTS $APP_DB.items (
  id BIGINT PRIMARY KEY, payload VARCHAR(255) NOT NULL,
  updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP) ENGINE=InnoDB;
CREATE USER IF NOT EXISTS '$APP_USER'@'%' IDENTIFIED BY '$APP_PW';
GRANT ALL ON $APP_DB.* TO '$APP_USER'@'%';
CREATE USER IF NOT EXISTS '$REPL_USER'@'%' IDENTIFIED BY '$REPL_PW';
GRANT REPLICATION SLAVE ON *.* TO '$REPL_USER'@'%';
SET SESSION cte_max_recursion_depth=20000;
INSERT IGNORE INTO $APP_DB.items (id, payload)
  WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<10000)
  SELECT i, REPEAT('x',100) FROM n;
SQL

# Enlazar la réplica. GET_SOURCE_PUBLIC_KEY=1 porque caching_sha2_password sin TLS lo exige.
mx mysql-replica <<SQL
CHANGE REPLICATION SOURCE TO SOURCE_HOST='$IP_MP', SOURCE_USER='$REPL_USER',
  SOURCE_PASSWORD='$REPL_PW', SOURCE_AUTO_POSITION=1, GET_SOURCE_PUBLIC_KEY=1;
START REPLICA;
SQL
replica_ok=0
for i in $(seq 1 90); do
  estado=$(mx mysql-replica -e "SHOW REPLICA STATUS\G" 2>/dev/null || true)
  if printf '%s\n' "$estado" | grep -q 'Replica_IO_Running: Yes' && printf '%s\n' "$estado" | grep -q 'Replica_SQL_Running: Yes'; then replica_ok=1; break; fi
  sleep 1
done
if [ "$replica_ok" != 1 ]; then echo "ERROR: la réplica MySQL no está lista" >&2; printf '%s\n' "$estado" >&2; exit 1; fi
mx mysql-replica -e "SHOW REPLICA STATUS\G" | grep -E 'Replica_IO_Running|Replica_SQL_Running:|Seconds_Behind'
mx mysql-primary -e "SHOW STATUS LIKE 'Rpl_semi_sync_source_status'"

# db-proxy: nginx stream apuntando al primario actual (el vigilante lo reapunta tras un failover)
write_proxy() { cat > "$RUN/dbproxy.conf" <<EOF
worker_processes 1;
events { worker_connections 1024; }
stream { server { listen 3306; proxy_pass $1:3306; proxy_connect_timeout 1s; } }
EOF
}
write_proxy "$IP_MP"
docker run -d --label proyecto-ha.owner=proyecto-ha --name db-proxy --network "$NET" --ip "$IP_DBX" $LIM_SMALL \
  -v "$RUN/dbproxy.conf:/etc/nginx/nginx.conf:ro" nginx:1.27-alpine >/dev/null

# Vigilante en segundo plano
nohup bash ./dbwatch.sh > "$RUN/dbwatch.log" 2>&1 &
echo $! > "$RUN/dbwatch.pid"
echo "MySQL HA listo."
