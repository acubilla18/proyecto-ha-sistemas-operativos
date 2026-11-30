#!/usr/bin/env bash
# check_env.sh - verifica que el host sirve para el proyecto HA
echo "== OS =="; uname -a; head -4 /etc/os-release
echo "== Virtualizacion =="; systemd-detect-virt 2>/dev/null || echo "n/a"
echo "== CPUs / RAM =="; nproc; free -h
echo "== Version de cgroup (debe decir cgroup2fs) =="; stat -fc %T /sys/fs/cgroup
echo "== Controladores cgroup v2 =="; cat /sys/fs/cgroup/cgroup.controllers
echo "== PSI disponible (necesario para memory.pressure) =="; ls /proc/pressure 2>/dev/null || echo "NO hay /proc/pressure (puede requerir psi=1 en el kernel)"
echo "== Docker =="; docker --version
docker info 2>/dev/null | grep -Ei 'cgroup|storage driver|docker root dir'
echo "== Herramientas =="
for t in iostat pidstat hey wrk redis-benchmark redis-cli mysql node nginx jq; do
  printf '%-16s' "$t"; command -v "$t" || echo "FALTA"
done
echo "== Discos y planificador de E/S =="
lsblk -o NAME,TYPE,SIZE,ROTA,MOUNTPOINT
for f in /sys/block/*/queue/scheduler; do echo "$f: $(cat "$f")"; done
echo "== Puertos ocupados (8080, 3306, 6379, 26379) =="
ss -ltn | grep -E ':(8080|3306|6379|26379)\b' || echo "todos libres"
