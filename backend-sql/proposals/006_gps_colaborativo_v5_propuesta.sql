-- PROPUESTA INCREMENTAL V5.2. NO EJECUTADA.
-- Ejecutar solo tras preflight y pruebas en una base staging/desechable.
-- No modifica coordenadas_log, unidades, sus estados ni sus triggers.
-- PostGIS debe estar ya instalado en public; no se instala ni mueve aquÃ­.
-- La revocaciÃ³n de escritura cliente en rutas/paradas/estimaciones_eta es un SQL independiente.
BEGIN;

DO $preflight$
DECLARE
  v_col record;
  v_type text;
BEGIN
  IF to_regclass('public.coordenadas_log') IS NULL
     OR to_regclass('public.conductores') IS NULL
     OR to_regclass('public.unidades') IS NULL
     OR to_regclass('public.rutas') IS NULL
     OR to_regclass('public.estimaciones_eta') IS NULL THEN
    RAISE EXCEPTION 'Faltan tablas base; ejecutar preflight y adaptar la propuesta.';
  END IF;
  IF to_regnamespace('auth') IS NULL
     OR to_regprocedure('auth.uid()') IS NULL
     OR to_regprocedure('auth.jwt()') IS NULL
     OR to_regprocedure('auth.role()') IS NULL THEN
    RAISE EXCEPTION 'No estÃ¡n disponibles las funciones/esquema de Supabase Auth.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_extension e
    JOIN pg_catalog.pg_namespace n ON n.oid = e.extnamespace
    WHERE e.extname = 'postgis' AND n.nspname = 'public'
  ) THEN
    RAISE EXCEPTION 'PostGIS debe estar instalado en public. No se moverÃ¡ ni instalarÃ¡ automÃ¡ticamente.';
  END IF;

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
    SELECT pg_catalog.format_type(a.atttypid, a.atttypmod)
      INTO v_type
      FROM pg_catalog.pg_attribute a
     WHERE a.attrelid = pg_catalog.to_regclass('public.' || v_col.table_name)
       AND a.attname = v_col.column_name
       AND NOT a.attisdropped;
    IF v_type IS DISTINCT FROM v_col.expected_type THEN
      RAISE EXCEPTION 'Tipo/columna incompatible: public.%.% esperado %, recibido %.',
        v_col.table_name, v_col.column_name, v_col.expected_type, COALESCE(v_type, '<ausente>');
    END IF;
  END LOOP;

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
  IF (
    SELECT pg_catalog.count(*)
    FROM pg_catalog.pg_trigger t
    WHERE t.tgrelid = 'public.coordenadas_log'::regclass
      AND t.tgname = 'trg_sincronizar_posicion_unidad'
      AND t.tgfoid = 'public.fn_actualizar_ultima_posicion_unidad()'::regprocedure
      AND t.tgenabled IN ('O', 'A')
      AND NOT t.tgisinternal
      AND (t.tgtype & 1) = 1
      AND (t.tgtype & 2) = 0
      AND (t.tgtype & 4) = 4
  ) <> 1 THEN
    RAISE EXCEPTION 'El trigger real de sincronizaciÃ³n estÃ¡ ausente, duplicado o deshabilitado.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = 'moviqro_privado.recibir_gps(jsonb)'::regprocedure
      AND p.prosecdef
  ) THEN
    RAISE EXCEPTION 'La recepciÃ³n GPS privada debe conservar SECURITY DEFINER.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint c
    WHERE c.conrelid = 'public.coordenadas_log'::regclass
      AND c.contype = 'f'
      AND c.confrelid = 'public.conductores'::regclass
      AND c.conkey @> ARRAY[
        (SELECT a.attnum FROM pg_catalog.pg_attribute a
         WHERE a.attrelid = c.conrelid AND a.attname = 'id_conductor')
      ]::smallint[]
  ) THEN
    RAISE EXCEPTION 'Falta la dependencia FK confirmada de coordenadas_log hacia conductores.';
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
  IF NOT has_function_privilege('authenticated', 'public.gps_recibir(jsonb)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.gps_recibir(jsonb)', 'EXECUTE')
     OR has_table_privilege('anon', 'public.coordenadas_log', 'INSERT')
     OR has_table_privilege('authenticated', 'public.coordenadas_log', 'INSERT') THEN
    RAISE EXCEPTION 'Firma/permisos efectivos de la recepciÃ³n GPS incompatibles.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM (VALUES
      ('anon'), ('authenticated')
    ) AS cliente(rol)
    CROSS JOIN (VALUES
      ('public.rutas'), ('public.paradas'), ('public.estimaciones_eta')
    ) AS objetivo(tabla)
    WHERE has_table_privilege(cliente.rol, objetivo.tabla, 'INSERT')
       OR has_table_privilege(cliente.rol, objetivo.tabla, 'UPDATE')
       OR has_table_privilege(cliente.rol, objetivo.tabla, 'DELETE')
       OR has_table_privilege(cliente.rol, objetivo.tabla, 'TRUNCATE')
       OR EXISTS (
         SELECT 1 FROM pg_catalog.pg_attribute a
         WHERE a.attrelid = objetivo.tabla::regclass
           AND a.attnum > 0 AND NOT a.attisdropped
           AND (
             has_column_privilege(cliente.rol, objetivo.tabla, a.attname, 'INSERT')
             OR has_column_privilege(cliente.rol, objetivo.tabla, a.attname, 'UPDATE')
           )
       )
  ) THEN
    RAISE EXCEPTION 'Ejecutar primero la correcciÃ³n independiente de permisos de escritura cliente.';
  END IF;
  IF NOT has_table_privilege('anon', 'public.rutas', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.paradas', 'SELECT')
     OR NOT has_table_privilege('service_role', 'public.estimaciones_eta', 'INSERT')
     OR (
       pg_catalog.pg_get_serial_sequence('public.estimaciones_eta', 'id_estimacion') IS NOT NULL
       AND NOT has_sequence_privilege(
         'service_role',
         pg_catalog.pg_get_serial_sequence('public.estimaciones_eta', 'id_estimacion'),
         'USAGE'
       )
     ) THEN
    RAISE EXCEPTION 'Faltan permisos de lectura pÃºblica o escritura backend requeridos.';
  END IF;

  IF pg_catalog.current_setting('pgrst.db_schemas', true) IS NOT NULL
     AND pg_catalog.strpos(
       pg_catalog.current_setting('pgrst.db_schemas', true), 'moviqro_privado'
     ) > 0 THEN
    RAISE EXCEPTION 'moviqro_privado estÃ¡ expuesto por PostgREST; retirarlo de db-schemas antes de continuar.';
  END IF;
  IF pg_catalog.to_regrole('anon') IS NULL
     OR pg_catalog.to_regrole('authenticated') IS NULL
     OR pg_catalog.to_regrole('service_role') IS NULL THEN
    RAISE EXCEPTION 'Faltan roles Supabase anon/authenticated/service_role.';
  END IF;
END
$preflight$;

CREATE SCHEMA IF NOT EXISTS moviqro_privado;
REVOKE ALL ON SCHEMA moviqro_privado FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE ON SCHEMA moviqro_privado TO authenticated, service_role;

CREATE TABLE moviqro_privado.gps_colaboracion_consentimientos (
  usuario_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  activo boolean NOT NULL DEFAULT false,
  actualizado_en timestamptz NOT NULL DEFAULT pg_catalog.now(),
  expira_en timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE TABLE moviqro_privado.gps_colaborativo_configuracion (
  unica boolean PRIMARY KEY DEFAULT true CHECK (unica),
  habilitada boolean NOT NULL DEFAULT false,
  retencion_horas integer NOT NULL DEFAULT 24 CHECK (retencion_horas BETWEEN 1 AND 168),
  consentimiento_horas integer NOT NULL DEFAULT 8 CHECK (consentimiento_horas BETWEEN 1 AND 24),
  max_observaciones_sesion_minuto integer NOT NULL DEFAULT 15
    CHECK (max_observaciones_sesion_minuto BETWEEN 1 AND 60),
  max_observaciones_unidad_minuto integer NOT NULL DEFAULT 60
    CHECK (max_observaciones_unidad_minuto BETWEEN 1 AND 600)
);
INSERT INTO moviqro_privado.gps_colaborativo_configuracion (unica, habilitada)
VALUES (true, false);

CREATE TABLE moviqro_privado.gps_observaciones_secundarias (
  id_observacion bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  usuario_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  sample_id uuid NOT NULL,
  id_unidad integer NOT NULL REFERENCES public.unidades(id_unidad) ON DELETE CASCADE,
  id_ruta integer NOT NULL REFERENCES public.rutas(id_ruta) ON DELETE CASCADE,
  id_log_principal bigint NOT NULL REFERENCES public.coordenadas_log(id_log) ON DELETE CASCADE,
  posicion public.geography(Point, 4326) NOT NULL,
  precision_m real NOT NULL CHECK (precision_m > 0 AND precision_m <= 20),
  velocidad_kmh real CHECK (velocidad_kmh IS NULL OR velocidad_kmh BETWEEN 0 AND 110),
  rumbo_grados real CHECK (rumbo_grados IS NULL OR rumbo_grados BETWEEN 0 AND 360),
  precision_rumbo_grados real CHECK (
    precision_rumbo_grados IS NULL OR precision_rumbo_grados BETWEEN 0.1 AND 180
  ),
  observada_en timestamptz NOT NULL,
  recibida_en timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT gps_observacion_sample_unico UNIQUE (usuario_id, sample_id),
  CONSTRAINT gps_observacion_captura_unica UNIQUE (usuario_id, id_unidad, observada_en)
);
CREATE INDEX gps_observaciones_unidad_recibida_idx
  ON moviqro_privado.gps_observaciones_secundarias (id_unidad, recibida_en DESC);
CREATE INDEX gps_observaciones_sesion_recibida_idx
  ON moviqro_privado.gps_observaciones_secundarias (usuario_id, recibida_en DESC);
CREATE INDEX gps_observaciones_posicion_gix
  ON moviqro_privado.gps_observaciones_secundarias USING gist (posicion);

CREATE TABLE moviqro_privado.gps_posiciones_consolidadas_evaluacion (
  id_posicion bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  id_unidad integer NOT NULL REFERENCES public.unidades(id_unidad) ON DELETE CASCADE,
  id_ruta integer NOT NULL REFERENCES public.rutas(id_ruta) ON DELETE CASCADE,
  id_log_principal bigint NOT NULL REFERENCES public.coordenadas_log(id_log) ON DELETE CASCADE,
  posicion public.geography(Point, 4326) NOT NULL,
  peso_principal real NOT NULL CHECK (peso_principal >= 0.75 AND peso_principal <= 1),
  peso_colaborativo real NOT NULL CHECK (peso_colaborativo BETWEEN 0 AND 0.25),
  observaciones_compatibles integer NOT NULL CHECK (observaciones_compatibles >= 0),
  estado text NOT NULL CHECK (estado IN ('principal_solo', 'fusion_evaluacion')),
  motivo text,
  ids_observaciones bigint[] NOT NULL DEFAULT '{}',
  ids_lecturas_principales bigint[] NOT NULL DEFAULT '{}',
  conjunto_firma text NOT NULL UNIQUE,
  calculada_en timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CHECK (pg_catalog.abs((peso_principal + peso_colaborativo) - 1) < 0.0001)
);
CREATE INDEX gps_posiciones_eval_unidad_fecha_idx
  ON moviqro_privado.gps_posiciones_consolidadas_evaluacion (id_unidad, id_ruta, calculada_en DESC);

CREATE TABLE moviqro_privado.gps_eta_colaborativo_evaluacion (
  id_evaluacion bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  id_posicion bigint NOT NULL
    REFERENCES moviqro_privado.gps_posiciones_consolidadas_evaluacion(id_posicion) ON DELETE CASCADE,
  id_unidad integer NOT NULL REFERENCES public.unidades(id_unidad) ON DELETE CASCADE,
  id_ruta integer NOT NULL REFERENCES public.rutas(id_ruta) ON DELETE CASCADE,
  id_parada integer NOT NULL REFERENCES public.paradas(id_parada) ON DELETE CASCADE,
  referencia_en timestamptz NOT NULL,
  eta_principal_min numeric(8,2) CHECK (eta_principal_min IS NULL OR eta_principal_min >= 0),
  eta_consolidada_min numeric(8,2) CHECK (eta_consolidada_min IS NULL OR eta_consolidada_min >= 0),
  diferencia_eta_min numeric(8,2) GENERATED ALWAYS AS (
    CASE WHEN eta_principal_min IS NOT NULL AND eta_consolidada_min IS NOT NULL
      THEN eta_consolidada_min - eta_principal_min END
  ) STORED,
  tiempo_real_llegada_min numeric(8,2) CHECK (
    tiempo_real_llegada_min IS NULL OR tiempo_real_llegada_min > 0
  ),
  error_principal_min numeric(8,2) GENERATED ALWAYS AS (
    CASE WHEN tiempo_real_llegada_min IS NOT NULL AND eta_principal_min IS NOT NULL
      THEN pg_catalog.abs(eta_principal_min - tiempo_real_llegada_min) END
  ) STORED,
  error_consolidada_min numeric(8,2) GENERATED ALWAYS AS (
    CASE WHEN tiempo_real_llegada_min IS NOT NULL AND eta_consolidada_min IS NOT NULL
      THEN pg_catalog.abs(eta_consolidada_min - tiempo_real_llegada_min) END
  ) STORED,
  creada_en timestamptz NOT NULL DEFAULT pg_catalog.now(),
  llegada_observada_en timestamptz,
  UNIQUE (id_posicion, id_parada),
  CHECK (id_posicion > 0)
);

ALTER TABLE moviqro_privado.gps_colaboracion_consentimientos ENABLE ROW LEVEL SECURITY;
ALTER TABLE moviqro_privado.gps_colaborativo_configuracion ENABLE ROW LEVEL SECURITY;
ALTER TABLE moviqro_privado.gps_observaciones_secundarias ENABLE ROW LEVEL SECURITY;
ALTER TABLE moviqro_privado.gps_posiciones_consolidadas_evaluacion ENABLE ROW LEVEL SECURITY;
ALTER TABLE moviqro_privado.gps_eta_colaborativo_evaluacion ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE
  moviqro_privado.gps_colaboracion_consentimientos,
  moviqro_privado.gps_colaborativo_configuracion,
  moviqro_privado.gps_observaciones_secundarias,
  moviqro_privado.gps_posiciones_consolidadas_evaluacion,
  moviqro_privado.gps_eta_colaborativo_evaluacion
FROM PUBLIC, anon, authenticated, service_role;
DO $private_sequences$
DECLARE v_secuencia text;
BEGIN
  FOR v_secuencia IN
    SELECT pg_catalog.pg_get_serial_sequence(tabla, columna)
    FROM (VALUES
      ('moviqro_privado.gps_observaciones_secundarias', 'id_observacion'),
      ('moviqro_privado.gps_posiciones_consolidadas_evaluacion', 'id_posicion'),
      ('moviqro_privado.gps_eta_colaborativo_evaluacion', 'id_evaluacion')
    ) AS secuencias(tabla, columna)
  LOOP
    IF v_secuencia IS NOT NULL THEN
      EXECUTE pg_catalog.format(
        'REVOKE ALL ON SEQUENCE %s FROM PUBLIC, anon, authenticated, service_role',
        v_secuencia
      );
    END IF;
  END LOOP;
END
$private_sequences$;

CREATE OR REPLACE FUNCTION moviqro_privado._gps_colaboracion_consentimiento_impl(p_activo boolean)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, moviqro_privado
AS $function$
DECLARE
  v_usuario uuid := auth.uid();
  v_anonimo boolean := COALESCE((auth.jwt() ->> 'is_anonymous')::boolean, false);
  v_habilitada boolean;
  v_horas integer;
BEGIN
  IF v_usuario IS NULL OR NOT v_anonimo THEN
    RAISE EXCEPTION 'Se requiere una sesiÃ³n anÃ³nima para GPS colaborativo'
      USING ERRCODE = '42501';
  END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('gps-colab-session:' || v_usuario::text, 0)
  );
  PERFORM pg_catalog.pg_advisory_xact_lock_shared(
    pg_catalog.hashtextextended('gps-colab-global-switch', 0)
  );
  SELECT c.habilitada, c.consentimiento_horas
    INTO v_habilitada, v_horas
    FROM moviqro_privado.gps_colaborativo_configuracion c
   WHERE c.unica;
  IF NOT FOUND THEN RAISE EXCEPTION 'Falta configuraciÃ³n GPS colaborativa'; END IF;
  IF p_activo AND NOT v_habilitada THEN
    RAISE EXCEPTION 'GPS colaborativo deshabilitado globalmente'
      USING ERRCODE = '55000';
  END IF;
  INSERT INTO moviqro_privado.gps_colaboracion_consentimientos
    (usuario_id, activo, actualizado_en, expira_en)
  VALUES (
    v_usuario, COALESCE(p_activo, false), pg_catalog.now(),
    CASE WHEN p_activo THEN pg_catalog.now() + pg_catalog.make_interval(hours => v_horas)
      ELSE pg_catalog.now() END
  )
  ON CONFLICT (usuario_id) DO UPDATE SET
    activo = EXCLUDED.activo,
    actualizado_en = EXCLUDED.actualizado_en,
    expira_en = EXCLUDED.expira_en;
  RETURN true;
END
$function$;

CREATE OR REPLACE FUNCTION moviqro_privado._gps_recibir_colaboracion_impl(p_observacion jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, moviqro_privado
AS $function$
DECLARE
  v_usuario uuid := auth.uid();
  v_anonimo boolean := COALESCE((auth.jwt() ->> 'is_anonymous')::boolean, false);
  v_sample uuid;
  v_unidad integer;
  v_ruta integer;
  v_lat double precision;
  v_lon double precision;
  v_precision real;
  v_velocidad real;
  v_rumbo real;
  v_precision_rumbo real;
  v_observada timestamptz;
  v_log public.coordenadas_log%ROWTYPE;
  v_referencia public.coordenadas_log%ROWTYPE;
  v_rumbo_principal real;
  v_punto public.geography(Point, 4326);
  v_existe record;
  v_conteo integer;
  v_max_sesion integer;
  v_max_unidad integer;
  v_habilitada boolean;
BEGIN
  IF v_usuario IS NULL OR NOT v_anonimo THEN
    RAISE EXCEPTION 'Se requiere sesiÃ³n anÃ³nima' USING ERRCODE = '42501';
  END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('gps-colab-session:' || v_usuario::text, 0)
  );
  PERFORM pg_catalog.pg_advisory_xact_lock_shared(
    pg_catalog.hashtextextended('gps-colab-global-switch', 0)
  );
  IF NOT EXISTS (
    SELECT 1 FROM moviqro_privado.gps_colaboracion_consentimientos c
    WHERE c.usuario_id = v_usuario
      AND c.activo
      AND c.expira_en > pg_catalog.now()
  ) THEN
    RAISE EXCEPTION 'Consentimiento inactivo o caducado' USING ERRCODE = '42501';
  END IF;
  SELECT c.habilitada, c.max_observaciones_sesion_minuto,
         c.max_observaciones_unidad_minuto
    INTO v_habilitada, v_max_sesion, v_max_unidad
    FROM moviqro_privado.gps_colaborativo_configuracion c
   WHERE c.unica;
  IF NOT FOUND OR NOT v_habilitada THEN
    RAISE EXCEPTION 'GPS colaborativo deshabilitado globalmente' USING ERRCODE = '55000';
  END IF;

  BEGIN
    v_sample := NULLIF(p_observacion ->> 'sample_id', '')::uuid;
    v_unidad := NULLIF(p_observacion ->> 'id_unidad', '')::integer;
    v_ruta := NULLIF(p_observacion ->> 'id_ruta', '')::integer;
    v_lat := NULLIF(p_observacion ->> 'latitud', '')::double precision;
    v_lon := NULLIF(p_observacion ->> 'longitud', '')::double precision;
    v_precision := NULLIF(p_observacion ->> 'precision_m', '')::real;
    v_velocidad := NULLIF(p_observacion ->> 'velocidad_kmh', '')::real;
    v_rumbo := NULLIF(p_observacion ->> 'rumbo_grados', '')::real;
    v_precision_rumbo := NULLIF(p_observacion ->> 'precision_rumbo_grados', '')::real;
    v_observada := NULLIF(p_observacion ->> 'timestamp', '')::timestamptz;
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'Formato de observaciÃ³n GPS invÃ¡lido' USING ERRCODE = '22023';
  END;
  IF v_sample IS NULL OR v_unidad IS NULL OR v_ruta IS NULL
     OR v_lat IS NULL OR v_lon IS NULL
     OR v_lat NOT BETWEEN -90 AND 90 OR v_lon NOT BETWEEN -180 AND 180
     OR (v_lat = 0 AND v_lon = 0)
     OR v_precision IS NULL OR v_precision <= 0 OR v_precision > 20
     OR (v_velocidad IS NOT NULL AND v_velocidad NOT BETWEEN 0 AND 110)
     OR (v_rumbo IS NOT NULL AND v_rumbo NOT BETWEEN 0 AND 360)
     OR (v_precision_rumbo IS NOT NULL AND
         v_precision_rumbo NOT BETWEEN 0.1 AND 180)
     OR v_observada IS NULL THEN
    RAISE EXCEPTION 'ObservaciÃ³n GPS invÃ¡lida' USING ERRCODE = '22023';
  END IF;

  -- Reintentar el mismo sample_id es idempotente y no consume cuota.
  SELECT o.id_unidad, o.id_ruta, o.observada_en,
         public.ST_Y(o.posicion::public.geometry) AS latitud,
         public.ST_X(o.posicion::public.geometry) AS longitud
    INTO v_existe
    FROM moviqro_privado.gps_observaciones_secundarias o
   WHERE o.usuario_id = v_usuario AND o.sample_id = v_sample;
  IF FOUND THEN
    IF v_existe.id_unidad = v_unidad AND v_existe.id_ruta = v_ruta
       AND v_existe.observada_en = v_observada
       AND v_existe.latitud = v_lat AND v_existe.longitud = v_lon THEN
      RETURN pg_catalog.jsonb_build_object('aceptada', true, 'duplicada', true);
    END IF;
    RAISE EXCEPTION 'sample_id reutilizado con otro contenido' USING ERRCODE = '23505';
  END IF;

  -- Orden fijo de locks: sesiÃ³n y luego unidad. No se bloquea la fila de unidades.
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('gps-colab-unit:' || v_unidad::text, 0)
  );
  IF EXISTS (
    SELECT 1 FROM moviqro_privado.gps_observaciones_secundarias o
    WHERE o.usuario_id = v_usuario AND o.id_unidad = v_unidad
      AND o.observada_en = v_observada
  ) THEN
    RAISE EXCEPTION 'Captura duplicada para esta sesiÃ³n y unidad' USING ERRCODE = '23505';
  END IF;
  IF v_observada < pg_catalog.now() - interval '15 seconds'
     OR v_observada > pg_catalog.now() + interval '5 seconds' THEN
    RAISE EXCEPTION 'ObservaciÃ³n GPS fuera de vigencia' USING ERRCODE = '22023';
  END IF;

  SELECT l.* INTO v_log
  FROM public.coordenadas_log l
  JOIN public.conductores d ON d.id_conductor = l.id_conductor
  JOIN public.unidades u ON u.id_unidad = l.id_unidad
  JOIN public.rutas r ON r.id_ruta = u.id_ruta
  WHERE l.id_unidad = v_unidad
    AND l.id_ruta = v_ruta
    AND u.id_ruta = v_ruta
    AND u.estado_operativo IN ('en_ruta', 'desvio')
    AND r.activa
    AND l.origen_dato = 'real'
    AND d.id_unidad = v_unidad
    AND d.rol_gps = 'principal'
    AND d.activo
    AND l.latitud BETWEEN -90 AND 90
    AND l.longitud BETWEEN -180 AND 180
    AND NOT (l.latitud = 0 AND l.longitud = 0)
    AND l.precision_gps_m > 0 AND l.precision_gps_m <= 20
    AND (l.velocidad_kmh IS NULL OR l.velocidad_kmh BETWEEN 0 AND 110)
    AND l.fecha_hora >= pg_catalog.now() - interval '15 seconds'
    AND l.fecha_hora <= pg_catalog.now() + interval '5 seconds'
  ORDER BY l.fecha_hora DESC, l.id_log DESC
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No existe GPS principal vigente, real y autorizado';
  END IF;
  SELECT l.* INTO v_referencia
  FROM public.coordenadas_log l
  JOIN public.conductores d ON d.id_conductor = l.id_conductor
  JOIN public.unidades u ON u.id_unidad = l.id_unidad AND u.id_ruta = l.id_ruta
  JOIN public.rutas r ON r.id_ruta = l.id_ruta AND r.activa
  WHERE l.id_unidad = v_unidad
    AND l.id_ruta = v_ruta
    AND l.id_conductor = v_log.id_conductor
    AND l.origen_dato = 'real'
    AND u.estado_operativo IN ('en_ruta', 'desvio')
    AND d.id_unidad = v_unidad
    AND d.rol_gps = 'principal'
    AND d.activo
    AND l.fecha_hora BETWEEN v_observada - interval '5 seconds'
                         AND v_observada + interval '5 seconds'
    AND l.fecha_hora BETWEEN pg_catalog.now() - interval '15 seconds'
                         AND pg_catalog.now() + interval '5 seconds'
    AND l.precision_gps_m > 0 AND l.precision_gps_m <= 20
    AND (l.velocidad_kmh IS NULL OR l.velocidad_kmh BETWEEN 0 AND 110)
  ORDER BY pg_catalog.abs(pg_catalog.date_part('epoch', l.fecha_hora - v_observada)),
           l.id_log DESC
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No hay referencia GPS principal compatible con la captura';
  END IF;
  IF pg_catalog.abs(pg_catalog.date_part('epoch', v_log.fecha_hora - v_observada)) > 5 THEN
    RAISE EXCEPTION 'Lectura fuera de compatibilidad temporal';
  END IF;

  SELECT pg_catalog.degrees(public.ST_Azimuth(
           public.ST_SetSRID(public.ST_MakePoint(p.longitud, p.latitud), 4326)::public.geography,
           public.ST_SetSRID(public.ST_MakePoint(v_referencia.longitud, v_referencia.latitud), 4326)::public.geography
         ))
    INTO v_rumbo_principal
    FROM public.coordenadas_log p
   WHERE p.id_unidad = v_unidad
     AND p.id_ruta = v_ruta
     AND p.id_conductor = v_referencia.id_conductor
     AND p.origen_dato = 'real'
     AND p.fecha_hora < v_referencia.fecha_hora
     AND p.fecha_hora >= v_referencia.fecha_hora - interval '15 seconds'
     AND p.fecha_hora >= pg_catalog.now() - interval '30 seconds'
     AND public.ST_Distance(
       public.ST_SetSRID(public.ST_MakePoint(p.longitud, p.latitud), 4326)::public.geography,
       public.ST_SetSRID(public.ST_MakePoint(v_referencia.longitud, v_referencia.latitud), 4326)::public.geography
     ) > 3
   ORDER BY p.fecha_hora DESC, p.id_log DESC
   LIMIT 1;
  IF NOT public.ST_DWithin(
    public.ST_SetSRID(public.ST_MakePoint(v_lon, v_lat), 4326)::public.geography,
    public.ST_SetSRID(public.ST_MakePoint(v_referencia.longitud, v_referencia.latitud), 4326)::public.geography,
    15
  ) OR NOT public.ST_DWithin(
    public.ST_SetSRID(public.ST_MakePoint(v_lon, v_lat), 4326)::public.geography,
    public.ST_SetSRID(public.ST_MakePoint(v_log.longitud, v_log.latitud), 4326)::public.geography,
    15
  ) THEN
    RAISE EXCEPTION 'ObservaciÃ³n fuera del radio de colaboraciÃ³n';
  END IF;
  IF v_velocidad IS NULL OR v_referencia.velocidad_kmh IS NULL
     OR v_velocidad < 5 OR v_referencia.velocidad_kmh < 5
     OR pg_catalog.abs(v_velocidad - v_referencia.velocidad_kmh) > 10
     OR (v_log.velocidad_kmh IS NOT NULL AND
         (v_log.velocidad_kmh < 5 OR pg_catalog.abs(v_velocidad - v_log.velocidad_kmh) > 10)) THEN
    RAISE EXCEPTION 'Velocidad insuficiente o incompatible';
  END IF;
  IF v_rumbo IS NULL OR v_precision_rumbo IS NULL OR v_precision_rumbo > 45
     OR v_rumbo_principal IS NULL THEN
    RAISE EXCEPTION 'Rumbo no confiable';
  END IF;
  IF LEAST(
       pg_catalog.abs(v_rumbo - v_rumbo_principal),
       360 - pg_catalog.abs(v_rumbo - v_rumbo_principal)
     ) > 45 THEN
    RAISE EXCEPTION 'Rumbo incompatible con la unidad';
  END IF;

  SELECT pg_catalog.count(*) INTO v_conteo
  FROM moviqro_privado.gps_observaciones_secundarias o
  WHERE o.usuario_id = v_usuario AND o.recibida_en > pg_catalog.now() - interval '1 minute';
  IF v_conteo >= v_max_sesion THEN
    RAISE EXCEPTION 'LÃ­mite global por sesiÃ³n excedido' USING ERRCODE = '54000';
  END IF;
  SELECT pg_catalog.count(*) INTO v_conteo
  FROM moviqro_privado.gps_observaciones_secundarias o
  WHERE o.id_unidad = v_unidad AND o.recibida_en > pg_catalog.now() - interval '1 minute';
  IF v_conteo >= v_max_unidad THEN
    RAISE EXCEPTION 'LÃ­mite por unidad excedido' USING ERRCODE = '54000';
  END IF;

  v_punto := public.ST_SetSRID(public.ST_MakePoint(v_lon, v_lat), 4326)::public.geography;
  INSERT INTO moviqro_privado.gps_observaciones_secundarias (
    usuario_id, sample_id, id_unidad, id_ruta, id_log_principal,
    posicion, precision_m, velocidad_kmh, rumbo_grados,
    precision_rumbo_grados, observada_en
  ) VALUES (
    v_usuario, v_sample, v_unidad, v_ruta, v_referencia.id_log,
    v_punto, v_precision, v_velocidad, v_rumbo,
    v_precision_rumbo, v_observada
  );
  RETURN pg_catalog.jsonb_build_object('aceptada', true, 'duplicada', false);
END
$function$;

CREATE OR REPLACE FUNCTION moviqro_privado._gps_worker_lote_impl(p_id_unidad integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, moviqro_privado
AS $function$
DECLARE
  v_habilitada boolean;
  v_principal jsonb;
  v_observaciones jsonb;
  v_anterior jsonb;
  v_ruta integer;
BEGIN
  SELECT c.habilitada INTO v_habilitada
  FROM moviqro_privado.gps_colaborativo_configuracion c WHERE c.unica;
  IF NOT COALESCE(v_habilitada, false) THEN
    RETURN pg_catalog.jsonb_build_object('habilitada', false);
  END IF;
  SELECT u.id_ruta INTO v_ruta
  FROM public.unidades u
  JOIN public.rutas r ON r.id_ruta = u.id_ruta AND r.activa
  WHERE u.id_unidad = p_id_unidad AND u.estado_operativo IN ('en_ruta', 'desvio');
  IF NOT FOUND THEN
    RETURN pg_catalog.jsonb_build_object('habilitada', true, 'principal', NULL, 'observaciones', '[]'::jsonb);
  END IF;

  SELECT pg_catalog.jsonb_build_object(
    'idLectura', l.id_log,
    'idUnidad', l.id_unidad,
    'idRuta', l.id_ruta,
    'latitud', l.latitud,
    'longitud', l.longitud,
    'timestampMs', (pg_catalog.date_part('epoch', l.fecha_hora) * 1000)::bigint,
    'precisionM', l.precision_gps_m,
    'velocidadKmh', l.velocidad_kmh,
    'rumboGrados', CASE WHEN prev.id_log IS NULL THEN NULL ELSE
      pg_catalog.mod(
        pg_catalog.degrees(public.ST_Azimuth(
          public.ST_SetSRID(public.ST_MakePoint(prev.longitud, prev.latitud), 4326)::public.geography,
          public.ST_SetSRID(public.ST_MakePoint(l.longitud, l.latitud), 4326)::public.geography
        ))::numeric + 360, 360
      )::double precision END,
    'precisionRumboGrados', CASE WHEN prev.id_log IS NULL THEN NULL ELSE 45 END
  ) INTO v_principal
  FROM public.coordenadas_log l
  JOIN public.conductores d ON d.id_conductor = l.id_conductor
  JOIN public.unidades u ON u.id_unidad = l.id_unidad AND u.id_ruta = l.id_ruta
  JOIN public.rutas r ON r.id_ruta = l.id_ruta AND r.activa
  LEFT JOIN LATERAL (
    SELECT p.id_log, p.latitud, p.longitud
    FROM public.coordenadas_log p
    WHERE p.id_unidad = l.id_unidad
      AND p.id_ruta = l.id_ruta
      AND p.id_conductor = l.id_conductor
      AND p.origen_dato = 'real'
      AND p.fecha_hora < l.fecha_hora
      AND p.fecha_hora >= l.fecha_hora - interval '15 seconds'
      AND p.fecha_hora >= pg_catalog.now() - interval '30 seconds'
      AND public.ST_Distance(
        public.ST_SetSRID(public.ST_MakePoint(p.longitud, p.latitud), 4326)::public.geography,
        public.ST_SetSRID(public.ST_MakePoint(l.longitud, l.latitud), 4326)::public.geography
      ) > 3
    ORDER BY p.fecha_hora DESC, p.id_log DESC
    LIMIT 1
  ) prev ON true
  WHERE l.id_unidad = p_id_unidad AND l.id_ruta = v_ruta
    AND l.origen_dato = 'real'
    AND d.id_unidad = p_id_unidad AND d.rol_gps = 'principal' AND d.activo
    AND u.estado_operativo IN ('en_ruta', 'desvio')
    AND l.fecha_hora BETWEEN pg_catalog.now() - interval '15 seconds'
                         AND pg_catalog.now() + interval '5 seconds'
    AND l.precision_gps_m BETWEEN 0.1 AND 20
    AND (l.velocidad_kmh IS NULL OR l.velocidad_kmh BETWEEN 0 AND 110)
  ORDER BY l.fecha_hora DESC, l.id_log DESC
  LIMIT 1;
  IF v_principal IS NULL THEN
    RETURN pg_catalog.jsonb_build_object('habilitada', true, 'principal', NULL, 'observaciones', '[]'::jsonb);
  END IF;

  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
    'idObservacion', o.id_observacion,
    'sampleId', o.sample_id,
    'sessionId', o.usuario_id,
    'idUnidad', o.id_unidad,
    'idRuta', o.id_ruta,
    'idLecturaPrincipal', o.id_log_principal,
    'latitud', public.ST_Y(o.posicion::public.geometry),
    'longitud', public.ST_X(o.posicion::public.geometry),
    'timestampMs', (pg_catalog.date_part('epoch', o.observada_en) * 1000)::bigint,
    'precisionM', o.precision_m,
    'velocidadKmh', o.velocidad_kmh,
    'rumboGrados', o.rumbo_grados,
    'precisionRumboGrados', o.precision_rumbo_grados,
    'principalReferencia', pg_catalog.jsonb_build_object(
      'idLectura', l.id_log,
      'idUnidad', l.id_unidad,
      'idRuta', l.id_ruta,
      'latitud', l.latitud,
      'longitud', l.longitud,
      'timestampMs', (pg_catalog.date_part('epoch', l.fecha_hora) * 1000)::bigint,
      'precisionM', l.precision_gps_m,
      'velocidadKmh', l.velocidad_kmh,
      'rumboGrados', CASE WHEN prev.id_log IS NULL THEN NULL ELSE
        pg_catalog.mod(
          pg_catalog.degrees(public.ST_Azimuth(
            public.ST_SetSRID(public.ST_MakePoint(prev.longitud, prev.latitud), 4326)::public.geography,
            public.ST_SetSRID(public.ST_MakePoint(l.longitud, l.latitud), 4326)::public.geography
          ))::numeric + 360, 360
        )::double precision END,
      'precisionRumboGrados', CASE WHEN prev.id_log IS NULL THEN NULL ELSE 45 END
    )
  ) ORDER BY o.observada_en), '[]'::jsonb)
    INTO v_observaciones
  FROM moviqro_privado.gps_observaciones_secundarias o
  JOIN public.coordenadas_log l
    ON l.id_log = o.id_log_principal
   AND l.id_unidad = o.id_unidad
   AND l.id_ruta = o.id_ruta
  JOIN moviqro_privado.gps_colaboracion_consentimientos consent
    ON consent.usuario_id = o.usuario_id
  JOIN public.conductores d ON d.id_conductor = l.id_conductor
  JOIN public.unidades u ON u.id_unidad = o.id_unidad AND u.id_ruta = o.id_ruta
  JOIN public.rutas r ON r.id_ruta = o.id_ruta AND r.activa
  LEFT JOIN LATERAL (
    SELECT p.id_log, p.latitud, p.longitud
    FROM public.coordenadas_log p
    WHERE p.id_unidad = l.id_unidad AND p.id_ruta = l.id_ruta
      AND p.id_conductor = l.id_conductor
      AND p.origen_dato = 'real'
      AND p.fecha_hora < l.fecha_hora
      AND p.fecha_hora >= l.fecha_hora - interval '15 seconds'
      AND p.fecha_hora >= pg_catalog.now() - interval '35 seconds'
      AND public.ST_Distance(
        public.ST_SetSRID(public.ST_MakePoint(p.longitud, p.latitud), 4326)::public.geography,
        public.ST_SetSRID(public.ST_MakePoint(l.longitud, l.latitud), 4326)::public.geography
      ) > 3
    ORDER BY p.fecha_hora DESC, p.id_log DESC LIMIT 1
  ) prev ON true
  WHERE o.id_unidad = p_id_unidad AND o.id_ruta = v_ruta
    AND o.observada_en BETWEEN pg_catalog.now() - interval '15 seconds'
                           AND pg_catalog.now() + interval '5 seconds'
    AND o.recibida_en > pg_catalog.now() - interval '1 minute'
    AND consent.activo AND consent.expira_en > pg_catalog.now()
    AND l.origen_dato = 'real'
    AND l.fecha_hora BETWEEN pg_catalog.now() - interval '20 seconds'
                         AND pg_catalog.now() + interval '5 seconds'
    AND pg_catalog.abs(pg_catalog.date_part('epoch', l.fecha_hora - o.observada_en)) <= 5
    AND l.precision_gps_m BETWEEN 0.1 AND 20
    AND (l.velocidad_kmh IS NULL OR l.velocidad_kmh BETWEEN 0 AND 110)
    AND d.id_unidad = p_id_unidad AND d.rol_gps = 'principal' AND d.activo
    AND u.estado_operativo IN ('en_ruta', 'desvio');

  SELECT pg_catalog.jsonb_build_object(
    'idUnidad', e.id_unidad,
    'idRuta', e.id_ruta,
    'latitud', public.ST_Y(e.posicion::public.geometry),
    'longitud', public.ST_X(e.posicion::public.geometry),
    'timestampMs', (pg_catalog.date_part('epoch', e.calculada_en) * 1000)::bigint
  ) INTO v_anterior
  FROM moviqro_privado.gps_posiciones_consolidadas_evaluacion e
  WHERE e.id_unidad = p_id_unidad AND e.id_ruta = v_ruta
    AND e.calculada_en < pg_catalog.to_timestamp((v_principal ->> 'timestampMs')::double precision / 1000)
  ORDER BY e.calculada_en DESC, e.id_posicion DESC
  LIMIT 1;

  RETURN pg_catalog.jsonb_build_object(
    'habilitada', true,
    'principal', v_principal,
    'observaciones', COALESCE(v_observaciones, '[]'::jsonb),
    'anterior', v_anterior
  );
END
$function$;

CREATE OR REPLACE FUNCTION moviqro_privado._gps_guardar_evaluacion_impl(p_evaluacion jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, moviqro_privado
AS $function$
DECLARE
  v_habilitada boolean;
  v_unidad integer := (p_evaluacion ->> 'id_unidad')::integer;
  v_ruta integer := (p_evaluacion ->> 'id_ruta')::integer;
  v_log bigint := (p_evaluacion ->> 'id_log_principal')::bigint;
  v_lat double precision := (p_evaluacion ->> 'latitud')::double precision;
  v_lon double precision := (p_evaluacion ->> 'longitud')::double precision;
  v_peso_p real := (p_evaluacion ->> 'peso_principal')::real;
  v_peso_c real := (p_evaluacion ->> 'peso_colaborativo')::real;
  v_conteo integer := (p_evaluacion ->> 'observaciones_compatibles')::integer;
  v_estado text := p_evaluacion ->> 'estado';
  v_firma text := p_evaluacion ->> 'conjunto_firma';
  v_ids_obs bigint[];
  v_ids_logs bigint[];
  v_id bigint;
BEGIN
  SELECT c.habilitada INTO v_habilitada
  FROM moviqro_privado.gps_colaborativo_configuracion c WHERE c.unica;
  IF NOT COALESCE(v_habilitada, false) THEN
    RETURN pg_catalog.jsonb_build_object('guardada', false, 'motivo', 'deshabilitada');
  END IF;
  IF v_unidad IS NULL OR v_ruta IS NULL OR v_log IS NULL
     OR v_lat NOT BETWEEN -90 AND 90 OR v_lon NOT BETWEEN -180 AND 180
     OR (v_lat = 0 AND v_lon = 0)
     OR v_peso_p < 0.75 OR v_peso_c < 0 OR v_peso_c > 0.25
     OR pg_catalog.abs(v_peso_p + v_peso_c - 1) >= 0.0001
     OR v_conteo < 0
     OR v_estado NOT IN ('principal_solo', 'fusion_evaluacion')
     OR v_firma IS NULL OR v_firma !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'Resultado de evaluaciÃ³n GPS invÃ¡lido' USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.coordenadas_log l
    JOIN public.conductores d ON d.id_conductor = l.id_conductor
    JOIN public.unidades u ON u.id_unidad = l.id_unidad AND u.id_ruta = l.id_ruta
    JOIN public.rutas r ON r.id_ruta = l.id_ruta AND r.activa
    WHERE l.id_log = v_log AND l.id_unidad = v_unidad AND l.id_ruta = v_ruta
      AND l.origen_dato = 'real'
      AND d.id_unidad = v_unidad AND d.rol_gps = 'principal' AND d.activo
      AND u.estado_operativo IN ('en_ruta', 'desvio')
      AND l.fecha_hora BETWEEN pg_catalog.now() - interval '15 seconds'
                           AND pg_catalog.now() + interval '5 seconds'
      AND l.precision_gps_m BETWEEN 0.1 AND 20
  ) THEN
    RAISE EXCEPTION 'Lectura principal no autorizada para evaluaciÃ³n';
  END IF;
  SELECT COALESCE(pg_catalog.array_agg(x::bigint), '{}'::bigint[])
    INTO v_ids_obs
    FROM pg_catalog.jsonb_array_elements_text(
      COALESCE(p_evaluacion -> 'ids_observaciones', '[]'::jsonb)
    ) AS ids(x);
  SELECT COALESCE(pg_catalog.array_agg(x::bigint), '{}'::bigint[])
    INTO v_ids_logs
    FROM pg_catalog.jsonb_array_elements_text(
      COALESCE(p_evaluacion -> 'ids_lecturas_principales', '[]'::jsonb)
    ) AS ids(x);
  INSERT INTO moviqro_privado.gps_posiciones_consolidadas_evaluacion (
    id_unidad, id_ruta, id_log_principal, posicion,
    peso_principal, peso_colaborativo, observaciones_compatibles,
    estado, motivo, ids_observaciones, ids_lecturas_principales, conjunto_firma
  ) VALUES (
    v_unidad, v_ruta, v_log,
    public.ST_SetSRID(public.ST_MakePoint(v_lon, v_lat), 4326)::public.geography,
    v_peso_p, v_peso_c, v_conteo, v_estado,
    NULLIF(p_evaluacion ->> 'motivo', ''),
    v_ids_obs, v_ids_logs, v_firma
  )
  ON CONFLICT (conjunto_firma) DO NOTHING
  RETURNING id_posicion INTO v_id;
  RETURN pg_catalog.jsonb_build_object('guardada', v_id IS NOT NULL, 'id_posicion', v_id);
END
$function$;

CREATE OR REPLACE FUNCTION moviqro_privado._gps_guardar_eta_evaluacion_impl(p_eta jsonb)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, moviqro_privado
AS $function$
DECLARE
  v_posicion bigint := (p_eta ->> 'id_posicion')::bigint;
  v_unidad integer := (p_eta ->> 'id_unidad')::integer;
  v_ruta integer := (p_eta ->> 'id_ruta')::integer;
  v_parada integer := (p_eta ->> 'id_parada')::integer;
  v_referencia timestamptz := (p_eta ->> 'referencia_en')::timestamptz;
  v_eta_p numeric := NULLIF(p_eta ->> 'eta_principal_min', '')::numeric;
  v_eta_c numeric := NULLIF(p_eta ->> 'eta_consolidada_min', '')::numeric;
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM moviqro_privado.gps_posiciones_consolidadas_evaluacion e
    JOIN public.paradas p ON p.id_parada = v_parada AND p.id_ruta = e.id_ruta
    WHERE e.id_posicion = v_posicion AND e.id_unidad = v_unidad AND e.id_ruta = v_ruta
  ) OR v_referencia IS NULL OR v_referencia > pg_catalog.now() + interval '5 seconds'
     OR v_eta_p < 0 OR v_eta_c < 0 THEN
    RAISE EXCEPTION 'Par de ETA experimental invÃ¡lido' USING ERRCODE = '22023';
  END IF;
  INSERT INTO moviqro_privado.gps_eta_colaborativo_evaluacion (
    id_posicion, id_unidad, id_ruta, id_parada, referencia_en,
    eta_principal_min, eta_consolidada_min
  ) VALUES (
    v_posicion, v_unidad, v_ruta, v_parada, v_referencia, v_eta_p, v_eta_c
  )
  ON CONFLICT (id_posicion, id_parada) DO NOTHING;
  RETURN FOUND;
END
$function$;

CREATE OR REPLACE FUNCTION moviqro_privado._gps_purgar_impl()
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, moviqro_privado
AS $function$
DECLARE
  v_horas integer;
  v_total bigint := 0;
  v_borradas bigint;
BEGIN
  SELECT c.retencion_horas INTO v_horas
  FROM moviqro_privado.gps_colaborativo_configuracion c WHERE c.unica;
  IF v_horas IS NULL THEN RAISE EXCEPTION 'Falta configuraciÃ³n de retenciÃ³n'; END IF;
  DELETE FROM moviqro_privado.gps_eta_colaborativo_evaluacion
  WHERE creada_en < pg_catalog.now() - pg_catalog.make_interval(hours => v_horas);
  GET DIAGNOSTICS v_borradas = ROW_COUNT;
  v_total := v_total + v_borradas;
  DELETE FROM moviqro_privado.gps_posiciones_consolidadas_evaluacion
  WHERE calculada_en < pg_catalog.now() - pg_catalog.make_interval(hours => v_horas);
  GET DIAGNOSTICS v_borradas = ROW_COUNT;
  v_total := v_total + v_borradas;
  DELETE FROM moviqro_privado.gps_observaciones_secundarias
  WHERE recibida_en < pg_catalog.now() - pg_catalog.make_interval(hours => v_horas);
  GET DIAGNOSTICS v_borradas = ROW_COUNT;
  RETURN v_total + v_borradas;
END
$function$;

CREATE OR REPLACE FUNCTION moviqro_privado._gps_desactivar_emergencia_impl()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, moviqro_privado
AS $function$
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('gps-colab-global-switch', 0)
  );
  UPDATE moviqro_privado.gps_colaborativo_configuracion
     SET habilitada = false
   WHERE unica;
  UPDATE moviqro_privado.gps_colaboracion_consentimientos
     SET activo = false, actualizado_en = pg_catalog.now(), expira_en = pg_catalog.now()
   WHERE activo;
  RETURN true;
END
$function$;

CREATE OR REPLACE FUNCTION public.gps_colaboracion_consentimiento(p_activo boolean)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public, auth, moviqro_privado
AS $function$
BEGIN
  RETURN moviqro_privado._gps_colaboracion_consentimiento_impl(p_activo);
END
$function$;

CREATE OR REPLACE FUNCTION public.gps_recibir_colaboracion(p_observacion jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public, auth, moviqro_privado
AS $function$
BEGIN
  RETURN moviqro_privado._gps_recibir_colaboracion_impl(p_observacion);
END
$function$;

CREATE OR REPLACE FUNCTION public.gps_colaboracion_worker_lote(p_id_unidad integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public, auth, moviqro_privado
AS $function$
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'Solo service_role puede consultar el lote colaborativo' USING ERRCODE = '42501';
  END IF;
  RETURN moviqro_privado._gps_worker_lote_impl(p_id_unidad);
END
$function$;

CREATE OR REPLACE FUNCTION public.gps_colaboracion_guardar_evaluacion(p_evaluacion jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public, auth, moviqro_privado
AS $function$
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'Solo service_role puede guardar evaluaciÃ³n' USING ERRCODE = '42501';
  END IF;
  RETURN moviqro_privado._gps_guardar_evaluacion_impl(p_evaluacion);
END
$function$;

CREATE OR REPLACE FUNCTION public.gps_colaboracion_guardar_eta_evaluacion(p_eta jsonb)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public, auth, moviqro_privado
AS $function$
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'Solo service_role puede guardar ETA experimental' USING ERRCODE = '42501';
  END IF;
  RETURN moviqro_privado._gps_guardar_eta_evaluacion_impl(p_eta);
END
$function$;

CREATE OR REPLACE FUNCTION public.gps_colaboracion_purgar()
RETURNS bigint
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public, auth, moviqro_privado
AS $function$
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'Solo service_role puede purgar retenciÃ³n' USING ERRCODE = '42501';
  END IF;
  RETURN moviqro_privado._gps_purgar_impl();
END
$function$;

CREATE OR REPLACE FUNCTION public.gps_colaboracion_desactivar_emergencia()
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public, auth, moviqro_privado
AS $function$
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'Solo service_role puede desactivar la colaboraciÃ³n' USING ERRCODE = '42501';
  END IF;
  RETURN moviqro_privado._gps_desactivar_emergencia_impl();
END
$function$;

-- RevocaciÃ³n explÃ­cita de EXECUTE antes de otorgar los accesos mÃ­nimos.
REVOKE EXECUTE ON FUNCTION moviqro_privado._gps_colaboracion_consentimiento_impl(boolean)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION moviqro_privado._gps_recibir_colaboracion_impl(jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION moviqro_privado._gps_worker_lote_impl(integer)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION moviqro_privado._gps_guardar_evaluacion_impl(jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION moviqro_privado._gps_guardar_eta_evaluacion_impl(jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION moviqro_privado._gps_purgar_impl()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION moviqro_privado._gps_desactivar_emergencia_impl()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.gps_colaboracion_consentimiento(boolean)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.gps_recibir_colaboracion(jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.gps_colaboracion_worker_lote(integer)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.gps_colaboracion_guardar_evaluacion(jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.gps_colaboracion_guardar_eta_evaluacion(jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.gps_colaboracion_purgar()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.gps_colaboracion_desactivar_emergencia()
  FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION moviqro_privado._gps_colaboracion_consentimiento_impl(boolean)
  TO authenticated;
GRANT EXECUTE ON FUNCTION moviqro_privado._gps_recibir_colaboracion_impl(jsonb)
  TO authenticated;
GRANT EXECUTE ON FUNCTION moviqro_privado._gps_worker_lote_impl(integer)
  TO service_role;
GRANT EXECUTE ON FUNCTION moviqro_privado._gps_guardar_evaluacion_impl(jsonb)
  TO service_role;
GRANT EXECUTE ON FUNCTION moviqro_privado._gps_guardar_eta_evaluacion_impl(jsonb)
  TO service_role;
GRANT EXECUTE ON FUNCTION moviqro_privado._gps_purgar_impl()
  TO service_role;
GRANT EXECUTE ON FUNCTION moviqro_privado._gps_desactivar_emergencia_impl()
  TO service_role;
GRANT EXECUTE ON FUNCTION public.gps_colaboracion_consentimiento(boolean)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.gps_recibir_colaboracion(jsonb)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.gps_colaboracion_worker_lote(integer)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.gps_colaboracion_guardar_evaluacion(jsonb)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.gps_colaboracion_guardar_eta_evaluacion(jsonb)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.gps_colaboracion_purgar()
  TO service_role;
GRANT EXECUTE ON FUNCTION public.gps_colaboracion_desactivar_emergencia()
  TO service_role;

-- Mantiene el canal principal de escritura exclusivamente detrÃ¡s de su RPC existente.
REVOKE INSERT ON public.coordenadas_log FROM PUBLIC, anon, authenticated;
REVOKE UPDATE ON public.unidades FROM PUBLIC, anon, authenticated;

COMMIT;
