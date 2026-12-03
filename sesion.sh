# sesion.sh - usar con:  source sesion.sh   (prompt de evidencia + cronometro)
export PS1='[\u@\h | Apellido-Nombre | 1SF134 | \D{%F %T}] \w \$ '
marca() { local t0 s e; t0=$(date +%s.%N); "$@"; s=$?; e=$(date +%s.%N); awk -v a="$t0" -v b="$e" -v c="$*" 'BEGIN{printf "[marca] %s -> %.2f s\n", c, b-a}'; return $s; }
sudo -v
