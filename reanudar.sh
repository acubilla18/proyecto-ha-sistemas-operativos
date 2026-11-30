#!/usr/bin/env bash
# Recuperación del primer arranque: conserva todos los volúmenes anteriores.
set -euo pipefail
cd "$(dirname "$0")"
source lib/common.sh
for c in redis-primary redis-replica sentinel1 sentinel2 sentinel3; do
  label=$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' "$c" 2>/dev/null || true)
  state=$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || true)
  [ "$label" = proyecto-ha ] && [ "$state" = true ] || { echo "ERROR: $c no está activo o no pertenece al proyecto." >&2; exit 1; }
done
for c in mysql-primary mysql-replica; do
  label=$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' "$c" 2>/dev/null || true)
  state=$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || true)
  [ "$label" = proyecto-ha ] && [ "$state" = false ] || { echo "ERROR: no se retira $c; su estado o etiqueta no es el esperado." >&2; exit 1; }
done
for c in db-proxy lb assets app1 app2 app3; do
  ! docker container inspect "$c" >/dev/null 2>&1 || { echo "ERROR: ya existe $c; no se ha modificado." >&2; exit 1; }
done
for v in mysql-primary-data-reintento-1 mysql-replica-data-reintento-1; do
  ! docker volume inspect "$v" >/dev/null 2>&1 || { echo "ERROR: ya existe el volumen $v; no se ha modificado." >&2; exit 1; }
done
trap 's=$?; if [ "$s" -ne 0 ]; then echo "--- Diagnóstico MySQL ---" >&2; docker logs --tail 40 mysql-primary 2>&1 || true; docker logs --tail 40 mysql-replica 2>&1 || true; fi' EXIT
echo 'Retirando únicamente los dos contenedores MySQL detenidos del intento anterior; sus volúmenes se conservan.'
docker rm mysql-primary mysql-replica >/dev/null
PRIMARY_VOLUME=mysql-primary-data-reintento-1 REPLICA_VOLUME=mysql-replica-data-reintento-1 bash ./db_up.sh
bash ./fase_final.sh
