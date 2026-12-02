-- INSTALACIÓN PROPUESTA V5.3. No ejecutar directamente en Supabase.
-- Requiere ejecutar primero 007_recorridos_bidireccionales_v5_3_preflight.sql y
-- aportar en campo los dos trazados, terminales y secuencias reales por ruta.
-- No invierte rutas/paradas ni elimina objetos V5.2; limita fn_registrar_llegada
-- a estimaciones del recorrido y ciclo activos.
BEGIN;

DO $preflight$
DECLARE
  v_col record;
  v_type text;
BEGIN
  IF to_regclass('public.rutas') IS NULL
     OR to_regclass('public.paradas') IS NULL
     OR to_regclass('public.unidades') IS NULL
     OR to_regclass('public.coordenadas_log') IS NULL
     OR to_regclass('public.estimaciones_eta') IS NULL
     OR to_regprocedure('auth.role()') IS NULL
     OR to_regprocedure('public.fn_registrar_llegada(integer,integer,timestamp with time zone)') IS NULL THEN
    RAISE EXCEPTION 'Faltan dependencias base; ejecutar primero el preflight V5.3.';
  END IF;
  IF to_regclass('public.recorridos') IS NOT NULL
     OR to_regclass('public.recorrido_paradas') IS NOT NULL
     OR to_regclass('public.unidad_recorrido_estado') IS NOT NULL
     OR to_regprocedure('public.guardar_estado_recorrido(jsonb)') IS NOT NULL THEN
    RAISE EXCEPTION 'Objetos V5.3 ya existentes o instalación parcial; detenerse y revisar.';
  END IF;
  FOR v_col IN
    SELECT * FROM (VALUES
      ('paradas', 'id_parada', 'integer'),
      ('paradas', 'id_ruta', 'integer'),
      ('paradas', 'ubicacion', 'geometry(Point,4326)'),
      ('unidades', 'id_unidad', 'integer'),
      ('coordenadas_log', 'id_log', 'bigint'),
      ('coordenadas_log', 'id_unidad', 'integer'),
      ('coordenadas_log', 'id_ruta', 'integer'),
      ('coordenadas_log', 'origen_dato', 'character varying'),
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
END
$preflight$;

CREATE TABLE public.recorridos (
  id_recorrido uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  id_ruta integer NOT NULL REFERENCES public.rutas(id_ruta) ON DELETE CASCADE,
  sentido varchar(10) NOT NULL CHECK (sentido IN ('ida', 'vuelta')),
  nombre_terminal_origen text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(nombre_terminal_origen)) > 0),
  nombre_terminal_destino text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(nombre_terminal_destino)) > 0),
  terminal_origen public.geometry(Point, 4326) NOT NULL,
  terminal_destino public.geometry(Point, 4326) NOT NULL,
  trazado public.geometry(LineString, 4326) NOT NULL,
  activo boolean NOT NULL DEFAULT true,
  creado_en timestamptz NOT NULL DEFAULT pg_catalog.now(),
  actualizado_en timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (id_ruta, sentido),
  UNIQUE (id_recorrido, id_ruta),
  CHECK (public.ST_NPoints(trazado) >= 2),
  CHECK (NOT public.ST_IsEmpty(terminal_origen)),
  CHECK (NOT public.ST_IsEmpty(terminal_destino)),
  CHECK (NOT public.ST_IsEmpty(trazado))
);

CREATE INDEX idx_recorridos_trazado_gist
  ON public.recorridos USING gist (trazado);
CREATE INDEX idx_recorridos_terminales_gist
  ON public.recorridos USING gist (terminal_origen, terminal_destino);

CREATE TABLE public.recorrido_paradas (
  id_recorrido uuid NOT NULL REFERENCES public.recorridos(id_recorrido) ON DELETE CASCADE,
  id_parada integer NOT NULL REFERENCES public.paradas(id_parada) ON DELETE RESTRICT,
  orden_secuencia integer NOT NULL CHECK (orden_secuencia > 0),
  PRIMARY KEY (id_recorrido, id_parada),
  UNIQUE (id_recorrido, orden_secuencia)
);

CREATE INDEX idx_recorrido_paradas_parada
  ON public.recorrido_paradas (id_parada);

CREATE FUNCTION public.validar_parada_de_recorrido()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public
AS $fn$
DECLARE
  v_ruta_recorrido integer;
  v_ruta_parada integer;
BEGIN
  SELECT r.id_ruta INTO v_ruta_recorrido
    FROM public.recorridos r
   WHERE r.id_recorrido = NEW.id_recorrido;
  SELECT p.id_ruta INTO v_ruta_parada
    FROM public.paradas p
   WHERE p.id_parada = NEW.id_parada;
  IF v_ruta_recorrido IS NULL OR v_ruta_parada IS NULL
     OR v_ruta_recorrido <> v_ruta_parada THEN
    RAISE EXCEPTION 'La parada % no pertenece a la ruta del recorrido %.',
      NEW.id_parada, NEW.id_recorrido;
  END IF;
  RETURN NEW;
END
$fn$;

CREATE TRIGGER trg_validar_parada_de_recorrido
BEFORE INSERT OR UPDATE OF id_recorrido, id_parada
ON public.recorrido_paradas
FOR EACH ROW EXECUTE FUNCTION public.validar_parada_de_recorrido();
REVOKE ALL ON FUNCTION public.validar_parada_de_recorrido()
  FROM PUBLIC, anon, authenticated;

CREATE VIEW public.v_recorridos AS
SELECT
  r.id_recorrido,
  r.id_ruta,
  r.sentido,
  r.nombre_terminal_origen,
  r.nombre_terminal_destino,
  public.ST_AsGeoJSON(r.terminal_origen)::jsonb AS terminal_origen_geojson,
  public.ST_AsGeoJSON(r.terminal_destino)::jsonb AS terminal_destino_geojson,
  public.ST_AsGeoJSON(r.trazado)::jsonb AS trazado_geojson,
  r.activo
FROM public.recorridos r;

CREATE VIEW public.v_recorrido_paradas AS
SELECT
  rp.id_recorrido,
  rp.id_parada,
  p.id_ruta,
  p.nombre,
  p.referencia_vial,
  rp.orden_secuencia,
  p.es_nodo_transferencia,
  public.ST_AsGeoJSON(p.ubicacion)::jsonb AS ubicacion_geojson
FROM public.recorrido_paradas rp
JOIN public.paradas p ON p.id_parada = rp.id_parada;

CREATE TABLE public.unidad_recorrido_estado (
  id_unidad integer PRIMARY KEY REFERENCES public.unidades(id_unidad) ON DELETE CASCADE,
  id_ruta integer NOT NULL REFERENCES public.rutas(id_ruta) ON DELETE RESTRICT,
  id_recorrido uuid REFERENCES public.recorridos(id_recorrido) ON DELETE RESTRICT,
  sentido varchar(10) CHECK (sentido IS NULL OR sentido IN ('ida', 'vuelta')),
  estado varchar(32) NOT NULL CHECK (estado IN (
    'ida', 'llegada_terminal_destino', 'espera_terminal_destino',
    'vuelta', 'llegada_terminal_origen', 'espera_terminal_origen',
    'indeterminado'
  )),
  id_ciclo_operativo uuid,
  progreso_m numeric(12,2) CHECK (progreso_m IS NULL OR progreso_m >= 0),
  ultima_lectura_id bigint NOT NULL DEFAULT 0 CHECK (ultima_lectura_id >= 0),
  estado_confirmado varchar(32) CHECK (estado_confirmado IS NULL OR estado_confirmado IN (
    'ida', 'llegada_terminal_destino', 'espera_terminal_destino',
    'vuelta', 'llegada_terminal_origen', 'espera_terminal_origen'
  )),
  lecturas_compatibles smallint NOT NULL DEFAULT 0 CHECK (lecturas_compatibles >= 0),
  lecturas_terminales smallint NOT NULL DEFAULT 0 CHECK (lecturas_terminales >= 0),
  lecturas_salida smallint NOT NULL DEFAULT 0 CHECK (lecturas_salida >= 0),
  actualizado_en timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CHECK (
    (id_recorrido IS NULL AND sentido IS NULL)
    OR (id_recorrido IS NOT NULL AND sentido IS NOT NULL AND id_ciclo_operativo IS NOT NULL)
  )
);

ALTER TABLE public.estimaciones_eta
  ADD COLUMN id_ruta integer REFERENCES public.rutas(id_ruta) ON DELETE SET NULL,
  ADD COLUMN id_recorrido uuid REFERENCES public.recorridos(id_recorrido) ON DELETE SET NULL,
  ADD COLUMN id_ciclo_operativo uuid;

ALTER TABLE public.estimaciones_eta
  ADD CONSTRAINT estimaciones_eta_contexto_recorrido_check
  CHECK (
    (id_ruta IS NULL AND id_recorrido IS NULL AND id_ciclo_operativo IS NULL)
    OR (id_ruta IS NOT NULL AND id_recorrido IS NOT NULL AND id_ciclo_operativo IS NOT NULL)
  );

CREATE INDEX idx_estimaciones_eta_contexto_recorrido
  ON public.estimaciones_eta (
    id_unidad, id_ruta, id_recorrido, id_ciclo_operativo,
    id_parada_objetivo, fecha_calculo DESC
  );

CREATE FUNCTION public.guardar_estado_recorrido(p_estado jsonb)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth
AS $fn$
DECLARE
  v_unidad integer := NULLIF(p_estado ->> 'id_unidad', '')::integer;
  v_ruta integer := NULLIF(p_estado ->> 'id_ruta', '')::integer;
  v_recorrido uuid := NULLIF(p_estado ->> 'id_recorrido', '')::uuid;
  v_sentido text := NULLIF(p_estado ->> 'sentido', '');
  v_estado text := p_estado ->> 'estado';
  v_ciclo uuid := NULLIF(p_estado ->> 'id_ciclo_operativo', '')::uuid;
  v_lectura bigint := COALESCE(NULLIF(p_estado ->> 'ultima_lectura_id', '')::bigint, 0);
  v_ruta_recorrido integer;
  v_sentido_recorrido text;
  v_filas integer := 0;
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'Solo el worker de confianza puede persistir el estado del recorrido.'
      USING ERRCODE = '42501';
  END IF;
  IF v_unidad IS NULL OR v_ruta IS NULL OR v_estado IS NULL OR v_estado NOT IN (
    'ida', 'llegada_terminal_destino', 'espera_terminal_destino',
    'vuelta', 'llegada_terminal_origen', 'espera_terminal_origen',
    'indeterminado'
  ) OR v_lectura < 0 THEN
    RAISE EXCEPTION 'Estado de recorrido inválido.';
  END IF;
  IF v_recorrido IS NOT NULL THEN
    SELECT r.id_ruta, r.sentido INTO v_ruta_recorrido, v_sentido_recorrido
      FROM public.recorridos r
     WHERE r.id_recorrido = v_recorrido AND r.activo;
    IF v_ruta_recorrido IS DISTINCT FROM v_ruta
       OR v_sentido_recorrido IS DISTINCT FROM v_sentido
       OR v_ciclo IS NULL THEN
      RAISE EXCEPTION 'El recorrido, sentido, ruta y ciclo no son consistentes.';
    END IF;
    IF (v_sentido = 'ida' AND v_estado IN ('vuelta', 'llegada_terminal_origen', 'espera_terminal_origen'))
       OR (v_sentido = 'vuelta' AND v_estado IN ('ida', 'llegada_terminal_destino', 'espera_terminal_destino')) THEN
      RAISE EXCEPTION 'El estado no coincide con el sentido configurado.';
    END IF;
  ELSIF v_sentido IS NOT NULL OR v_ciclo IS NOT NULL THEN
    RAISE EXCEPTION 'Un estado sin recorrido no puede declarar sentido ni ciclo.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.unidades u
     WHERE u.id_unidad = v_unidad
       AND u.id_ruta = v_ruta
       AND u.estado_operativo IN ('en_ruta', 'desvio')
  ) THEN
    RAISE EXCEPTION 'La unidad no está asignada a la ruta operativa declarada.';
  END IF;
  IF v_lectura > 0 AND NOT EXISTS (
    SELECT 1 FROM public.coordenadas_log l
     WHERE l.id_log = v_lectura
       AND l.id_unidad = v_unidad
       AND l.id_ruta = v_ruta
       AND l.origen_dato = 'real'
  ) THEN
    RAISE EXCEPTION 'La última lectura no pertenece a la unidad/ruta real declarada.';
  END IF;

  INSERT INTO public.unidad_recorrido_estado (
    id_unidad, id_ruta, id_recorrido, sentido, estado, id_ciclo_operativo,
    progreso_m, ultima_lectura_id, estado_confirmado, lecturas_compatibles,
    lecturas_terminales, lecturas_salida, actualizado_en
  ) VALUES (
    v_unidad, v_ruta, v_recorrido, v_sentido, v_estado, v_ciclo,
    NULLIF(p_estado ->> 'progreso_m', '')::numeric, v_lectura,
    NULLIF(p_estado ->> 'estado_confirmado', ''),
    COALESCE(NULLIF(p_estado ->> 'lecturas_compatibles', '')::smallint, 0),
    COALESCE(NULLIF(p_estado ->> 'lecturas_terminales', '')::smallint, 0),
    COALESCE(NULLIF(p_estado ->> 'lecturas_salida', '')::smallint, 0),
    pg_catalog.now()
  )
  ON CONFLICT (id_unidad) DO UPDATE SET
    id_ruta = EXCLUDED.id_ruta,
    id_recorrido = EXCLUDED.id_recorrido,
    sentido = EXCLUDED.sentido,
    estado = EXCLUDED.estado,
    id_ciclo_operativo = EXCLUDED.id_ciclo_operativo,
    progreso_m = EXCLUDED.progreso_m,
    ultima_lectura_id = EXCLUDED.ultima_lectura_id,
    estado_confirmado = EXCLUDED.estado_confirmado,
    lecturas_compatibles = EXCLUDED.lecturas_compatibles,
    lecturas_terminales = EXCLUDED.lecturas_terminales,
    lecturas_salida = EXCLUDED.lecturas_salida,
    actualizado_en = pg_catalog.now()
  WHERE public.unidad_recorrido_estado.ultima_lectura_id <= EXCLUDED.ultima_lectura_id;

  GET DIAGNOSTICS v_filas = ROW_COUNT;
  RETURN v_filas > 0;
END
$fn$;

CREATE FUNCTION public.validar_contexto_estimacion_recorrido()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public
AS $fn$
BEGIN
  IF NEW.id_ruta IS NULL
     AND NEW.id_recorrido IS NULL
     AND NEW.id_ciclo_operativo IS NULL THEN
    RETURN NEW;
  END IF;
  IF NEW.id_ruta IS NULL
     OR NEW.id_recorrido IS NULL
     OR NEW.id_ciclo_operativo IS NULL THEN
    RAISE EXCEPTION 'El contexto ETA requiere ruta, recorrido y ciclo operativo.';
  END IF;
  IF NOT EXISTS (
    SELECT 1
      FROM public.recorridos r
      JOIN public.unidad_recorrido_estado s
        ON s.id_unidad = NEW.id_unidad
       AND s.id_ruta = NEW.id_ruta
       AND s.id_recorrido = NEW.id_recorrido
       AND s.id_ciclo_operativo = NEW.id_ciclo_operativo
     WHERE r.id_recorrido = NEW.id_recorrido
       AND r.id_ruta = NEW.id_ruta
       AND r.activo
       AND s.estado = r.sentido
       AND EXISTS (
         SELECT 1
           FROM public.recorrido_paradas rp
          WHERE rp.id_recorrido = r.id_recorrido
            AND rp.id_parada = NEW.id_parada_objetivo
       )
  ) THEN
    RAISE EXCEPTION 'ETA incompatible con la ruta, sentido, unidad, ciclo o parada activos.';
  END IF;
  RETURN NEW;
END
$fn$;

CREATE TRIGGER trg_validar_contexto_estimacion_recorrido
BEFORE INSERT ON public.estimaciones_eta
FOR EACH ROW EXECUTE FUNCTION public.validar_contexto_estimacion_recorrido();
REVOKE ALL ON FUNCTION public.validar_contexto_estimacion_recorrido()
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.fn_registrar_llegada(
  p_id_unidad integer,
  p_id_parada integer,
  p_momento timestamptz DEFAULT now()
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $fn$
DECLARE
  v_filas integer;
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'Solo el worker de confianza puede registrar llegadas.'
      USING ERRCODE = '42501';
  END IF;
  UPDATE public.estimaciones_eta e
     SET tiempo_real_min = greatest(
           0.01,
           round((extract(epoch from (p_momento - e.fecha_calculo)) / 60.0)::numeric, 2)
         ),
         fecha_llegada = p_momento
   WHERE e.id_unidad = p_id_unidad
     AND e.id_parada_objetivo = p_id_parada
     AND e.id_ruta IS NOT NULL
     AND e.id_recorrido IS NOT NULL
     AND e.id_ciclo_operativo IS NOT NULL
     AND e.tiempo_real_min IS NULL
     AND e.fecha_calculo <= p_momento
     AND e.fecha_calculo >= p_momento - interval '2 hours'
     AND EXISTS (
       SELECT 1
         FROM public.unidad_recorrido_estado s
         JOIN public.recorridos r
           ON r.id_recorrido = s.id_recorrido
          AND r.id_ruta = s.id_ruta
        WHERE s.id_unidad = e.id_unidad
          AND s.id_ruta = e.id_ruta
          AND s.id_recorrido = e.id_recorrido
          AND s.id_ciclo_operativo = e.id_ciclo_operativo
          AND r.activo
          AND (
            (r.sentido = 'ida' AND s.estado IN ('ida', 'llegada_terminal_destino'))
            OR (r.sentido = 'vuelta' AND s.estado IN ('vuelta', 'llegada_terminal_origen'))
          )
          AND EXISTS (
            SELECT 1
              FROM public.recorrido_paradas rp
             WHERE rp.id_recorrido = r.id_recorrido
               AND rp.id_parada = e.id_parada_objetivo
          )
     );
  GET DIAGNOSTICS v_filas = ROW_COUNT;
  RETURN v_filas;
END
$fn$;

ALTER TABLE public.recorridos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.recorrido_paradas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.unidad_recorrido_estado ENABLE ROW LEVEL SECURITY;

CREATE POLICY recorridos_lectura_publica
  ON public.recorridos FOR SELECT TO anon, authenticated, service_role
  USING (activo);
CREATE POLICY recorrido_paradas_lectura_publica
  ON public.recorrido_paradas FOR SELECT TO anon, authenticated, service_role
  USING (true);
CREATE POLICY unidad_recorrido_estado_lectura_publica
  ON public.unidad_recorrido_estado FOR SELECT TO anon, authenticated, service_role
  USING (true);
REVOKE ALL ON public.recorridos, public.recorrido_paradas, public.unidad_recorrido_estado
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.recorridos, public.recorrido_paradas, public.unidad_recorrido_estado
  TO anon, authenticated, service_role;
GRANT INSERT, UPDATE, DELETE ON public.recorridos, public.recorrido_paradas
  TO service_role;
GRANT SELECT ON public.v_recorridos, public.v_recorrido_paradas
  TO anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.guardar_estado_recorrido(jsonb)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.guardar_estado_recorrido(jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.fn_registrar_llegada(integer, integer, timestamptz)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fn_registrar_llegada(integer, integer, timestamptz)
  TO service_role;

DO $realtime$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_publication_tables
     WHERE pubname = 'supabase_realtime'
       AND schemaname = 'public'
       AND tablename = 'unidad_recorrido_estado'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.unidad_recorrido_estado;
  END IF;
END
$realtime$;

COMMIT;
