# Guion de la demostración en vivo — Proyecto HA (Sistemas Operativos 0689, 1IL143)

Kenneth maneja el teclado durante toda la demo. Cada integrante habla en su bloque mientras Kenneth ejecuta.
Los nombres van como Integrante A–E; reemplácenlos.

| Integrante | Bloque | Pasos de `demo.sh` | Tiempo aprox. |
|---|---|---|---|
| A (Kenneth) | Introducción, arquitectura, despliegue | 1 | 3 min |
| B | Módulo I: procesos e hilos | 2 | 3 min |
| C | Módulo II: CPU (`cpu.max`) | 3 | 3 min |
| D | Módulo II: memoria (OOM, `oom_score_adj`, `memory.high`) | 4, 5 | 4 min |
| E | Módulo III: almacenamiento y E/S | 6 | 3 min |
| B, C, E | Failover: app (B), Redis (C), MySQL (E) | 7, 8, 9 | 3 min |
| A (Kenneth) | Cierre y resultados con 3 repeticiones | — | 1 min |

Total: unos 20 minutos. Si les dan menos tiempo, recorten primero el paso 5 (memory.high) y el segundo bloque del paso 6 (escritura).

Cada pausa `[Enter para continuar]` es el momento en que el que habla explica lo que se ve. Kenneth pulsa Enter cuando el que habla termina.

Todos deben estudiar los tres módulos: la defensa individual pregunta un tema al azar de cada módulo, no solo el que presentaron.

---

## Antes de empezar (30 minutos antes, sin público)

1. Laptop conectado a la corriente. Desactivar suspensión y notificaciones.
2. Abrir Ubuntu (WSL) y ampliar la fuente de la terminal (Ctrl + rueda) para que se lea desde el fondo.
3. Ejecutar:
   ```bash
   cd ~/proyecto-ha-sistemas-operativos
   git pull
   source sesion.sh
   ./demo.sh 0
   ```
   Debe mostrar `Cgroup Version: 2`, las cuatro imágenes `OK`, `sudo activo` y `Laboratorio limpio`.
4. Ensayo completo una vez (`./demo.sh 1` a `./demo.sh 9`). Luego `./demo.sh 0` para dejarlo limpio otra vez.
5. Justo antes de entrar: `sudo -v` (el permiso de sudo dura unos 15 minutos).
6. Tener abiertos el respaldo: la grabación de pantalla y la carpeta `results/` de las corridas del 4 de diciembre.

El stack no necesita internet: las imágenes ya están descargadas. `docker build` de la app usa la caché local; no ejecuten `docker system prune` antes de la demo.

---

## Paso 1 — Despliegue (Integrante A)

**Comando:** `./demo.sh 1`

**Qué decir mientras corre (tarda 40–60 s):**
- La arquitectura: el LB nginx reparte entre dos réplicas de la app Node. La app lee primero de Redis y, si no está, de MySQL (cache-aside). Los estáticos los sirve otro nginx.
- Redis tiene primario, réplica y 3 Sentinels (quórum 2). MySQL tiene primario y réplica semisíncrona con GTID; un vigilante (`dbwatch.sh`) promueve la réplica y reapunta un proxy TCP.
- Todo lo levanta un solo script, sin pasos manuales.

**Qué señalar en pantalla:**
- El tiempo total de despliegue.
- La tabla de límites: cada contenedor tiene `cpus`, `mem`, `pids` y `oom_adj` propios. MySQL tiene `-900` (el último que el kernel mataría) y Redis `+800` (el primero, porque es caché y se puede reconstruir).
- Las tres consultas: `/item/2` primero dice `"src":"db"`, la segunda vez `"src":"cache"`, y `/dbitem/2` va siempre a MySQL.

---

## Paso 2 — Módulo I: procesos e hilos (Integrante B)

**Comando:** `./demo.sh 2` (tiene dos pausas)

**Qué decir:**
- **app1:** son 3 procesos (el primario de `cluster` y 2 workers). Cada worker tiene sus hilos de libuv (`libuv-worker`), que hacen el trabajo bloqueante como `pbkdf2` o el DNS. `pids.current` cuenta tareas, es decir hilos, no procesos: por eso da 29.
- **MySQL:** un solo proceso con unos 42 hilos. Usa un hilo por conexión (`connection`) y además hilos internos de InnoDB: `ib_io_rd`/`ib_io_wr` para E/S, `ib_log_*` para el redo log, `ib_pg_flush` para vaciar páginas sucias.
- **Redis:** el hilo principal ejecuta los comandos uno a uno. Los `io_thd_*` solo leen y escriben sockets, y los `bio_*` cierran archivos, hacen el fsync del AOF y liberan memoria en segundo plano.
- **nginx:** escala con procesos (master + workers), cada uno con un solo hilo y un bucle de eventos.
- `top -H` muestra los hilos de MySQL como filas separadas, con su propio uso de CPU.

**Pregunta probable:** ¿por qué Node usa `cluster` si ya tiene hilos? Porque el JavaScript corre en un solo hilo por proceso; los hilos de libuv solo hacen E/S y tareas bloqueantes. Para usar más de una CPU hacen falta varios procesos.

---

## Paso 3 — Módulo II: CPU (Integrante C)

**Comando:** `./demo.sh 3` (una pausa)

**Qué decir:**
- `cpu.max = 100000 100000` significa 100 ms de CPU por cada periodo de 100 ms, es decir 1 CPU. Con `--cpus 0.5` pasa a `50000 100000`.
- Cada petición `/cpu?ms=5` gasta 5 ms de CPU, así que el techo es 1000 / 5 = 200 peticiones/s por réplica. Con dos réplicas son unas 400.
- Al bajar a 0.5 CPU, el rendimiento cae a la mitad y el p99 sube: las peticiones esperan a que vuelva el siguiente periodo. `nr_throttled` cuenta los periodos en que el cgroup agotó su cuota.

**Valores esperados (en vivo, 1 repetición):** unas 410 rps con 1 CPU y unas 205 con 0.5. La CPU usada por app1 baja de unos 10 s a unos 5 s en los 10 s de carga.

**Resultados del informe (3 repeticiones):** 411.1 contra 205.9 rps; p99 79.9 contra 188.9 ms. En escalado: 200.9, 356.6 y 582.7 rps con 1, 2 y 3 réplicas, frente al ideal de 200, 400 y 600.

---

## Paso 4 — Módulo II: OOM y oom_score_adj (Integrante D)

**Comando:** `./demo.sh 4` (una pausa)

**Qué decir:**
- `oom_score` es lo que el kernel usa para elegir a quién matar; `oom_score_adj` lo desplaza. Por eso MySQL tiene un puntaje bajo y Redis uno alto.
- El experimento llena un Redis aislado (sin red, para no tocar el stack) hasta su `memory.max` de 96 MiB. El kernel mata el proceso dentro del cgroup: Docker marca `OOMKilled=true` y `ExitCode=137` (128 + 9, SIGKILL).
- La línea de `dmesg` dice `Memory cgroup out of memory`: el OOM es del cgroup, no del sistema entero. Los demás contenedores siguen vivos.

**Resultados del informe:** 3 de 3 con OOM, en unos 1.8 s.

---

## Paso 5 — Módulo II: memory.high (Integrante D)

**Comando:** `./demo.sh 5` (dura unos 30 s)

**Qué decir:**
- `memory.max` es un límite duro: si se supera, OOM. `memory.high` es un límite blando: si se supera, el kernel no mata, sino que obliga al proceso a recuperar memoria antes de cada nueva asignación y lo frena.
- Las muestras enseñan cómo sube el contador `high` en `memory.events`, la presión de memoria (PSI) y que `oom_kill` se queda en 0.
- Al final: el rendimiento cae de miles de operaciones por segundo a decenas, pero Redis sigue vivo.

**Resultados del informe:** de unos 5800 ops/s a 17.9 y 49.3 ops/s (2 de 3 repeticiones; en la tercera el kernel recuperó memoria y el uso bajó del umbral). En el experimento largo, 60 000 SET no terminaron en 60 s, con PSI `full` del 84 % y 0 OOM.

**Si no se ve freno en vivo** (el contador `high` no sube): decirlo tal cual y mostrar el resultado del informe. Es lo que pasó en una repetición y tiene explicación.

---

## Paso 6 — Módulo III: page cache y escritura (Integrante E)

**Comando:** `./demo.sh 6` (dos pausas)

**Qué decir:**
- El disco es un archivo `.vhdx` de WSL formateado en ext4. `lsblk` dice `ROTA=1`, pero es un disco virtual sobre un SSD: no es un HDD.
- Los contenedores escriben sobre overlayfs (capas de la imagen), mientras que los datos de MySQL y Redis van en volúmenes, que evitan la capa de copia en escritura.
- **Lectura:** se vacía la page cache con `drop_caches` y se leen 100 archivos de 1 MiB dos veces. En frío, `iostat` muestra lecturas de disco (`r/s`, `rMB/s`). En caliente, no hay lecturas de disco: todo sale de RAM. La diferencia de velocidad es pequeña porque el cuello de botella es el camino HTTP (LB y `assets`, 1 CPU cada uno), no el disco.
- **Escritura:** cada PUT obliga a MySQL a hacer fsync del redo log y del binlog, en el primario y en la réplica. Por eso `f/s` (flushes por segundo) es alto aunque se escriben pocos MB/s. El costo es la durabilidad: a cambio no se pierden escrituras confirmadas.

**Resultados del informe:** frío 177.8 MiB/s, caliente 216.7 MiB/s, y 622 lecturas de disco/s solo en frío. 65.7 PUT/s con unas 1270 escrituras/s y unos 650 flushes/s, y `%util` de unos 50 %.

---

## Pasos 7, 8, 9 — Failover (B, C y E)

Ejecutarlos en este orden. El 9 deja el primario MySQL antiguo detenido, así que va el último.

**Paso 7 — app (Integrante B):** `./demo.sh 7`
- Se mata `app1` con SIGKILL mientras un sondeo hace unas 18 peticiones por segundo. El LB detecta el fallo de conexión, reintenta en `app2` (`proxy_next_upstream`) y saca a `app1` durante 5 s (`max_fails=1 fail_timeout=5s`).
- Esperado: `Errores(no 2xx)=0` y recuperación de unos 0.5 s.

**Paso 8 — Redis (Integrante C):** `./demo.sh 8`
- Se mata el primario Redis. Los Sentinels lo marcan caído a los 3 s (`down-after-milliseconds`), votan (quórum 2) y promueven la réplica. Mientras tanto la app no falla: si Redis no responde en 300 ms, lee de MySQL.
- Esperado: `Errores=0`, unos 5.3 s hasta la promoción, y el antiguo primario vuelve como réplica.

**Paso 9 — MySQL (Integrante E):** `./demo.sh 9`
- Antes del fallo se confirman 10 escrituras. `dbwatch` detecta la caída, aplica todo el relay log, promueve la réplica y reapunta `db-proxy`. Después se comprueba que las 10 escrituras siguen ahí (RPO 0, gracias al semisíncrono).
- Esperado: 10 de 10 escrituras y unos 3.2–4 s de recuperación. Puede aparecer **un** `ERROR 000`: una petición esperó unos 3 s hasta que el proxy cambió y el sondeo la cortó. No es un 5xx del stack. Explicarlo así: detectar más rápido arriesga falsos positivos y split-brain; por eso `dbwatch` exige que Docker confirme que el primario está detenido.

**Resultados del informe:** app 3/3 con 0 errores (0.47–0.49 s); Redis 3/3 con 0 errores (5.30–5.47 s); MySQL 3.50 s de promedio (antes 5.20 s con la detección original), 30/30 escrituras conservadas, y 2 de 3 corridas con una petición que pasó los 3 s.

---

## Cierre (Integrante A)

- Todo es reproducible con scripts. Las cifras del informe son el promedio de 3 repeticiones con p99, tomadas en este mismo laptop.
- Resumen en una frase por módulo: los hilos y procesos se ven en `ps -L`; el kernel aplica los límites con cgroups v2 y se puede medir su efecto; el almacenamiento se ve en la page cache y en el costo del fsync.

---

## Si algo falla en vivo

| Problema | Qué hacer |
|---|---|
| `stack_up.sh` falla | `./stack_reset.sh && ./stack_up.sh`. Si falla otra vez, pasar a la grabación. |
| `sudo` pide contraseña a mitad de un paso | Escribirla; es normal (expira a los ~15 min). |
| Un paso de carga da números raros | Decirlo y mostrar el resultado del informe (3 repeticiones). |
| Paso 8 o 9 falla | No repetir en vivo. Mostrar `results/falla_*` y `run/dbwatch.log` de las corridas del 4 de diciembre. |
| Se cuelga una terminal | Ctrl+C, `./demo.sh 0`, `./demo.sh 1`, y seguir desde el paso donde iban. |
