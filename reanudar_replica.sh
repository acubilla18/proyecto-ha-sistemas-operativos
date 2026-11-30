#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
for c in mysql-primary mysql-replica; do
  label=$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' "$c" 2>/dev/null || true)
  state=$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || true)
  [ "$label" = proyecto-ha ] || { echo "ERROR: $c no pertenece al proyecto." >&2; exit 1; }
  if [ "$c" = mysql-primary ]; then expected=true; else expected=false; fi
  [ "$state" = "$expected" ] || { echo "ERROR: $c no tiene el estado esperado ($expected)." >&2; exit 1; }
done
for c in db-proxy lb assets app1 app2 app3; do
  ! docker container inspect "$c" >/dev/null 2>&1 || { echo "ERROR: ya existe $c; no se ha modificado." >&2; exit 1; }
done
v=mysql-replica-data-reintento-2
! docker volume inspect "$v" >/dev/null 2>&1 || { echo "ERROR: ya existe el volumen $v; no se ha modificado." >&2; exit 1; }
trap 's=$?; if [ "$s" -ne 0 ]; then echo "--- Diagnóstico MySQL ---" >&2; docker logs --tail 35 mysql-primary 2>&1 || true; docker logs --tail 50 mysql-replica 2>&1 || true; fi' EXIT
# La réplica fallida no terminó de inicializar: su volumen original se conserva.
echo 'Recreando solo el contenedor fallido de la réplica; se conservan sus volúmenes.'
docker rm mysql-replica >/dev/null
sed '/^read_only=ON$/d; /^super_read_only=ON$/d' "$RUN/mysql-replica.cnf" > "$RUN/mysql-replica.cnf.nuevo"
mv "$RUN/mysql-replica.cnf.nuevo" "$RUN/mysql-replica.cnf"
docker volume create "$v" >/dev/null
docker run -d --label proyecto-ha.owner=proyecto-ha --name mysql-replica --network "$NET" --ip "$IP_MR" $LIM_MYSQL \
  -e MYSQL_ROOT_PASSWORD="$MYSQL_ROOT_PW" -v "$v:/var/lib/mysql" \
  -v "$RUN/mysql-replica.cnf:/etc/mysql/conf.d/ha.cnf:ro" mysql:8.4 >/dev/null
ready=0
for i in $(seq 1 120); do
  if docker exec -e MYSQL_PWD="$MYSQL_ROOT_PW" mysql-replica mysql --protocol=TCP -h 127.0.0.1 -uroot -N -e 'SELECT 1' >/dev/null 2>&1; then ready=1; break; fi
  sleep 1
done
[ "$ready" = 1 ] || { echo 'ERROR: la réplica no completó su inicialización.' >&2; exit 1; }
mx mysql-replica -e 'SET GLOBAL super_read_only=ON;'
bash ./db_finalizar.sh
bash ./fase_final.sh
