# GPS colaborativo V5.2 — compatibilidad con el esquema desplegado

## Alcance y garantías

El transmisor GPS V4 del conductor conserva su autenticación, RPC y servicio en
segundo plano. El GPS colaborativo es independiente, optativo y de sesión
anónima; no inicia por sí solo ni sustituye una sesión de conductor. El SDK de
Supabase Flutter permite entregar un `captchaToken` en
`signInAnonymously`; `GatewaySupabaseGpsColaborativo` acepta un proveedor
inyectable de ese token para conectar el CAPTCHA que se configure en Supabase.
No se solicita registro convencional al pasajero.

La colaboración se detiene cuando la app sale del primer plano, se revoca el
permiso, se pierde el flujo GPS, cambia la sesión o se desactiva manualmente.
No solicita ubicación en segundo plano. La posición principal consultada en
unidades solo sirve para elegir localmente una candidata: el servidor vuelve a
validar autorización, ruta, vigencia, calidad, proximidad, movimiento,
consentimiento, caducidad y cuotas antes de aceptar una observación.

Cada muestra lleva un `sample_id` estable entre reintentos. Las revocaciones
que no pueden llegar al servidor se guardan ligadas al UUID anónimo original y
no se aplican a otra sesión. Las muestras mock se descartan. El cliente aplica
backoff y descarta las muestras al vencer. Consentimiento y recepción usan el
mismo advisory lock por sesión; las cuotas usan locks independientes por
sesión y unidad, sin bloquear filas de `unidades`.

El algoritmo requiere tres capturas distintas y movimiento conjunto medible,
referencias GPS principales históricas válidas, compatibilidad de unidad/ruta/
recorrido/tiempo, velocidad y rumbo confiables, proximidad y continuidad del
trazado. La posición consolidada conserva al menos 75 % de peso principal y
como máximo 25 % colaborativo. Ante duda, se conserva la posición principal.
Las posiciones consolidadas solo se escriben en la tabla privada de evaluación:
no actualizan `unidades`, `coordenadas_log`, mapa ni el ETA público.

## ETA y llegadas reales

El worker mantiene el ETA público actual. El repositorio consulta lecturas
`coordenadas_log` por `id_unidad`, `id_ruta`, `origen_dato='real'` e
`id_conductor`, relacionado con un conductor actualmente activo, asignado a la
unidad y con rol principal. Filtra edad, tolerancia futura y precisión. La fila
de referencia se identifica por `id_log`; no se infiere su rol a partir de
lecturas históricas sin identificar.

No existe `fn_registrar_llegada` en el esquema desplegado. El backend ya no
invoca esa función ni usa una sola lectura cercana para escribir
`tiempo_real_min`. `llegadasRegistradas` permanece en la respuesta del servicio
por compatibilidad, pero vale cero hasta que haya evidencia de llegada
inequívoca. Las estimaciones experimentales siguen emparejadas por unidad, ruta,
parada, posición y referencia temporal; su tiempo real y errores permanecen
nulos mientras no se pueda validar una llegada.

El esquema actual no identifica un recorrido: `id_unidad` y `id_ruta` no
distinguen dos vueltas sucesivas de la misma unidad. El paso incremental
necesario antes de registrar llegadas es crear un `id_recorrido` persistente y
asociarlo a cada estimación; guardar eventos de llegada con unicidad
`(id_recorrido, id_parada)` y los `id_log` que los justifican; y validar que las
lecturas reales del conductor principal autorizado muestran aproximación,
entrada geoespacial y una permanencia acotada. Una parada indefinida, una única
coordenada o un cambio de ruta no bastan. Una RPC privada de backend podría
actualizar solo `estimaciones_eta.tiempo_real_min` y los campos experimentales
no generados, enlazando ETA y llegada del mismo recorrido. No se debe inventar
el recorrido ni ejecutar esa escritura hasta desplegar y verificar esa
identidad.

El respaldo ETA usa distancia del trazado y velocidad GPS real vigente; no
inventa velocidades ni tiempos. Si faltan datos se conserva el estado “ETA no
disponible”. Google Directions se limita con caché de 60 s, presupuesto por
minuto (`GOOGLE_MAPS_PRESUPUESTO_POR_MINUTO`, default 30) e intervalo por
unidad. Al agotarse el presupuesto, el cálculo usa el respaldo geoespacial solo
si existe velocidad real utilizable; la clave permanece únicamente en backend.

## SQL V5.2 y seguridad

La propuesta nueva es
[`006_gps_colaborativo_v5_propuesta.sql`](../../backend-sql/proposals/006_gps_colaborativo_v5_propuesta.sql).
No se ejecutó. El esquema confirmado usa `coordenadas_log.id_conductor`,
`origen_dato` varchar, `estado_operativo` varchar(30), y PostGIS en `public`.
La propuesta no depende de columnas GPS auxiliares, de triggers alternativos ni
de una RPC de llegada. No añade columnas a las tablas públicas ni cambia la
recepción GPS principal o su trigger
`trg_sincronizar_posicion_unidad`.

Ejecutar primero
[`006_gps_colaborativo_v5_preflight.sql`](../../backend-sql/proposals/006_gps_colaborativo_v5_preflight.sql)
en staging para verificar tipos exactos y longitudes, constraints, funciones,
dependencias, permisos efectivos, PostGIS y el trigger real. Su matriz de ACL
es informativa: la introspección inicial puede mostrar escrituras cliente
efectivas.

La corrección independiente
[`006_eta_client_write_security_v5_2.sql`](../../backend-sql/proposals/006_eta_client_write_security_v5_2.sql)
revoca INSERT, UPDATE, DELETE y TRUNCATE (incluidos grants por columna) de
`anon` y `authenticated` sobre rutas, paradas y estimaciones ETA, además de
permisos cliente sobre la secuencia ETA. No revoca SELECT y explicita en
`service_role` únicamente los privilegios de escritura que ya tenía efectivos
antes de retirar grants de `PUBLIC`. No es parte del rollback colaborativo.
Después de aplicarla en staging, volver a ejecutar el preflight y confirmar que
no quedan permisos efectivos de escritura de cliente.

La propuesta colaborativa V5.2 exige que esa corrección esté aplicada. Mantiene
las tablas de observaciones y evaluación en `moviqro_privado`; no modifica
datos históricos, estados operativos, ETA público, permisos de ETA ni el
transmisor GPS principal.

Las tablas privadas tienen RLS sin acceso directo desde clientes ni
`service_role` vía tabla. Los wrappers públicos son `SECURITY INVOKER`; las
implementaciones privadas son `SECURITY DEFINER`, con `search_path` seguro y
referencias de esquema explícitas. Solo `authenticated` puede ejecutar las dos
RPC colaborativas de pasajero; `anon` y `service_role` no reciben esos permisos.
RPC públicas separadas y restringidas a `service_role` dan al worker acceso a
lotes y escrituras sin exponer las tablas. `moviqro_privado` debe quedar fuera
de `pgrst.db_schemas`.

Las pruebas intentan INSERT con ambos roles y verifican los cuatro permisos de
escritura, permisos por columna, secuencia ETA, SELECT público y escritura
backend preservada. También usan `id_conductor`, envían una lectura de staging
por `gps_recibir` y verifican que el trigger real sincronice `unidades`.

El interruptor global `habilitada` comienza en `false`. Las observaciones,
posiciones experimentales y ETAs tienen retención configurable (24 h por
defecto). El worker solicita purga cada hora; no se instala ni habilita
`pg_cron`. La RPC `gps_colaboracion_desactivar_emergencia()` y el archivo
[`006_gps_colaborativo_v5_disable.sql`](../../backend-sql/proposals/006_gps_colaborativo_v5_disable.sql)
deshabilitan y revocan consentimientos sin borrar filas ni tocar GPS principal.
El archivo
[`006_gps_colaborativo_v5_rollback.sql`](../../backend-sql/proposals/006_gps_colaborativo_v5_rollback.sql)
sí es destructivo: detiene y elimina los objetos privados; no usarlo como
interruptor de emergencia y exportar/retener datos primero.
La corrección independiente de permisos no se revierte con ese archivo.

Las pruebas
[`006_gps_colaborativo_v5_tests.sql`](../../backend-sql/proposals/006_gps_colaborativo_v5_tests.sql)
son solo para staging/desechable. Exigen marcar explícitamente
`moviqro.test_environment=staging`; las pruebas funcionales requieren un usuario
anónimo y una unidad de staging con conductor principal activo, dos lecturas
reales recientes y en movimiento (`moviqro.test_user_id`,
`moviqro.test_unit_id`). Las escrituras se ejecutan en una transacción que
termina con `ROLLBACK`. La llegada permanece nula: no existe aún identidad de
recorrido. La concurrencia se verifica con el procedimiento de dos sesiones
incluido en el archivo; no se habilita ninguna extensión de prueba.

Para una base desechable, reconstruir staging desde un snapshot de esquema
revisado del despliegue (sin datos de producción), conservando tipos, funciones
GPS existentes, roles y trigger real; no aplicar la migración histórica 005
como requisito ni crear columnas sustitutas para pasar el preflight.

## Procedimiento de despliegue (no ejecutado)

1. Preparar una rama/base staging desde el esquema desplegado, sin datos de
   producción; no ejecutar la migración histórica
   `backend-sql/migrations/005_gps_colaborativo.sql`.
2. Ejecutar el preflight de solo lectura y guardar su matriz de ACL inicial.
3. Aplicar `006_eta_client_write_security_v5_2.sql` en staging; no modificar
   permisos en producción como parte de esta revisión.
4. Repetir el preflight y confirmar que clientes conservan SELECT, no conservan
   ninguna escritura efectiva, `service_role` mantiene sus permisos y el
   trigger GPS real permanece activo.
5. Revisar y aplicar la propuesta colaborativa 006 solo en una base
   staging/desechable. Ejecutar los tests SQL con fixtures preparados y revisar
   RLS, cuotas, duplicados, caducidad, retención y conservación del GPS principal.
6. Configurar Supabase Anonymous Sign-Ins, CAPTCHA y límites antiabuso. Probar el
   proveedor de token CAPTCHA conectado a `signInAnonymously(captchaToken: ...)`.
   Mantener `habilitada=false` hasta completar pruebas físicas.
7. Desplegar el worker con service role solo en backend. Verificar primero ETA
   principal, luego los RPC experimentales, logs sin coordenadas y ejecución de
   la retención. Definir un presupuesto Google compatible con la cuota del
   proyecto.
8. Habilitar el interruptor de colaboración solo mediante un cambio operativo
   revisado en la base staging. No habilitar publicación de posiciones ni
   sustituir el ETA público.
9. Desplegar clientes optativos y observar resultados. Ante anomalías, ejecutar
   [`006_gps_colaborativo_v5_disable.sql`](../../backend-sql/proposals/006_gps_colaborativo_v5_disable.sql)
   como desactivación no destructiva; reservar
   [`006_gps_colaborativo_v5_rollback.sql`](../../backend-sql/proposals/006_gps_colaborativo_v5_rollback.sql)
   para retirada final, después de detener workers y preservar datos.

## Validación física con dos dispositivos

Realizarla con una build apuntando únicamente a staging y dos teléfonos físicos:

1. En el dispositivo A iniciar sesión como conductor autorizado de una unidad
   en ruta. Confirmar que el stream en segundo plano continúa escribiendo
   `origen_dato='real'` en `coordenadas_log`.
2. En el dispositivo B cerrar la sesión de conductor, activar voluntariamente
   la colaboración y conceder ubicación precisa. Confirmar sesión anónima y
   CAPTCHA si está habilitado; no solicitar registro de pasajero.
3. Mantener B junto a A, a menos de 15 m, mientras ambos se desplazan durante al
   menos tres muestras distintas. Confirmar aceptación server-side y la
   referencia principal histórica correspondiente a cada muestra.
4. Repetir detenido, separados, con rumbo/velocidad incompatibles, precisión
   pobre, permisos revocados, pérdida de red, cambio de sesión y consentimiento
   caducado. Confirmar rechazo/backoff/revocación pendiente y que nunca se
   reutiliza esa revocación en otra sesión.
5. Desactivar y minimizar B. Verificar que no salen nuevas muestras, que las
   pendientes en memoria se limpian y que el GPS de A sigue transmitiendo en
   segundo plano.
6. Con consultas administrativas de staging comprobar trazabilidad por IDs,
   motivos de rechazo sin coordenadas en logs y resultados privados. Confirmar
   que `unidades`, `coordenadas_log`, el mapa y las estimaciones ETA públicas no
   reciben posiciones consolidadas.
7. Para ETA, comparar principal y consolidada en la misma parada/unidad/ruta/
   referencia. Confirmar diferencia y ETA no disponible cuando falten datos.
   El error contra tiempo real y el registro de llegada quedan bloqueados hasta
   que exista `id_recorrido` y evidencia de llegada validada; no generar
   llegadas de prueba a partir de proximidad. No declarar mejora con una sola
   prueba ni activar la posición consolidada en producción.

## Estado y limitaciones

- Las pruebas locales Flutter/backend se validan por separado; SQL no se ejecuta
  ni se afirma compatible hasta probarlo contra PostgreSQL desechable/staging.
- No se consultó ni modificó Supabase y no se ejecutó SQL en producción.
- CAPTCHA se deja como proveedor inyectable; el proyecto debe conectarlo con el
  proveedor/SDK que habilite en su despliegue de Supabase.
- GPS y CAPTCHA no demuestran presencia física ni evitan toda suplantación.
- El worker de fusión es experimental y tolera fallas independientemente del
  flujo principal de ETA; no hay publicación de posiciones fusionadas.
