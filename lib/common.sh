#!/usr/bin/env bash
# lib/common.sh - variables y funciones compartidas (usar con: source lib/common.sh)
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN="$ROOT/run"; RES="$ROOT/results"; mkdir -p "$RUN" "$RES"

NET=ha-net; SUBNET=172.28.0.0/24
IP_LB=172.28.0.10; IP_ASSETS=172.28.0.11
IP_RP=172.28.0.31; IP_RR=172.28.0.32
IP_S1=172.28.0.41; IP_S2=172.28.0.42; IP_S3=172.28.0.43
IP_MP=172.28.0.51; IP_MR=172.28.0.52; IP_DBX=172.28.0.53
app_ip() { echo "172.28.0.$((20 + $1))"; }          # app N -> 172.28.0.2N

# Credenciales de laboratorio (no reutilizar claves reales)
MYSQL_ROOT_PW=rootpw; APP_DB=appdb; APP_USER=app; APP_PW=apppw; REPL_USER=repl; REPL_PW=replpw

# Límites de kernel por servicio (ajustables por variable de entorno)
LIM_LB="--cpus ${LB_CPUS:-1} --memory 128m --memory-swap 128m --pids-limit 128 --oom-score-adj 0"
LIM_APP="--cpus ${APP_CPUS:-1} --memory 256m --memory-swap 256m --pids-limit 256 --oom-score-adj 300"
LIM_ASSETS="--cpus 1 --memory 128m --memory-swap 128m --pids-limit 128 --oom-score-adj 200"
LIM_REDIS="--cpus ${REDIS_CPUS:-2} --memory ${REDIS_MEM:-256m} --memory-swap ${REDIS_MEM:-256m} --pids-limit 64 --oom-score-adj 800"
LIM_MYSQL="--cpus 2 --memory 640m --memory-swap 640m --pids-limit 512 --oom-score-adj -900"
LIM_SMALL="--cpus 0.5 --memory 64m --memory-swap 64m --pids-limit 32 --oom-score-adj 0"

# Ruta del cgroup v2 de un contenedor (driver systemd o cgroupfs)
cg_path() {
  local id; id=$(docker inspect -f '{{.Id}}' "$1" 2>/dev/null) || return 1
  local p
  for p in "/sys/fs/cgroup/system.slice/docker-$id.scope" "/sys/fs/cgroup/docker/$id"; do
    [ -d "$p" ] && { echo "$p"; return 0; }
  done
  return 1
}

# PID del proceso principal del contenedor en el host
cpid() { docker inspect -f '{{.State.Pid}}' "$1"; }

# Ejecutar SQL en un contenedor mysql (clave por variable de entorno, no por argumento)
mx() { local c=$1; shift; docker exec -i -e MYSQL_PWD="$MYSQL_ROOT_PW" "$c" mysql -uroot "$@"; }

now() { date +%s.%N; }
ts()  { date +%F_%H-%M-%S; }
