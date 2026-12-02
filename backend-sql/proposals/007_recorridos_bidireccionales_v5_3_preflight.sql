-- PREFLIGHT V5.3. Solo lectura; no modifica Supabase ni la base de datos.
DO $preflight$
DECLARE
  v_col record;
  v_type text;
BEGIN
  IF to_regclass('public.rutas') IS NULL
     OR to_regclass('public.paradas') IS NULL
     OR to_regclass('public.unidades') IS NULL
     OR to_regclass('public.coordenadas_log') IS NULL
     OR to_regclass('public.estimaciones_eta') IS NULL THEN
    RAISE EXCEPTION 'Faltan tablas base; revisar el esquema antes de instalar V5.3.';
  END IF;
  IF to_regclass('public.v_rutas') IS NULL OR to_regclass('public.v_paradas') IS NULL THEN
    RAISE EXCEPTION 'Faltan las vistas existentes v_rutas/v_paradas; no se modificará el modelo anterior.';
  END IF;
  IF to_regprocedure('auth.role()') IS NULL
     OR to_regnamespace('auth') IS NULL
     OR to_regrole('anon') IS NULL
     OR to_regrole('authenticated') IS NULL
     OR to_regrole('service_role') IS NULL THEN
    RAISE EXCEPTION 'No se detectó el entorno esperado de Supabase Auth/roles.';
  END IF;
  IF to_regprocedure('public.fn_registrar_llegada(integer,integer,timestamp with time zone)') IS NULL THEN
    RAISE EXCEPTION 'Falta fn_registrar_llegada; revisar la migración GPS V5.2 antes de continuar.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_extension e
    JOIN pg_catalog.pg_namespace n ON n.oid = e.extnamespace
    WHERE e.extname = 'postgis' AND n.nspname = 'public'
  ) THEN
    RAISE EXCEPTION 'PostGIS debe permanecer instalado en public.';
  END IF;
  IF to_regclass('public.recorridos') IS NOT NULL
     OR to_regclass('public.recorrido_paradas') IS NOT NULL
     OR to_regclass('public.unidad_recorrido_estado') IS NOT NULL
     OR to_regprocedure('public.guardar_estado_recorrido(jsonb)') IS NOT NULL THEN
    RAISE EXCEPTION 'Hay objetos V5.3 preexistentes; inspeccionar si se trata de una instalación parcial.';
  END IF;

  FOR v_col IN
    SELECT * FROM (VALUES
      ('rutas', 'id_ruta', 'integer'),
      ('paradas', 'id_parada', 'integer'),
      ('paradas', 'id_ruta', 'integer'),
      ('paradas', 'ubicacion', 'geometry(Point,4326)'),
      ('unidades', 'id_unidad', 'integer'),
      ('coordenadas_log', 'id_log', 'bigint'),
      ('coordenadas_log', 'id_unidad', 'integer'),
      ('coordenadas_log', 'id_ruta', 'integer'),
      ('coordenadas_log', 'origen_dato', 'character varying'),
      ('estimaciones_eta', 'id_estimacion', 'bigint'),
      ('estimaciones_eta', 'id_unidad', 'integer'),
      ('estimaciones_eta', 'id_parada_objetivo', 'integer')
    ) AS expected(table_name, column_name, expected_type)
  LOOP
    SELECT pg_catalog.format_type(a.atttypid, a.atttypmod)
      INTO v_type
      FROM pg_catalog.pg_attribute a
     WHERE a.attrelid = pg_catalog.to_regclass('public.' || v_col.table_name)
       AND a.attname = v_col.column_name
       AND NOT a.attisdropped;
    IF v_type IS DISTINCT FROM v_col.expected_type THEN
      RAISE EXCEPTION 'Columna/tipo incompatible: public.%.% esperado %, recibido %.',
        v_col.table_name, v_col.column_name, v_col.expected_type, COALESCE(v_type, '<ausente>');
    END IF;
  END LOOP;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_publication WHERE pubname = 'supabase_realtime'
  ) THEN
    RAISE EXCEPTION 'No se encontró la publicación supabase_realtime.';
  END IF;
  IF pg_catalog.current_setting('pgrst.db_schemas', true) IS NOT NULL
     AND pg_catalog.strpos(
       pg_catalog.current_setting('pgrst.db_schemas', true), 'public'
     ) = 0 THEN
    RAISE EXCEPTION 'El esquema public no está expuesto por PostgREST.';
  END IF;
END
$preflight$;

SELECT
  to_regclass('public.recorridos') IS NULL AS recorridos_no_instalado,
  to_regclass('public.recorrido_paradas') IS NULL AS recorrido_paradas_no_instalado,
  to_regclass('public.unidad_recorrido_estado') IS NULL AS estado_no_instalado,
  has_table_privilege('anon', 'public.rutas', 'SELECT') AS lectura_publica_rutas,
  has_table_privilege('authenticated', 'public.paradas', 'SELECT') AS lectura_publica_paradas,
  (SELECT count(*) FROM public.rutas) AS rutas_comerciales_existentes,
  (SELECT count(*) FROM public.paradas) AS paradas_existentes;
