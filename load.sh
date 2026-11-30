#!/usr/bin/env bash
# Carga HTTP con Node en contenedor: etiqueta, URL interna, segundos, concurrencia, repeticiones.
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
LABEL=${1:?Uso: ./load.sh etiqueta [url] [segundos] [concurrencia] [repeticiones]}
[[ "$LABEL" =~ ^[a-zA-Z0-9_-]+$ ]] || { echo 'Etiqueta inválida' >&2; exit 1; }
URL=${2:-http://172.28.0.10/item/1}; DUR=${3:-20}; CONC=${4:-10}; REPS=${5:-3}
[[ "$REPS" =~ ^[1-9][0-9]*$ ]] || { echo 'Repeticiones inválidas' >&2; exit 1; }
OUT="$RES/load_${LABEL}_$(ts).jsonl"
printf 'Resultados: %s\n' "$OUT"
for r in $(seq 1 "$REPS"); do
  printf 'Repetición %s/%s: ' "$r" "$REPS" >&2
  docker run --rm --network "$NET" -v "$ROOT/tools/carga.js:/carga.js:ro" --entrypoint node node:22-alpine /carga.js "$URL" "$DUR" "$CONC" | tee -a "$OUT"
  if [ "$r" -lt "$REPS" ]; then sleep 3; fi
done
