#!/usr/bin/env bash
# experimento_io.sh - Modulo III: almacenamiento y E/S.
#  A) contexto (df, montajes, driver de almacenamiento)
#  B) lectura de 100 archivos de 1 MiB en FRIO vs CALIENTE (page cache), 3 repeticiones
#  C) escritura: 3000 PUT a MySQL (redo log / fsync) con iostat y pidstat
# Requiere sudo activo (drop_caches y pidstat). Ejecutar antes:  sudo -v
set -euo pipefail
cd "$(dirname "$0")"; source lib/common.sh
sudo -n true 2>/dev/null || { echo 'ERROR: ejecute primero "sudo -v".' >&2; exit 1; }
for c in lb assets mysql-primary; do
  [ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || true)" = true ] || { echo "ERROR: $c no esta activo." >&2; exit 1; }
done
command -v iostat >/dev/null && command -v pidstat >/dev/null || { echo 'ERROR: falta sysstat (sudo apt install -y sysstat).' >&2; exit 1; }
out="$RES/io_$(ts)"; mkdir -p "$out"
mon=()
stop_mon() { for p in "${mon[@]:-}"; do [[ "$p" =~ ^[0-9]+$ ]] && { sudo kill "$p" 2>/dev/null || kill "$p" 2>/dev/null || true; }; done; mon=(); sleep 1; }
cleanup() { rc=$?; trap - EXIT; stop_mon; exit "$rc"; }
trap cleanup EXIT; trap 'exit 130' INT TERM
start_mon() {
  stdbuf -oL iostat -dxm 1 > "$out/iostat_$1.txt" 2>&1 & mon+=($!)
  sudo stdbuf -oL pidstat -d 1 > "$out/pidstat_$1.txt" 2>&1 & mon+=($!)
}

echo '=== A) Contexto ===' | tee "$out/contexto.txt"
{
  date -Is; df -hT / /var/lib/docker 2>&1; lsblk -o NAME,TYPE,SIZE,ROTA,MOUNTPOINT
  docker info 2>/dev/null | grep -Ei 'storage driver|docker root dir|cgroup'
  for c in assets mysql-primary redis-primary; do
    echo "-- montajes de $c"
    docker inspect -f '{{range .Mounts}}{{.Type}} {{.Name}} {{.Source}} -> {{.Destination}}{{println}}{{end}}' "$c" 2>&1 || true
  done
  grep -E '^(MemTotal|MemFree|Cached|Dirty|Writeback):' /proc/meminfo
} >> "$out/contexto.txt" 2>&1

leer_todo() {   # 100 GET secuenciales de 1 MiB a traves del LB; el tiempo se mide dentro de Node
  docker run --rm --network "$NET" node:22-alpine node -e '
    const http=require("http"); const t0=process.hrtime.bigint(); let i=1;
    function next(){
      if(i>100){const d=Number(process.hrtime.bigint()-t0)/1e9;
        console.log(`tiempo=${d.toFixed(3)} s  rendimiento=${(100/d).toFixed(1)} MiB/s`); return;}
      const n=String(i++).padStart(3,"0");
      http.get(`http://172.28.0.10/static/f${n}.bin`, r=>{
        if(r.statusCode!==200){console.log("HTTP",r.statusCode,n);process.exit(1);}
        r.resume(); r.on("end",next);
      }).on("error",e=>{console.log("error",e.message);process.exit(1);});
    }
    next();'
}

echo '=== B) Lectura: frio vs caliente (3 repeticiones) ===' | tee "$out/lectura.txt"
for r in 1 2 3; do
  start_mon "lectura_$r"
  sync; echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null
  echo "rep $r  $(grep ^Cached: /proc/meminfo)  (tras drop_caches)" | tee -a "$out/lectura.txt"
  printf 'rep %s FRIO     : ' "$r" | tee -a "$out/lectura.txt"; leer_todo | tee -a "$out/lectura.txt"
  echo "rep $r  $(grep ^Cached: /proc/meminfo)  (tras 1a lectura)" | tee -a "$out/lectura.txt"
  printf 'rep %s CALIENTE : ' "$r" | tee -a "$out/lectura.txt"; leer_todo | tee -a "$out/lectura.txt"
  stop_mon
done

echo '=== C) Escritura: 3000 PUT (INSERT/UPDATE en MySQL) ===' | tee "$out/escritura.txt"
bash ./snap.sh io_antes > "$out/cgroups_antes.txt" || true
start_mon escritura
grep -E '^(Dirty|Writeback):' /proc/meminfo | tee -a "$out/escritura.txt"
fallos=0; t0=$(now); base=$((20000000000 + $(date +%s)))
for i in $(seq 1 3000); do
  curl -fsS -m 8 -o /dev/null -X PUT "http://127.0.0.1:8080/item/$((base+i))" || fallos=$((fallos+1))
done
t1=$(now)
awk -v a="$t0" -v b="$t1" -v f="$fallos" 'BEGIN{printf "3000 PUT en %.2f s = %.1f escrituras/s, fallidas=%d\n", b-a, 3000/(b-a), f}' | tee -a "$out/escritura.txt"
grep -E '^(Dirty|Writeback):' /proc/meminfo | tee -a "$out/escritura.txt"
stop_mon
bash ./snap.sh io_despues > "$out/cgroups_despues.txt" || true
echo "Evidencias en $out (contexto, lectura, escritura, iostat_*, pidstat_*)"
