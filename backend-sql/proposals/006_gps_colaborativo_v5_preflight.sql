-- Preflight de compatibilidad V5.2. Solo lectura; ejecutar en staging.
DO $preflight$
DECLARE
  v_col record;
  v_tipo text;
  v_trigger_count integer;
BEGIN
  FOR v_col IN
    SELECT * FROM (VALUES
      ('coordenadas_log', 'id_log', 'bigint'),
      ('coordenadas_log', 'id_conductor', 'integer'),
      ('coordenadas_log', 'id_unidad', 'integer'),
      ('coordenadas_log', 'id_ruta', 'integer'),
      ('coordenadas_log', 'latitud', 'double precision'),
      ('coordenadas_log', 'longitud', 'double precision'),
      ('coordenadas_log', 'velocidad_kmh', 'double precision'),
      ('coordenadas_log', 'precision_gps_m', 'double precision'),
      ('coordenadas_log', 'fecha_hora', 'timestamp with time zone'),
      ('coordenadas_log', 'origen_dato', 'character varying'),
      ('coordenadas_log', 'punto_geom', 'geometry(Point,4326)'),
      ('conductores', 'id_conductor', 'integer'),
      ('conductores', 'auth_user_id', 'uuid'),
      ('conductores', 'id_unidad', 'integer'),
      ('conductores', 'nombre', 'character varying(150)'),
      ('conductores', 'dispositivo_id', 'character varying(150)'),
      ('conductores', 'rol_gps', 'character varying(15)'),
      ('conductores', 'activo', 'boolean'),
      ('unidades', 'id_unidad', 'integer'),
      ('unidades', 'id_ruta', 'integer'),
      ('unidades', 'numero_economico', 'character varying(50)'),
      ('unidades', 'placa', 'character varying(20)'),
      ('unidades', 'dispositivo_id', 'character varying(100)'),
      ('unidades', 'estado_operativo', 'character varying(30)'),
      ('rutas', 'id_ruta', 'integer'),
      ('rutas', 'activa', 'boolean'),
      ('paradas', 'id_parada', 'integer'),
      ('paradas', 'id_ruta', 'integer'),
      ('estimaciones_eta', 'id_estimacion', 'bigint'),
      ('estimaciones_eta', 'id_unidad', 'integer'),
      ('estimaciones_eta', 'id_parada_objetivo', 'integer'),
      ('estimaciones_eta', 'fuente_calculo', 'character varying(40)'),
      ('estimaciones_eta', 'condicion_trafico', 'character varying(30)'),
      ('estimaciones_eta', 'fecha_calculo', 'timestamp with time zone'),
      ('estimaciones_eta', 'tiempo_real_min', 'numeric(5,2)'),
      ('estimaciones_eta', 'error_absoluto_min', 'numeric(5,2)'),
      ('estimaciones_eta', 'error_porcentual', 'numeric(6,2)')
    ) AS expected(table_name, column_name, expected_type)
  LOOP
    IF pg_catalog.to_regclass('public.' || v_col.table_name) IS NULL THEN
      RAISE EXCEPTION 'Falta public.%', v_col.table_name;
    END IF;
    SELECT pg_catalog.format_type(a.atttypid, a.atttypmod)
      INTO v_tipo
      FROM pg_catalog.pg_attribute a
     WHERE a.attrelid = pg_catalog.to_regclass('public.' || v_col.table_name)
       AND a.attname = v_col.column_name
       AND NOT a.attisdropped;
    IF v_tipo IS DISTINCT FROM v_col.expected_type THEN
      RAISE EXCEPTION 'public.%.% esperado %, encontrado %',
        v_col.table_name, v_col.column_name, v_col.expected_type, COALESCE(v_tipo, '<ausente>');
    END IF;
  END LOOP;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_extension e
    JOIN pg_catalog.pg_namespace n ON n.oid = e.extnamespace
    WHERE e.extname = 'postgis' AND n.nspname = 'public'
  ) THEN
    RAISE EXCEPTION 'PostGIS no estÃ¡ en public; no instalar ni mover automÃ¡ticamente.';
  END IF;
  IF pg_catalog.to_regprocedure('public.gps_recibir(jsonb)') IS NULL
     OR pg_catalog.to_regprocedure('moviqro_privado.recibir_gps(jsonb)') IS NULL
     OR pg_catalog.to_regprocedure('public.gps_autorizacion()') IS NULL
     OR pg_catalog.to_regprocedure('public.fn_actualizar_ultima_posicion_unidad()') IS NULL THEN
    RAISE EXCEPTION 'Faltan funciones GPS existentes o sus firmas no coinciden.';
  END IF;
  IF pg_catalog.pg_get_function_arguments('public.gps_recibir(jsonb)'::regprocedure)
       IS DISTINCT FROM 'p_filas jsonb'
     OR pg_catalog.pg_get_function_arguments('moviqro_privado.recibir_gps(jsonb)'::regprocedure)
       IS DISTINCT FROM 'p_filas jsonb'
     OR (SELECT p.prorettype FROM pg_catalog.pg_proc p
         WHERE p.oid = 'public.gps_recibir(jsonb)'::regprocedure) <> 'jsonb'::regtype
     OR (SELECT p.prorettype FROM pg_catalog.pg_proc p
         WHERE p.oid = 'moviqro_privado.recibir_gps(jsonb)'::regprocedure) <> 'jsonb'::regtype THEN
    RAISE EXCEPTION 'El contrato de gps_recibir(p_filas jsonb) cambiÃ³.';
  END IF;
  SELECT pg_catalog.count(*) INTO v_trigger_count
  FROM pg_catalog.pg_trigger t
  WHERE t.tgrelid = 'public.coordenadas_log'::regclass
    AND t.tgname = 'trg_sincronizar_posicion_unidad'
    AND t.tgfoid = 'public.fn_actualizar_ultima_posicion_unidad()'::regprocedure
    AND t.tgenabled IN ('O', 'A')
    AND NOT t.tgisinternal
    AND (t.tgtype & 1) = 1
    AND (t.tgtype & 2) = 0
    AND (t.tgtype & 4) = 4;
  IF v_trigger_count <> 1 THEN
    RAISE EXCEPTION 'El trigger real de sincronizaciÃ³n de posiciÃ³n estÃ¡ ausente, duplicado o deshabilitado.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = 'moviqro_privado.recibir_gps(jsonb)'::regprocedure
      AND p.prosecdef
  ) THEN
    RAISE EXCEPTION 'moviqro_privado.recibir_gps(jsonb) debe conservar SECURITY DEFINER.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.estimaciones_eta'::regclass
      AND a.attname = 'error_absoluto_min' AND a.attgenerated = 's'
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.estimaciones_eta'::regclass
      AND a.attname = 'error_porcentual' AND a.attgenerated = 's'
  ) THEN
    RAISE EXCEPTION 'Las columnas de error ETA deben seguir siendo generadas.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_constraint c
    WHERE c.conrelid = 'public.coordenadas_log'::regclass
      AND c.contype = 'f'
      AND c.confrelid = 'public.conductores'::regclass
      AND c.conkey @> ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
        WHERE a.attrelid = c.conrelid AND a.attname = 'id_conductor')]::smallint[]
  ) THEN
    RAISE EXCEPTION 'Falta la FK confirmada de coordenadas_log a conductores.';
  END IF;
  IF pg_catalog.to_regrole('anon') IS NULL
     OR pg_catalog.to_regrole('authenticated') IS NULL
     OR pg_catalog.to_regrole('service_role') IS NULL THEN
    RAISE EXCEPTION 'Faltan los roles Supabase requeridos.';
  END IF;
  IF NOT has_function_privilege('authenticated', 'public.gps_recibir(jsonb)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.gps_recibir(jsonb)', 'EXECUTE')
     OR has_table_privilege('anon', 'public.coordenadas_log', 'INSERT')
     OR has_table_privilege('authenticated', 'public.coordenadas_log', 'INSERT') THEN
    RAISE EXCEPTION 'Los permisos efectivos de GPS principal no coinciden con el contrato desplegado.';
  END IF;
  IF pg_catalog.current_setting('pgrst.db_schemas', true) IS NOT NULL
     AND pg_catalog.strpos(pg_catalog.current_setting('pgrst.db_schemas', true), 'moviqro_privado') > 0 THEN
    RAISE EXCEPTION 'moviqro_privado aparece expuesto a PostgREST.';
  END IF;

  RAISE NOTICE 'Esquema, funciones y trigger GPS principal compatibles. No se escribieron filas.';
END
$preflight$;

SELECT
  c.conrelid::regclass AS tabla,
  c.conname AS restriccion,
  pg_catalog.pg_get_constraintdef(c.oid) AS definicion
FROM pg_catalog.pg_constraint c
WHERE c.conrelid IN (
  'public.coordenadas_log'::regclass,
  'public.conductores'::regclass,
  'public.unidades'::regclass,
  'public.rutas'::regclass,
  'public.paradas'::regclass,
  'public.estimaciones_eta'::regclass
)
ORDER BY 1, 2;

SELECT
  t.tgrelid::regclass AS tabla,
  t.tgname AS trigger,
  t.tgenabled AS habilitado,
  p.oid::regprocedure AS funcion
FROM pg_catalog.pg_trigger t
JOIN pg_catalog.pg_proc p ON p.oid = t.tgfoid
WHERE t.tgrelid IN ('public.coordenadas_log'::regclass, 'public.unidades'::regclass)
  AND NOT t.tgisinternal
ORDER BY 1, 2;

SELECT
  p.oid::regprocedure AS funcion,
  pg_catalog.pg_get_userbyid(p.proowner) AS propietario,
  p.prosecdef AS security_definer,
  p.proconfig AS configuracion
FROM pg_catalog.pg_proc p
WHERE p.oid IN (
  pg_catalog.to_regprocedure('public.gps_recibir(jsonb)'),
  pg_catalog.to_regprocedure('moviqro_privado.recibir_gps(jsonb)'),
  pg_catalog.to_regprocedure('public.gps_autorizacion()'),
  pg_catalog.to_regprocedure('public.fn_actualizar_ultima_posicion_unidad()')
)
ORDER BY 1;

SELECT
  d.refobjid::regprocedure AS funcion_base,
  pg_catalog.pg_describe_object(d.classid, d.objid, d.objsubid) AS objeto_dependiente,
  d.deptype AS tipo_dependencia
FROM pg_catalog.pg_depend d
WHERE d.refobjid IN (
  pg_catalog.to_regprocedure('public.gps_recibir(jsonb)'),
  pg_catalog.to_regprocedure('moviqro_privado.recibir_gps(jsonb)'),
  pg_catalog.to_regprocedure('public.fn_actualizar_ultima_posicion_unidad()')
)
ORDER BY 1, 2;

SELECT
  rol.rolname,
  tabla.nombre AS tabla,
  has_table_privilege(rol.rolname, tabla.nombre, 'SELECT') AS puede_leer,
  has_table_privilege(rol.rolname, tabla.nombre, 'INSERT') AS puede_insertar,
  has_table_privilege(rol.rolname, tabla.nombre, 'UPDATE') AS puede_actualizar,
  has_table_privilege(rol.rolname, tabla.nombre, 'DELETE') AS puede_eliminar,
  has_table_privilege(rol.rolname, tabla.nombre, 'TRUNCATE') AS puede_truncar,
  has_function_privilege(rol.rolname, 'public.gps_recibir(jsonb)', 'EXECUTE') AS puede_rpc_gps
FROM pg_catalog.pg_roles rol
JOIN (VALUES
  ('public.rutas'),
  ('public.paradas'),
  ('public.estimaciones_eta'),
  ('public.coordenadas_log'),
  ('public.unidades')
) AS tabla(nombre) ON true
WHERE rol.rolname IN ('anon', 'authenticated', 'service_role')
ORDER BY tabla.nombre, rol.rolname;

SELECT
  rol.rolname,
  tabla.nombre AS tabla,
  EXISTS (
    SELECT 1
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = pg_catalog.to_regclass(tabla.nombre)
      AND a.attnum > 0 AND NOT a.attisdropped
      AND (
        has_column_privilege(rol.rolname, tabla.nombre, a.attname, 'INSERT')
        OR has_column_privilege(rol.rolname, tabla.nombre, a.attname, 'UPDATE')
      )
  ) AS tiene_escritura_por_columna
FROM pg_catalog.pg_roles rol
CROSS JOIN (VALUES
  ('public.rutas'),
  ('public.paradas'),
  ('public.estimaciones_eta')
) AS tabla(nombre)
WHERE rol.rolname IN ('anon', 'authenticated', 'service_role')
ORDER BY tabla.nombre, rol.rolname;

SELECT
  pg_catalog.pg_get_serial_sequence('public.estimaciones_eta', 'id_estimacion') AS secuencia_eta,
  has_sequence_privilege('anon', pg_catalog.pg_get_serial_sequence('public.estimaciones_eta', 'id_estimacion'), 'USAGE') AS anon_uso,
  has_sequence_privilege('anon', pg_catalog.pg_get_serial_sequence('public.estimaciones_eta', 'id_estimacion'), 'SELECT') AS anon_lectura,
  has_sequence_privilege('anon', pg_catalog.pg_get_serial_sequence('public.estimaciones_eta', 'id_estimacion'), 'UPDATE') AS anon_actualizacion,
  has_sequence_privilege('authenticated', pg_catalog.pg_get_serial_sequence('public.estimaciones_eta', 'id_estimacion'), 'USAGE') AS authenticated_uso,
  has_sequence_privilege('authenticated', pg_catalog.pg_get_serial_sequence('public.estimaciones_eta', 'id_estimacion'), 'SELECT') AS authenticated_lectura,
  has_sequence_privilege('authenticated', pg_catalog.pg_get_serial_sequence('public.estimaciones_eta', 'id_estimacion'), 'UPDATE') AS authenticated_actualizacion,
  has_sequence_privilege('service_role', pg_catalog.pg_get_serial_sequence('public.estimaciones_eta', 'id_estimacion'), 'USAGE') AS service_role_uso;
