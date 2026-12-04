#!/usr/bin/env bash
# demo.sh - demostracion en vivo, por pasos. Uso: ./demo.sh <paso>   (./demo.sh lista)
# Cada paso imprime el comando antes de ejecutarlo, para que el publico vea que se ejecuta de verdad.
# Las mediciones en vivo son de 1 repeticion; las de 3 repeticiones (promedio y p99) estan en el informe.
set -uo pipefail
cd "$(dirname "$0")"; source lib/common.sh
URL_LB=http://172.28.0.10

titulo() { printf '\n\033[1;36m==================== %s ====================\033[0m\n' "$*"; }
run()    { printf '\n\033[1m$ %s\033[0m\n' "$*"; eval "$@"; }
pausa()  { printf '\n\033[2m[Enter para continuar]\033[0m'; read -r _; }
leer_cgroup() { local p; p=$(cg_path "$1") || return 1; awk '/usage_usec|nr_throttled|throttled_usec/{printf "%s ", $2}' "$p/cpu.stat"; }
dev_raiz() { basename "$(findmnt -no SOURCE /)"; }
iostat_resumen() {  # $1 archivo, $2 dispositivo; omite la primera muestra (promedio desde el arranque)
  awk -v d="$2" '/^Device/{for(i=1;i<=NF;i++)h[$i]=i; next}
    $1==d{n++; if(n==1) next; printf "  t=%2ds  r/s=%7s  rMB/s=%6s  w/s=%7s  wMB/s=%6s  f/s=%6s  %%util=%5s\n", n-1, $h["r/s"], $h["rMB/s"], $h["w/s"], $h["wMB/s"], $h["f/s"], $h["%util"]}' "$1"
}
leer_100() {  # 100 GET secuenciales de 1 MiB por el LB, tiempo medido dentro de Node
  docker run --rm --network "$NET" node:22-alpine node -e '
    const http=require("http"); const t0=process.hrtime.bigint(); let i=1;
    function next(){ if(i>100){const d=Number(process.hrtime.bigint()-t0)/1e9;
        console.log(`  100 MiB en ${d.toFixed(3)} s = ${(100/d).toFixed(1)} MiB/s`); return;}
      const n=String(i++).padStart(3,"0");
      http.get(`http://172.28.0.10/static/f${n}.bin`, r=>{ r.resume(); r.on("end",next); }).on("error",e=>{console.log(e.message);process.exit(1);}); }
    next();'
}

paso_0() {
  titulo "0. Preparacion (antes de que entre el publico)"
  run "docker info 2>/dev/null | grep -E 'Cgroup (Driver|Version)|Storage Driver'"
  run "stat -fc %T /sys/fs/cgroup"
  for i in nginx:1.27-alpine redis:7.4 mysql:8.4 node:22-alpine; do
    docker image inspect "$i" >/dev/null 2>&1 && echo "  imagen OK: $i" || echo "  FALTA imagen: $i (docker pull $i)"
  done
  run "sudo -v && echo 'sudo activo'"
  run "./stack_reset.sh"
}

paso_1() {
  titulo "1. Despliegue automatizado del stack"
  local t0 t1; t0=$(now)
  run "./stack_up.sh"
  t1=$(now); awk -v a="$t0" -v b="$t1" 'BEGIN{printf "\n  Tiempo total de despliegue: %.1f s\n", b-a}'
  run "docker ps --filter label=proyecto-ha.owner=proyecto-ha --format 'table {{.Names}}\t{{.Status}}'"
  run "docker inspect -f '{{printf \"%-14s\" .Name}} cpus={{.HostConfig.NanoCpus}} mem={{.HostConfig.Memory}} pids={{.HostConfig.PidsLimit}} oom_adj={{.HostConfig.OomScoreAdj}}' \$(docker ps -q --filter label=proyecto-ha.owner=proyecto-ha)"
  echo; echo '  Cache-aside: la primera lectura va a MySQL, la segunda sale de Redis.'
  run "curl -s localhost:8080/item/2 | cut -c1-30; echo"
  run "curl -s localhost:8080/item/2 | cut -c1-30; echo"
  run "curl -s localhost:8080/dbitem/2 | cut -c1-30; echo"
}

paso_2() {
  titulo "2. Modulo I: procesos e hilos"
  local p
  p=$(cg_path app1)
  echo "  app1: procesos del cgroup (primario Node + 2 workers de cluster)"
  run "ps -o pid,ppid,nlwp,rss,comm -p \$(paste -sd, $p/cgroup.procs)"
  run "for pid in \$(cat $p/cgroup.procs); do ps -L -p \$pid -o comm=; done | sort | uniq -c | sort -rn"
  run "cat $p/pids.current $p/pids.max"
  pausa
  echo "  MySQL: un solo proceso, muchos hilos (conexiones + InnoDB)"
  run "ps -o pid,nlwp,comm -p \$(cpid mysql-primary)"
  run "ps -L -p \$(cpid mysql-primary) -o comm= | sed 's/-[0-9]*\$//' | sort | uniq -c | sort -rn | head -15"
  run "mx mysql-primary -e \"SHOW GLOBAL STATUS LIKE 'Threads_%';\""
  pausa
  echo "  Redis: hilo principal + io-threads + hilos bio_* en segundo plano"
  run "ps -L -p \$(cpid redis-primary) -o tid,comm"
  echo "  nginx (LB): procesos, no hilos (master + workers)"
  run "ps -o pid,ppid,nlwp,comm -p \$(paste -sd, $(cg_path lb)/cgroup.procs)"
  run "top -H -b -n 1 -p \$(cpid mysql-primary) | head -14"
}

paso_3() {
  titulo "3. Modulo II: CPU (cpu.max y throttling)"
  local p; p=$(cg_path app1)
  run "cat $p/cpu.max $p/memory.max $p/memory.high $p/pids.max; cat /proc/\$(cpid app1)/oom_score_adj"
  medir() {
    local a b
    a=$(leer_cgroup app1)
    ./load.sh "demo_$1" "$URL_LB/cpu?ms=5" 10 10 1 2>/dev/null | tail -1 | \
      python3 -c 'import sys,json; r=json.loads(sys.stdin.read()); print("  rps=%.1f  p99=%.1f ms  errores=%d" % (r["rps"], r["p99_s"]*1000, r["errors"]))'
    b=$(leer_cgroup app1)
    echo "$a $b" | awk '{printf "  app1: CPU usada=%.2f s  periodos limitados=%d  tiempo limitado=%.2f s\n", ($4-$1)/1e6, $5-$2, ($6-$3)/1e6}'
  }
  echo; echo '  Con --cpus 1 (cpu.max = 100000 100000):'; medir cpu1
  pausa
  run "docker update --cpus 0.5 app1 app2 >/dev/null; cat $p/cpu.max"
  echo '  Con --cpus 0.5 (cpu.max = 50000 100000):'; medir cpu05
  run "docker update --cpus 1 app1 app2 >/dev/null; cat $p/cpu.max"
}

paso_4() {
  titulo "4. Modulo II: memory.max (OOM) y oom_score_adj"
  run "for c in mysql-primary app1 assets redis-primary; do printf '%-14s oom_score_adj=%5s  oom_score=%s\n' \$c \$(cat /proc/\$(cpid \$c)/oom_score_adj) \$(cat /proc/\$(cpid \$c)/oom_score); done"
  pausa
  run "sudo -v; ./experimento_oom.sh"
  run "sudo dmesg -T | grep -E 'Memory cgroup out of memory' | tail -1"
}

paso_5() {
  titulo "5. Modulo II: memory.high (estrangulamiento sin OOM)"
  sudo -v
  local c=ha-mem-demo cg cur lim o0 o1 t0 t1
  docker rm -f "$c" >/dev/null 2>&1
  trap 'docker rm -f ha-mem-demo >/dev/null 2>&1' EXIT
  run "docker run -d --name $c --label proyecto-ha.memory-test=proyecto-ha --network none --memory 128m --memory-swap 128m redis:7.4 redis-server --save '' --appendonly no >/dev/null"
  for i in $(seq 1 20); do docker exec "$c" redis-cli ping 2>/dev/null | grep -qx PONG && break; sleep 0.5; done
  cg=$(cg_path "$c")
  run "docker exec $c redis-benchmark -t set -n 30000 -d 1024 -r 100000000 -q >/dev/null 2>&1; cat $cg/memory.current"
  echo '  Sin memory.high:'
  run "docker exec $c redis-benchmark -t set -n 3000 -c 10 -d 1024 -r 100000000 --csv | tail -1"
  cur=$(cat "$cg/memory.current"); lim=$((cur - 16*1024*1024))
  run "echo $lim | sudo tee $cg/memory.high"
  echo '  Con memory.high 16 MiB por debajo del uso (20 s de carga, muestras cada 2 s):'
  o0=$(docker exec "$c" redis-cli INFO stats | awk -F: '/^total_commands_processed/{print $2+0}'); t0=$(now)
  timeout 20 docker exec "$c" redis-benchmark -t set -n 3000 -c 10 -d 1024 -r 100000000 -q >/dev/null 2>&1 &
  local bp=$!
  for i in $(seq 1 10); do
    printf '  current=%s  ' "$(cat "$cg/memory.current")"
    grep -E '^(high|max|oom_kill) ' "$cg/memory.events" | tr '\n' ' '
    printf ' PSI: %s\n' "$(head -1 "$cg/memory.pressure" | cut -d' ' -f2)"
    kill -0 "$bp" 2>/dev/null || break
    sleep 2
  done
  sudo pkill -f 'redis-benchmark -t set -n 3000' 2>/dev/null; wait "$bp" 2>/dev/null; t1=$(now)
  echo max | sudo tee "$cg/memory.high" >/dev/null
  o1=$(docker exec "$c" redis-cli INFO stats | awk -F: '/^total_commands_processed/{print $2+0}')
  awk -v a="$t0" -v b="$t1" -v x="$o0" -v y="$o1" 'BEGIN{printf "\n  Rendimiento con memory.high: %.1f ops/s (en %.1f s)\n", (y-x)/(b-a), b-a}'
  run "docker inspect -f 'Redis vivo={{.State.Running}} OOMKilled={{.State.OOMKilled}}' $c"
}

paso_6() {
  titulo "6. Modulo III: page cache (frio vs caliente) y escritura con fsync"
  sudo -v
  local d tmp; d=$(dev_raiz); tmp=$(mktemp)
  run "df -hT / | tail -1; docker info 2>/dev/null | grep 'Storage Driver'"
  run "docker inspect -f '{{range .Mounts}}{{.Type}} {{.Source}} -> {{.Destination}}{{println}}{{end}}' assets mysql-primary"
  pausa
  run "sync; echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null; grep ^Cached: /proc/meminfo"
  stdbuf -oL iostat -dxm "$d" 1 > "$tmp" 2>&1 & local ip=$!
  sleep 1
  echo '  FRIO (tras vaciar la page cache):'; leer_100; sleep 1
  echo '  CALIENTE (los mismos 100 archivos):'; leer_100; sleep 1
  kill "$ip" 2>/dev/null; wait "$ip" 2>/dev/null
  echo "  iostat de $d durante las dos lecturas (las lecturas de disco solo aparecen en frio):"
  iostat_resumen "$tmp" "$d"
  pausa
  echo '  Escritura: 300 PUT a MySQL (redo log + binlog con fsync, primario y replica)'
  stdbuf -oL iostat -dxm "$d" 1 > "$tmp" 2>&1 & ip=$!
  local t0 t1 base; t0=$(now); base=$((30000000000 + $(date +%s)))
  for i in $(seq 1 300); do curl -fsS -m 8 -o /dev/null -X PUT "http://127.0.0.1:8080/item/$((base+i))"; done
  t1=$(now); sleep 1; kill "$ip" 2>/dev/null; wait "$ip" 2>/dev/null
  awk -v a="$t0" -v b="$t1" 'BEGIN{printf "  300 PUT en %.2f s = %.1f escrituras/s\n", b-a, 300/(b-a)}'
  iostat_resumen "$tmp" "$d"
  rm -f "$tmp"
}

paso_7() { titulo "7. Failover: caida de una replica de la app (LB)"; run "./probar_falla_app.sh | tail -8"; }
paso_8() { titulo "8. Failover: caida del primario Redis (Sentinel)"; run "./probar_falla_redis.sh | tail -10"; }
paso_9() {
  titulo "9. Failover: caida del primario MySQL (dbwatch + db-proxy)"
  run "docker exec -e MYSQL_PWD=$MYSQL_ROOT_PW mysql-replica mysql -uroot -e 'SHOW REPLICA STATUS\G' | grep -E 'Running:|Seconds_Behind'"
  run "./probar_falla_db.sh | tail -12"
  run "cat run/dbwatch.log"
}

case "${1:-lista}" in
  0|1|2|3|4|5|6|7|8|9) "paso_$1" ;;
  lista) printf '%s\n' '0 preparar y limpiar' '1 desplegar stack' '2 hilos (Modulo I)' '3 CPU cpu.max (Modulo II)' '4 OOM memory.max (Modulo II)' '5 memory.high (Modulo II)' '6 E/S page cache y fsync (Modulo III)' '7 failover app' '8 failover Redis' '9 failover MySQL' ;;
  *) echo "Uso: ./demo.sh 0..9 | lista" >&2; exit 2 ;;
esac
