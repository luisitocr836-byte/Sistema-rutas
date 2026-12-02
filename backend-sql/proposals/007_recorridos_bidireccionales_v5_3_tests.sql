-- PRUEBAS V5.3. Solo staging/base desechable. Todo se revierte al terminar.
BEGIN;
DO $guard$
BEGIN
  IF current_setting('moviqro.test_environment', true) IS DISTINCT FROM 'staging' THEN
    RAISE EXCEPTION 'Pruebas canceladas: configurar moviqro.test_environment=staging.';
  END IF;
  IF to_regclass('public.recorridos') IS NULL
     OR to_regclass('public.recorrido_paradas') IS NULL
     OR to_regclass('public.unidad_recorrido_estado') IS NULL
     OR to_regprocedure('public.guardar_estado_recorrido(jsonb)') IS NULL
     OR to_regprocedure('public.fn_registrar_llegada(integer,integer,timestamp with time zone)') IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_trigger
        WHERE tgname = 'trg_validar_contexto_estimacion_recorrido'
          AND tgrelid = 'public.estimaciones_eta'::regclass
          AND NOT tgisinternal
     ) THEN
    RAISE EXCEPTION 'Instalar primero la propuesta V5.3 en staging.';
  END IF;
END
$guard$;

DO $tests$
DECLARE
  v_ruta integer;
  v_parada integer;
  v_unidad integer;
  v_ida uuid := gen_random_uuid();
  v_vuelta uuid := gen_random_uuid();
  v_geom public.geometry;
  v_antes integer;
BEGIN
  SELECT r.id_ruta INTO v_ruta FROM public.rutas r ORDER BY r.id_ruta LIMIT 1;
  SELECT p.id_parada INTO v_parada
    FROM public.paradas p WHERE p.id_ruta = v_ruta ORDER BY p.id_parada LIMIT 1;
  SELECT u.id_unidad INTO v_unidad
    FROM public.unidades u
   WHERE u.id_ruta = v_ruta AND u.estado_operativo IN ('en_ruta', 'desvio')
   ORDER BY u.id_unidad LIMIT 1;
  IF v_ruta IS NULL OR v_parada IS NULL OR v_unidad IS NULL THEN
    RAISE EXCEPTION 'Fixture requiere una ruta, parada y unidad en_ruta/desvio en staging.';
  END IF;
  v_geom := public.ST_SetSRID(public.ST_MakeLine(
    public.ST_MakePoint(-100.0, 20.0),
    public.ST_MakePoint(-99.99, 20.0)
  ), 4326);

  INSERT INTO public.recorridos (
    id_recorrido, id_ruta, sentido,
    nombre_terminal_origen, nombre_terminal_destino,
    terminal_origen, terminal_destino, trazado
  ) VALUES
    (v_ida, v_ruta, 'ida', 'Terminal A', 'Terminal B',
      public.ST_StartPoint(v_geom), public.ST_EndPoint(v_geom), v_geom),
    (v_vuelta, v_ruta, 'vuelta', 'Terminal B', 'Terminal A',
      public.ST_EndPoint(v_geom), public.ST_StartPoint(v_geom),
      public.ST_SetSRID(public.ST_MakeLine(
        public.ST_MakePoint(-99.99, 20.0002),
        public.ST_MakePoint(-100.0, 20.0002)
      ), 4326));

  INSERT INTO public.recorrido_paradas (id_recorrido, id_parada, orden_secuencia)
  VALUES (v_ida, v_parada, 1), (v_vuelta, v_parada, 1);
  IF (SELECT count(*) FROM public.v_recorridos WHERE id_ruta = v_ruta) < 2
     OR (SELECT count(*) FROM public.v_recorrido_paradas
          WHERE id_recorrido IN (v_ida, v_vuelta)) <> 2 THEN
    RAISE EXCEPTION 'FALLO: las secuencias no se consultan de manera independiente por sentido.';
  END IF;

  SELECT count(*) INTO v_antes FROM public.estimaciones_eta;
  IF EXISTS (
    SELECT 1 FROM public.estimaciones_eta e
     WHERE e.id_recorrido IS NOT NULL AND e.id_ciclo_operativo IS NULL
  ) THEN
    RAISE EXCEPTION 'FALLO: hay ETA etiquetado sin ciclo operativo.';
  END IF;
  IF pg_catalog.strpos(
       pg_catalog.pg_get_functiondef(
         'public.fn_registrar_llegada(integer,integer,timestamp with time zone)'::regprocedure
       ),
       'id_ciclo_operativo'
     ) = 0 THEN
    RAISE EXCEPTION 'FALLO: fn_registrar_llegada no está limitada al ciclo operativo.';
  END IF;

  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
  IF NOT public.guardar_estado_recorrido(jsonb_build_object(
    'id_unidad', v_unidad,
    'id_ruta', v_ruta,
    'id_recorrido', v_ida,
    'sentido', 'ida',
    'estado', 'ida',
    'id_ciclo_operativo', gen_random_uuid(),
    'progreso_m', 0,
    'ultima_lectura_id', 0,
    'estado_confirmado', 'ida',
    'lecturas_compatibles', 0,
    'lecturas_terminales', 0,
    'lecturas_salida', 0
  )) THEN
    RAISE EXCEPTION 'FALLO: el RPC no persistió el estado operativo.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.unidad_recorrido_estado s
     WHERE s.id_unidad = v_unidad AND s.id_recorrido = v_ida AND s.sentido = 'ida'
  ) THEN
    RAISE EXCEPTION 'FALLO: el sentido persistido no coincide con la ruta activa.';
  END IF;
  IF has_table_privilege('anon', 'public.recorridos', 'INSERT')
     OR has_table_privilege('authenticated', 'public.recorrido_paradas', 'UPDATE')
     OR has_function_privilege('anon', 'public.guardar_estado_recorrido(jsonb)', 'EXECUTE') THEN
    RAISE EXCEPTION 'FALLO: permisos cliente de escritura/ejecución inesperados.';
  END IF;
  IF (SELECT count(*) FROM public.estimaciones_eta) <> v_antes THEN
    RAISE EXCEPTION 'FALLO: las pruebas no deben alterar el histórico ETA.';
  END IF;
  RAISE NOTICE 'OK: recorridos explícitos por sentido, paradas compartidas, estado persistido, permisos y ETA histórico.';
END
$tests$;

ROLLBACK;
