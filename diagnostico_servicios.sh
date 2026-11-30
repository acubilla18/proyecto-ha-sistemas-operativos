#!/usr/bin/env bash
# Solo consulta el estado; no altera contenedores, bases de datos ni volúmenes.
set +e
printf '\n=== Contenedores ===\n'
docker ps -a --filter label=proyecto-ha.owner=proyecto-ha --format 'table {{.Names}}\t{{.Status}}'
printf '\n=== Prueba por el balanceador ===\n'
curl -sS -m 12 -w '\nHTTP %{http_code} en %{time_total}s\n' http://127.0.0.1:8080/item/1
for c in lb app1 app2 db-proxy redis-primary sentinel1; do
  printf '\n=== Registros %s ===\n' "$c"
  docker logs --tail 25 "$c" 2>&1
done
printf '\n=== Réplica MySQL ===\n'
docker exec -e MYSQL_PWD=rootpw mysql-replica mysql -uroot -e 'SHOW REPLICA STATUS\G' 2>&1 | grep -E 'Replica_IO_Running:|Replica_SQL_Running:|Seconds_Behind_Source:|Last_IO_Error:|Last_SQL_Error:'
printf '\n=== Redis ===\n'
docker exec redis-primary redis-cli ping 2>&1
docker exec redis-primary redis-cli info replication 2>&1 | head -8
printf '\n=== Estado de Redis según Sentinel ===\n'
docker exec sentinel1 redis-cli -p 26379 sentinel get-master-addr-by-name mymaster 2>&1
