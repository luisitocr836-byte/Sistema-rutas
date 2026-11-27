-- Pruebas exclusivamente para staging o una base desechable.
-- Preparar antes una sesión anónima ya existente y una unidad de staging
-- con GPS principal REAL vigente y en movimiento. No ejecutar en producción.
-- El bloque exige SET LOCAL moviqro.test_environment = 'staging'.
-- Todo cambio en tablas y límites se revierte al final de la transacción.
BEGIN;
DO $guard$
BEGIN
  IF pg_catalog.current_setting('moviqro.test_environment', true) IS DISTINCT FROM 'staging' THEN
    RAISE EXCEPTION 'Pruebas canceladas: usar únicamente staging/desechable y marcar moviqro.test_environment=staging.';
  END IF;
  IF pg_catalog.to_regclass('moviqro_privado.gps_observaciones_secundarias') IS NULL THEN
    RAISE EXCEPTION 'La propuesta V5.2 no está instalada en esta base de pruebas.';
  END IF;
END
$guard$;

DO $acl_tests$
DECLARE
  v_proc regprocedure;
  v_tabla text;
  v_secuencia text := pg_catalog.pg_get_serial_sequence('public.estimaciones_eta', 'id_estimacion');
BEGIN
  FOREACH v_tabla IN ARRAY ARRAY[
    'moviqro_privado.gps_colaboracion_consentimientos',
    'moviqro_privado.gps_colaborativo_configuracion',
    'moviqro_privado.gps_observaciones_secundarias',
    'moviqro_privado.gps_posiciones_consolidadas_evaluacion',
    'moviqro_privado.gps_eta_colaborativo_evaluacion'
  ] LOOP
    IF NOT (SELECT c.relrowsecurity FROM pg_catalog.pg_class c
            WHERE c.oid = pg_catalog.to_regclass(v_tabla)) THEN
      RAISE EXCEPTION 'RLS no está habilitado en %', v_tabla;
    END IF;
  END LOOP;
  FOREACH v_tabla IN ARRAY ARRAY[
    'public.rutas',
    'public.paradas',
    'public.estimaciones_eta'
  ] LOOP
    IF NOT has_table_privilege('anon', v_tabla, 'SELECT')
       OR NOT has_table_privilege('authenticated', v_tabla, 'SELECT') THEN
      RAISE EXCEPTION 'Se perdió lectura pública requerida en %.', v_tabla;
    END IF;
    IF has_table_privilege('anon', v_tabla, 'INSERT')
       OR has_table_privilege('anon', v_tabla, 'UPDATE')
       OR has_table_privilege('anon', v_tabla, 'DELETE')
       OR has_table_privilege('anon', v_tabla, 'TRUNCATE')
       OR has_table_privilege('authenticated', v_tabla, 'INSERT')
       OR has_table_privilege('authenticated', v_tabla, 'UPDATE')
       OR has_table_privilege('authenticated', v_tabla, 'DELETE')
       OR has_table_privilege('authenticated', v_tabla, 'TRUNCATE')
       OR EXISTS (
         SELECT 1 FROM pg_catalog.pg_attribute a
         WHERE a.attrelid = pg_catalog.to_regclass(v_tabla)
           AND a.attnum > 0 AND NOT a.attisdropped
           AND (
             has_column_privilege('anon', v_tabla, a.attname, 'INSERT')
             OR has_column_privilege('anon', v_tabla, a.attname, 'UPDATE')
             OR has_column_privilege('authenticated', v_tabla, a.attname, 'INSERT')
             OR has_column_privilege('authenticated', v_tabla, a.attname, 'UPDATE')
           )
       ) THEN
      RAISE EXCEPTION 'Un cliente conserva escritura efectiva sobre %.', v_tabla;
    END IF;
  END LOOP;
  IF NOT has_table_privilege('service_role', 'public.estimaciones_eta', 'INSERT') THEN
    RAISE EXCEPTION 'Se perdió el permiso backend para guardar ETA público.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_trigger t
    WHERE t.tgrelid = 'public.coordenadas_log'::regclass
      AND t.tgname = 'trg_sincronizar_posicion_unidad'
      AND t.tgfoid = 'public.fn_actualizar_ultima_posicion_unidad()'::regprocedure
      AND t.tgenabled IN ('O', 'A')
      AND NOT t.tgisinternal
      AND (t.tgtype & 1) = 1 AND (t.tgtype & 2) = 0 AND (t.tgtype & 4) = 4
  ) THEN
    RAISE EXCEPTION 'No está disponible el trigger real del GPS principal.';
  END IF;
  IF has_table_privilege('anon', 'moviqro_privado.gps_observaciones_secundarias', 'SELECT')
     OR has_table_privilege('authenticated', 'moviqro_privado.gps_observaciones_secundarias', 'SELECT')
     OR has_table_privilege('service_role', 'moviqro_privado.gps_observaciones_secundarias', 'SELECT') THEN
    RAISE EXCEPTION 'Un rol cliente/backend conserva acceso directo a la tabla privada.';
  END IF;
  IF has_function_privilege('anon', 'public.gps_recibir_colaboracion(jsonb)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.gps_colaboracion_consentimiento(boolean)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.gps_recibir_colaboracion(jsonb)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.gps_colaboracion_consentimiento(boolean)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Permisos efectivos de las RPC cliente incorrectos.';
  END IF;
  IF has_function_privilege('authenticated', 'public.gps_colaboracion_worker_lote(integer)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.gps_colaboracion_worker_lote(integer)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.gps_colaboracion_guardar_evaluacion(jsonb)', 'EXECUTE') THEN
    RAISE EXCEPTION 'RPC de worker expuesta a cliente o no disponible a service_role.';
  END IF;
  IF v_secuencia IS NOT NULL AND (
       has_sequence_privilege('anon', v_secuencia, 'USAGE')
       OR has_sequence_privilege('anon', v_secuencia, 'SELECT')
       OR has_sequence_privilege('anon', v_secuencia, 'UPDATE')
       OR has_sequence_privilege('authenticated', v_secuencia, 'USAGE')
       OR has_sequence_privilege('authenticated', v_secuencia, 'SELECT')
       OR has_sequence_privilege('authenticated', v_secuencia, 'UPDATE')
     ) THEN
    RAISE EXCEPTION 'anon/authenticated conservan privilegios sobre la secuencia de estimaciones.';
  END IF;
     IF v_secuencia IS NOT NULL AND NOT has_sequence_privilege('service_role', v_secuencia, 'USAGE') THEN
       RAISE EXCEPTION 'Se perdió el permiso backend sobre la secuencia ETA.';
     END IF;
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid IN (
      'public.gps_recibir_colaboracion(jsonb)'::regprocedure,
      'public.gps_colaboracion_consentimiento(boolean)'::regprocedure
    ) AND (p.prosecdef OR NOT EXISTS (
      SELECT 1 FROM pg_catalog.unnest(p.proconfig) cfg
      WHERE cfg LIKE 'search_path=pg_catalog%'
    ))
  ) THEN RAISE EXCEPTION 'Los wrappers públicos deben ser SECURITY INVOKER con search_path seguro.'; END IF;
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid IN (
      'moviqro_privado._gps_recibir_colaboracion_impl(jsonb)'::regprocedure,
      'moviqro_privado._gps_colaboracion_consentimiento_impl(boolean)'::regprocedure,
      'moviqro_privado._gps_worker_lote_impl(integer)'::regprocedure
    ) AND (NOT p.prosecdef OR NOT EXISTS (
      SELECT 1 FROM pg_catalog.unnest(p.proconfig) cfg
      WHERE cfg LIKE 'search_path=pg_catalog%'
    ))
  ) THEN RAISE EXCEPTION 'Funciones privadas deben ser SECURITY DEFINER con search_path seguro.'; END IF;

  FOREACH v_proc IN ARRAY ARRAY[
    'public.gps_colaboracion_worker_lote(integer)'::regprocedure,
    'public.gps_colaboracion_guardar_evaluacion(jsonb)'::regprocedure,
    'public.gps_colaboracion_guardar_eta_evaluacion(jsonb)'::regprocedure,
    'public.gps_colaboracion_purgar()'::regprocedure
  ] LOOP
    IF has_function_privilege('anon', v_proc, 'EXECUTE')
       OR has_function_privilege('authenticated', v_proc, 'EXECUTE') THEN
      RAISE EXCEPTION 'RPC privada accesible desde cliente: %', v_proc;
    END IF;
  END LOOP;
END
$acl_tests$;

-- INSERT real intentado bajo ambos roles: se espera insufficient_privilege.
SET LOCAL ROLE anon;
DO $anon_eta_insert$
BEGIN
  BEGIN
    INSERT INTO public.estimaciones_eta DEFAULT VALUES;
    RAISE EXCEPTION 'FALLO: anon insertó una estimación ETA falsa.';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END
$anon_eta_insert$;
RESET ROLE;

SET LOCAL ROLE authenticated;
DO $authenticated_eta_insert$
BEGIN
  BEGIN
    INSERT INTO public.estimaciones_eta DEFAULT VALUES;
    RAISE EXCEPTION 'FALLO: authenticated insertó una estimación ETA falsa.';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END
$authenticated_eta_insert$;
RESET ROLE;

-- Rechazo de RPC anónima por rol anon (no solo por falta de consentimiento).
SET LOCAL ROLE anon;
DO $anon_rpc$
BEGIN
  BEGIN
    PERFORM public.gps_recibir_colaboracion('{}'::jsonb);
    RAISE EXCEPTION 'FALLO: anon invocó la RPC colaborativa.';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END
$anon_rpc$;
RESET ROLE;

-- Pruebas de comportamiento usando un pasajero anónimo y una unidad de staging.
-- Definir en la sesión, antes de incluir este archivo:
--   SET LOCAL moviqro.test_user_id = '<uuid_anónimo_existente>';
--   SET LOCAL moviqro.test_unit_id = '<unidad_con_principal_real_vigente>';
DO $behavior$
DECLARE
  v_usuario uuid := NULLIF(pg_catalog.current_setting('moviqro.test_user_id', true), '')::uuid;
  v_unidad integer := NULLIF(pg_catalog.current_setting('moviqro.test_unit_id', true), '')::integer;
  v_ruta integer;
  v_log public.coordenadas_log%ROWTYPE;
  v_prev public.coordenadas_log%ROWTYPE;
  v_conductor_usuario uuid;
  v_momento timestamptz;
  v_heading double precision;
  v_payload jsonb;
  v_result jsonb;
  v_count_before bigint;
  v_count_after bigint;
  v_posicion bigint;
  v_parada integer;
  v_sample uuid := 'b3e39cc0-d58b-4ceb-a398-8b34f06189a5';
BEGIN
  IF v_usuario IS NULL OR v_unidad IS NULL THEN
    RAISE NOTICE 'Se omitieron pruebas funcionales: faltan los dos fixtures de staging.';
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id = v_usuario) THEN
    RAISE EXCEPTION 'El fixture test_user_id debe ser un usuario anónimo existente.';
  END IF;
  SELECT u.id_ruta INTO v_ruta
  FROM public.unidades u
  WHERE u.id_unidad = v_unidad AND u.estado_operativo IN ('en_ruta', 'desvio');
  SELECT l.* INTO v_log
  FROM public.coordenadas_log l
  JOIN public.conductores d ON d.id_conductor = l.id_conductor
  WHERE l.id_unidad = v_unidad AND l.id_ruta = v_ruta
    AND l.origen_dato = 'real'
    AND d.id_unidad = v_unidad AND d.activo AND d.rol_gps = 'principal'
    AND l.fecha_hora BETWEEN pg_catalog.now() - interval '15 seconds'
                         AND pg_catalog.now()
    AND l.velocidad_kmh >= 5
  ORDER BY l.fecha_hora DESC LIMIT 1;
  IF v_log.id_log IS NULL OR v_ruta IS NULL THEN
    RAISE EXCEPTION 'Fixture requiere GPS principal real, reciente y en movimiento.';
  END IF;
  SELECT d.auth_user_id INTO v_conductor_usuario
  FROM public.conductores d WHERE d.id_conductor = v_log.id_conductor;
  v_momento := pg_catalog.now() + interval '1 second';
  PERFORM pg_catalog.set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object(
      'sub', v_conductor_usuario, 'role', 'authenticated', 'is_anonymous', false
    )::text,
    true
  );
  v_result := public.gps_recibir(pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
    'id_unidad', v_unidad,
    'latitud', v_log.latitud + 0.0001,
    'longitud', v_log.longitud,
    'velocidad_kmh', v_log.velocidad_kmh,
    'precision_gps_m', 5,
    'fecha_hora', v_momento,
    'origen_dato', 'real'
  )));
  IF COALESCE((v_result ->> 'aceptadas')::integer, 0) <> 1 THEN
    RAISE EXCEPTION 'La RPC principal no aceptó la lectura de staging: %', v_result;
  END IF;
  SELECT l.* INTO v_log
  FROM public.coordenadas_log l
  WHERE l.id_unidad = v_unidad AND l.id_conductor = (
      SELECT d.id_conductor FROM public.conductores d
      WHERE d.auth_user_id = v_conductor_usuario
    )
    AND l.fecha_hora = v_momento AND l.origen_dato = 'real'
  ORDER BY l.id_log DESC LIMIT 1;
  SELECT p.* INTO v_prev
  FROM public.coordenadas_log p
  WHERE p.id_unidad = v_unidad AND p.id_ruta = v_ruta
    AND p.id_conductor = v_log.id_conductor
    AND p.origen_dato = 'real'
    AND p.fecha_hora < v_log.fecha_hora
  ORDER BY p.fecha_hora DESC LIMIT 1;
  IF v_log.id_log IS NULL OR v_prev.id_log IS NULL THEN
    RAISE EXCEPTION 'Fixture requiere dos lecturas principales reales, vigentes y en movimiento.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.unidades u
    WHERE u.id_unidad = v_unidad
      AND u.ultima_latitud = v_log.latitud
      AND u.ultima_longitud = v_log.longitud
      AND u.ultimo_origen_dato = 'real'
      AND u.ultima_actualizacion >= v_log.fecha_hora
  ) THEN
    RAISE EXCEPTION 'La recepción GPS principal no conservó la sincronización de posición.';
  END IF;
  v_heading := pg_catalog.mod(
    pg_catalog.degrees(public.ST_Azimuth(
      public.ST_SetSRID(public.ST_MakePoint(v_prev.longitud, v_prev.latitud), 4326)::public.geography,
      public.ST_SetSRID(public.ST_MakePoint(v_log.longitud, v_log.latitud), 4326)::public.geography
    ))::numeric + 360, 360
  )::double precision;
  IF v_heading IS NULL THEN RAISE EXCEPTION 'Fixture sin rumbo principal calculable.'; END IF;

  UPDATE moviqro_privado.gps_colaborativo_configuracion
     SET habilitada = true, max_observaciones_sesion_minuto = 1,
         max_observaciones_unidad_minuto = 600, retencion_horas = 1
   WHERE unica;
  DELETE FROM moviqro_privado.gps_observaciones_secundarias WHERE usuario_id = v_usuario;
  INSERT INTO moviqro_privado.gps_colaboracion_consentimientos
    (usuario_id, activo, actualizado_en, expira_en)
  VALUES (v_usuario, true, pg_catalog.now(), pg_catalog.now() + interval '1 hour')
  ON CONFLICT (usuario_id) DO UPDATE SET
    activo = true, actualizado_en = pg_catalog.now(),
    expira_en = pg_catalog.now() + interval '1 hour';
  PERFORM pg_catalog.set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object(
      'sub', v_usuario, 'role', 'authenticated', 'is_anonymous', true
    )::text,
    true
  );
  v_payload := pg_catalog.jsonb_build_object(
    'sample_id', v_sample, 'id_unidad', v_unidad, 'id_ruta', v_ruta,
    'latitud', v_log.latitud, 'longitud', v_log.longitud,
    'precision_m', 5, 'velocidad_kmh', v_log.velocidad_kmh,
    'rumbo_grados', v_heading, 'precision_rumbo_grados', 10,
    'timestamp', v_log.fecha_hora
  );
  v_result := public.gps_recibir_colaboracion(v_payload);
  IF v_result ->> 'aceptada' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Muestra de staging válida no fue aceptada: %', v_result;
  END IF;
  v_result := public.gps_recibir_colaboracion(v_payload);
  IF v_result ->> 'duplicada' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Reintento del mismo sample_id no fue idempotente.';
  END IF;

  BEGIN
    PERFORM public.gps_recibir_colaboracion(
      v_payload || pg_catalog.jsonb_build_object(
        'sample_id', 'b3e39cc0-d58b-4ceb-a398-8b34f06189a6',
        'precision_m', 21
      )
    );
    RAISE EXCEPTION 'FALLO: se aceptó una precisión fuera de rango.';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;
  BEGIN
    PERFORM public.gps_recibir_colaboracion(
      v_payload || pg_catalog.jsonb_build_object(
        'sample_id', 'b3e39cc0-d58b-4ceb-a398-8b34f06189a7',
        'latitud', v_log.latitud + 0.01
      )
    );
    RAISE EXCEPTION 'FALLO: se aceptó una observación fuera de proximidad.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE NOT IN ('P0001', '22023') THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.gps_recibir_colaboracion(
      v_payload || pg_catalog.jsonb_build_object(
        'sample_id', 'b3e39cc0-d58b-4ceb-a398-8b34f06189aa'
      )
    );
    RAISE EXCEPTION 'FALLO: sample_id distinto reutilizó la misma captura.';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;
  BEGIN
    PERFORM public.gps_recibir_colaboracion(
      v_payload || pg_catalog.jsonb_build_object(
        'sample_id', 'b3e39cc0-d58b-4ceb-a398-8b34f06189a8',
        'timestamp', v_log.fecha_hora + interval '1 millisecond'
      )
    );
    RAISE EXCEPTION 'FALLO: se eludió la cuota global por sesión.';
  EXCEPTION WHEN SQLSTATE '54000' THEN NULL;
  END;
  UPDATE moviqro_privado.gps_colaborativo_configuracion
     SET max_observaciones_sesion_minuto = 600,
         max_observaciones_unidad_minuto = 1
   WHERE unica;
  BEGIN
    PERFORM public.gps_recibir_colaboracion(
      v_payload || pg_catalog.jsonb_build_object(
        'sample_id', 'b3e39cc0-d58b-4ceb-a398-8b34f06189ab',
        'timestamp', v_log.fecha_hora + interval '2 milliseconds'
      )
    );
    RAISE EXCEPTION 'FALLO: se eludió la cuota por unidad.';
  EXCEPTION WHEN SQLSTATE '54000' THEN NULL;
  END;

  UPDATE moviqro_privado.gps_colaboracion_consentimientos
     SET expira_en = pg_catalog.now() - interval '1 second'
   WHERE usuario_id = v_usuario;
  BEGIN
    PERFORM public.gps_recibir_colaboracion(
      v_payload || pg_catalog.jsonb_build_object(
        'sample_id', 'b3e39cc0-d58b-4ceb-a398-8b34f06189a9'
      )
    );
    RAISE EXCEPTION 'FALLO: se aceptó consentimiento caducado.';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  -- Un conductor no puede activar consentimiento ni enviar como colaborador.
  PERFORM pg_catalog.set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object(
      'sub', v_conductor_usuario, 'role', 'authenticated', 'is_anonymous', false
    )::text,
    true
  );
  BEGIN
    PERFORM public.gps_colaboracion_consentimiento(true);
    RAISE EXCEPTION 'FALLO: un usuario conductor activó consentimiento colaborativo.';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
  BEGIN
    PERFORM public.gps_recibir_colaboracion(v_payload);
    RAISE EXCEPTION 'FALLO: un conductor usó la RPC colaborativa de recepción.';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  SELECT pg_catalog.count(*) INTO v_count_before
  FROM public.coordenadas_log WHERE id_unidad = v_unidad;
  PERFORM pg_catalog.set_config(
    'request.jwt.claims',
    '{"role":"service_role","is_anonymous":false}',
    true
  );
  PERFORM public.gps_colaboracion_desactivar_emergencia();
  SELECT pg_catalog.count(*) INTO v_count_after
  FROM public.coordenadas_log WHERE id_unidad = v_unidad;
  IF v_count_after <> v_count_before THEN
    RAISE EXCEPTION 'La desactivación de emergencia afectó el GPS principal.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM moviqro_privado.gps_observaciones_secundarias
    WHERE usuario_id = v_usuario AND sample_id = v_sample
  ) THEN
    RAISE EXCEPTION 'La desactivación de emergencia eliminó información.';
  END IF;

  UPDATE moviqro_privado.gps_colaborativo_configuracion SET habilitada = true WHERE unica;
  UPDATE moviqro_privado.gps_colaboracion_consentimientos
     SET activo = true, expira_en = pg_catalog.now() + interval '1 hour'
   WHERE usuario_id = v_usuario;
  UPDATE moviqro_privado.gps_observaciones_secundarias
     SET recibida_en = pg_catalog.now() - interval '2 hours'
   WHERE usuario_id = v_usuario AND sample_id = v_sample;
  SELECT p.id_parada INTO v_parada
  FROM public.paradas p WHERE p.id_ruta = v_ruta
  ORDER BY p.orden_secuencia LIMIT 1;
  IF v_parada IS NULL THEN RAISE EXCEPTION 'Fixture requiere al menos una parada de staging.'; END IF;
  PERFORM pg_catalog.set_config(
    'request.jwt.claims',
    '{"role":"service_role","is_anonymous":false}',
    true
  );
  v_result := public.gps_colaboracion_guardar_evaluacion(
    pg_catalog.jsonb_build_object(
      'id_unidad', v_unidad,
      'id_ruta', v_ruta,
      'id_log_principal', v_log.id_log,
      'latitud', v_log.latitud,
      'longitud', v_log.longitud,
      'peso_principal', 1,
      'peso_colaborativo', 0,
      'observaciones_compatibles', 0,
      'estado', 'principal_solo',
      'motivo', 'Prueba staging de retención.',
      'ids_observaciones', '[]'::jsonb,
      'ids_lecturas_principales', pg_catalog.jsonb_build_array(v_log.id_log),
      'conjunto_firma', pg_catalog.repeat('b', 64)
    )
  );
  v_posicion := (v_result ->> 'id_posicion')::bigint;
  IF v_posicion IS NULL THEN RAISE EXCEPTION 'No se creó la fila experimental de staging.'; END IF;
  PERFORM public.gps_colaboracion_guardar_eta_evaluacion(
    pg_catalog.jsonb_build_object(
      'id_posicion', v_posicion,
      'id_unidad', v_unidad,
      'id_ruta', v_ruta,
      'id_parada', v_parada,
      'referencia_en', v_log.fecha_hora,
      'eta_principal_min', 2,
      'eta_consolidada_min', 3
    )
  );
  IF EXISTS (
    SELECT 1 FROM moviqro_privado.gps_eta_colaborativo_evaluacion
    WHERE id_posicion = v_posicion
      AND (tiempo_real_llegada_min IS NOT NULL OR llegada_observada_en IS NOT NULL)
  ) THEN
    RAISE EXCEPTION 'Una posición cercana no debe inventar una llegada observada.';
  END IF;
  UPDATE moviqro_privado.gps_eta_colaborativo_evaluacion
     SET creada_en = pg_catalog.now() - interval '2 hours'
   WHERE id_posicion = v_posicion;
  UPDATE moviqro_privado.gps_posiciones_consolidadas_evaluacion
     SET calculada_en = pg_catalog.now() - interval '2 hours'
   WHERE id_posicion = v_posicion;
  PERFORM public.gps_colaboracion_purgar();
  IF EXISTS (
    SELECT 1 FROM moviqro_privado.gps_observaciones_secundarias
    WHERE usuario_id = v_usuario AND sample_id = v_sample
  ) THEN
    RAISE EXCEPTION 'La retención no purgó una observación vencida.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM moviqro_privado.gps_eta_colaborativo_evaluacion WHERE id_posicion = v_posicion
  ) OR EXISTS (
    SELECT 1 FROM moviqro_privado.gps_posiciones_consolidadas_evaluacion WHERE id_posicion = v_posicion
  ) THEN
    RAISE EXCEPTION 'La retención no purgó las posiciones/ETA experimentales vencidas.';
  END IF;
  RAISE NOTICE 'Pruebas de GPS principal, consentimiento, expiración, proximidad, precisión, duplicados, cuota, emergencia y retención correctas.';
END
$behavior$;

-- Prueba concurrente (requiere dos sesiones separadas; no instala extensiones):
-- 1) staging con max_observaciones_sesion_minuto=1 y consentimiento válido.
-- 2) enviar a la vez dos sample_id diferentes de la MISMA sesión desde dos conexiones.
-- 3) exactamente una debe ser aceptada; la otra debe fallar con SQLSTATE 54000.
-- 4) repetir con dos sesiones distintas y la misma unidad: el límite de unidad
--    debe permitir como máximo la cuota configurada, no bloquear filas de unidades.
-- El lock de sesión y el lock de unidad son advisory locks transaccionales.

ROLLBACK;
