#!/usr/bin/env bash
# Carga de archivos estáticos con registro de E/S; no vacía la caché del sistema.
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
for c in lb assets; do
  label=$(docker inspect -f '{{ index .Config.Labels "proyecto-ha.owner" }}' "$c" 2>/dev/null || true)
  running=$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || true)
  [ "$label" = proyecto-ha ] && [ "$running" = true ] || { echo "ERROR: $c no está activo o no pertenece al proyecto." >&2; exit 1; }
done
out="$RES/io_$(ts)"; mkdir -p "$out"
monitor_io=''; monitor_pid=''
cleanup() {
  rc=$?; trap - EXIT
  for p in "$monitor_io" "$monitor_pid"; do
    if [[ "$p" =~ ^[0-9]+$ ]]; then kill "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; fi
  done
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
{
  echo "Inicio: $(date -Is)"; echo '=== Disco y sistema de archivos ==='
  df -h; df -i; lsblk -o NAME,TYPE,SIZE,ROTA,MOUNTPOINT
  for c in assets mysql-replica redis-primary redis-replica; do
    echo "=== Montajes de $c ==="
    docker inspect -f '{{range .Mounts}}{{.Type}} {{.Name}} {{.Source}} -> {{.Destination}}{{println}}{{end}}' "$c" 2>&1 || true
  done
  echo '=== Caché y escritura pendiente antes de la prueba ==='
  grep -E '^(Cached|Dirty|Writeback):' /proc/meminfo
} > "$out/contexto.txt" 2>&1
if command -v iostat >/dev/null 2>&1; then stdbuf -oL iostat -dx 1 > "$out/iostat.txt" 2>&1 & monitor_io=$!; else echo 'iostat no disponible' > "$out/iostat.txt"; fi
if command -v pidstat >/dev/null 2>&1; then stdbuf -oL pidstat -d -p ALL 1 > "$out/pidstat.txt" 2>&1 & monitor_pid=$!; else echo 'pidstat no disponible' > "$out/pidstat.txt"; fi
bash ./snap.sh io_antes > "$out/cgroups_antes.txt"
echo 'Carga de archivo estático: tres repeticiones; la caché no se ha limpiado.'
bash ./load.sh io_assets http://172.28.0.10/static/f001.bin 8 5 3
bash ./snap.sh io_despues > "$out/cgroups_despues.txt"
{
  echo '=== Caché y escritura pendiente después de la prueba ==='
  grep -E '^(Cached|Dirty|Writeback):' /proc/meminfo
  echo '=== Espacio después de la prueba ==='; df -h; df -i
} >> "$out/contexto.txt" 2>&1
for p in "$monitor_io" "$monitor_pid"; do
  if [[ "$p" =~ ^[0-9]+$ ]]; then kill "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; fi
done
monitor_io=''; monitor_pid=''
echo "Evidencias de E/S guardadas en $out"
echo 'La prueba no distingue una caché fría de una caliente; ambos estados deben medirse por separado.'
