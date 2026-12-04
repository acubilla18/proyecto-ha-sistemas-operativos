#!/usr/bin/env bash
# dbwatch.sh - detecta caída del primario MySQL y promueve la réplica
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
fails=0
while true; do
  if docker exec -e MYSQL_PWD="$MYSQL_ROOT_PW" mysql-primary mysqladmin ping -uroot --silent >/dev/null 2>&1; then
    fails=0
  else
    fails=$((fails+1))
  fi
  if [ "$fails" -ge 2 ]; then
    # Nunca promover solo por una consulta fallida: comprobar que Docker ve el primario parado.
    estado=$(docker inspect -f '{{.State.Running}}' mysql-primary 2>/dev/null || true)
    if [ "$estado" != false ]; then
      echo "$(now) No se confirma que el primario esté detenido; no se promueve" >&2
      fails=0; sleep 1; continue
    fi
    echo "$(now) DETECTADO primario caído"
    # 1) dejar de recibir y aplicar todo lo que ya está en el relay log (evita perder transacciones confirmadas)
    mx mysql-replica -e "STOP REPLICA IO_THREAD;"
    aplicado=0
    for i in $(seq 1 40); do
      if mx mysql-replica -e "SHOW REPLICA STATUS\G" | grep -q "has read all relay log"; then aplicado=1; break; fi
      sleep 0.25
    done
    if [ "$aplicado" != 1 ]; then echo "No se confirmó la aplicación de los logs; se cancela la promoción" >&2; exit 1; fi
    # 2) promover
    mx mysql-replica -e "STOP REPLICA; RESET REPLICA ALL; SET GLOBAL super_read_only=OFF; SET GLOBAL read_only=OFF; SET GLOBAL rpl_semi_sync_source_enabled=OFF;"
    echo "$(now) PROMOVIDA réplica"
    # 3) reapuntar el proxy al nuevo primario
    tmp=$(mktemp "$RUN/dbproxy.nuevo.XXXXXX")
    sed "s/proxy_pass [0-9.]*:3306/proxy_pass $IP_MR:3306/" "$RUN/dbproxy.conf" > "$tmp"
    # El bind mount conserva el inode: escribir en el mismo archivo.
    cat "$tmp" > "$RUN/dbproxy.conf"
    rm -f "$tmp"
    docker exec db-proxy nginx -t && docker exec db-proxy nginx -s reload
    echo "$(now) PROXY reapuntado a $IP_MR"
    exit 0
  fi
  sleep 0.25
done
