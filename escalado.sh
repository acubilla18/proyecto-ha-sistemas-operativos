#!/usr/bin/env bash
# Ensaya 1, 2 y 3 réplicas con carga de CPU. Restaura la topología inicial.
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
for c in lb app1 app2; do
  label=$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' "$c" 2>/dev/null || true)
  state=$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || true)
  [ "$label" = proyecto-ha ] && [ "$state" = true ] || { echo "ERROR: $c no está activo o no pertenece al proyecto." >&2; exit 1; }
done
! docker container inspect app3 >/dev/null 2>&1 || { echo 'ERROR: ya existe app3; no se modifica.' >&2; exit 1; }
docker image inspect ha-app:1 >/dev/null 2>&1 || { echo 'ERROR: falta la imagen ha-app:1.' >&2; exit 1; }
[ -f "$RUN/lb.conf" ] || { echo 'ERROR: falta la configuración del balanceador.' >&2; exit 1; }
backup=$(mktemp "$RUN/lb.escalado.respaldo.XXXXXX")
cp "$RUN/lb.conf" "$backup"
app2_detenida=0
app3_creada=0
cleanup() {
  result=$?
  trap - EXIT
  echo 'Restaurando la configuración del balanceador y las dos réplicas iniciales...'
  if [ "$app2_detenida" = 1 ]; then docker start app2 >/dev/null 2>&1 || echo 'AVISO: no se pudo arrancar app2.' >&2; fi
  cat "$backup" > "$RUN/lb.conf" || echo 'AVISO: no se pudo restaurar la configuración.' >&2
  docker exec lb nginx -t >/dev/null 2>&1 && docker exec lb nginx -s reload >/dev/null 2>&1 || echo 'AVISO: no se pudo recargar el balanceador.' >&2
  if [ "$app3_creada" = 1 ] && [ "$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' app3 2>/dev/null || true)" = proyecto-ha ]; then docker rm -f app3 >/dev/null 2>&1 || echo 'AVISO: no se pudo detener app3.' >&2; fi
  echo "Copia de configuración original: $backup"
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
configurar_lb() {
  n=$1
  tmp=$(mktemp "$RUN/lb.escalado.nuevo.XXXXXX")
  awk -v n="$n" '
    /^[[:space:]]*upstream app \{/ {
      print; found=1; skip=1;
      for (i=1;i<=n;i++) printf "    server 172.28.0.%d:3000 max_fails=1 fail_timeout=5s;\n",20+i;
      print "    keepalive 32;"; next
    }
    skip && /^[[:space:]]*\}/ {print; skip=0; next}
    skip {next}
    {print}
    END {if (!found || skip) exit 1}
  ' "$backup" > "$tmp" || { rm -f "$tmp"; echo 'ERROR: no se pudo generar la configuración.' >&2; return 1; }
  cat "$tmp" > "$RUN/lb.conf"; rm -f "$tmp"
  docker exec lb nginx -t
  docker exec lb nginx -s reload
}
medir() {
  n=$1
  echo "=== $n réplica(s): capturas y tres mediciones ==="
  bash ./snap.sh "escala_${n}_antes" >/dev/null
  bash ./load.sh "escala_${n}" 'http://172.28.0.10/cpu?ms=5' 6 10 3
  bash ./snap.sh "escala_${n}_despues" >/dev/null
}
configurar_lb 1
app2_detenida=1; docker stop -t 3 app2 >/dev/null
medir 1
docker start app2 >/dev/null; app2_detenida=0
sleep 3
configurar_lb 2
medir 2
app3_creada=1
docker run -d --label proyecto-ha.owner=proyecto-ha --name app3 --network "$NET" --ip "$(app_ip 3)" $LIM_APP \
  -e WORKERS=2 -e UV_THREADPOOL_SIZE=4 \
  -e SENTINELS="$IP_S1:26379,$IP_S2:26379,$IP_S3:26379" -e REDIS_MASTER=mymaster \
  -e DB_HOST="$IP_DBX" ha-app:1 >/dev/null
sleep 3
configurar_lb 3
medir 3
echo 'Prueba de escalado finalizada. Las métricas y las mediciones están en results/.'
