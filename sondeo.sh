#!/usr/bin/env bash
# sondeo.sh - disponibilidad continua. Uso: ./sondeo.sh [URL] [intervalo_s] ; Ctrl+C para terminar
cd "$(dirname "$0")"; source lib/common.sh
URL=${1:-http://localhost:8080/item/1}; INT=${2:-0.05}
OUT="$RES/sondeo_$(ts).csv"; echo "epoch,codigo,tiempo_s" > "$OUT"
total=0; err=0
trap 'echo; echo "Total=$total Errores(no 2xx)=$err  CSV=$OUT"; exit 0' INT TERM
while true; do
  r=$(curl -s -o /dev/null -m 3 -w "%{http_code} %{time_total}" "$URL") ; c=${r% *}; t=${r#* }
  echo "$(date +%s.%N),$c,$t" >> "$OUT"
  total=$((total+1)); case "$c" in 2??) ;; *) err=$((err+1)); echo "ERROR $c a $(date +%T.%N)";; esac
  sleep "$INT"
done
