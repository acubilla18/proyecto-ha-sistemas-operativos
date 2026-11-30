# Proyecto de alta disponibilidad: versión de trabajo

El laboratorio se ha ejecutado en Ubuntu 26.04.1 ARM64 sobre UTM. Esta versión todavía necesita verificación desde cero y pruebas en Windows/AMD64 antes de considerarse lista para entregar.

## Observado en la máquina del equipo

- Redis y su réplica sincronizaron y Sentinel promovió la réplica en un ensayo. El servidor anterior volvió como réplica.
- MySQL replicó con GTID y semisíncrono activo. En un fallo controlado se verificaron diez escrituras confirmadas antes del fallo en la réplica promovida. El primario antiguo quedó detenido y debe reincorporarse con cuidado.
- La ruta de aplicación, balanceador, caché y base de datos respondió después de corregir el proxy.
- Se midieron tres repeticiones de escalado con una, dos y tres réplicas de aplicación, además de tres cargas de un archivo estático.
- Tres ensayos de memory.high produjeron presión y llegaron al tiempo máximo sin un p99 válido; los tres Redis seguían vivos. Otros tres ensayos aislados produjeron OOM según Docker.

Los datos anteriores provienen de las salidas compartidas durante la ejecución, no prueban disponibilidad ni integridad bajo cualquier escenario. El sondeo de MySQL usó una lectura que podía estar en caché. El script `falla.sh` inyecta fallos y no restaura automáticamente la topología. Las pruebas requieren contenedores y son para laboratorio.

## Pendiente antes de entregar

- Repetir los ensayos de recuperación; solo se realizó uno por tipo. Diseñar y verificar la reincorporación segura de MySQL.
- Medir p99 con presión de memoria sin agotar el tiempo; revisar los registros OOM y de E/S.
- Validar una instalación limpia completa y la reutilización de volúmenes sin pérdida de datos. La rutina de inicio detiene la ejecución ante nombres o volúmenes ya existentes, por seguridad.
- Probar en Linux AMD64 en Windows. La compatibilidad del proyecto no se ha probado en esa arquitectura.
- Completar evidencias con PS1 personalizado, capturas y el informe; verificar requisitos contra el enunciado original.

Las credenciales de ejemplo son solo para el laboratorio. No corresponden a un entorno de producción.
