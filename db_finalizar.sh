#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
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
