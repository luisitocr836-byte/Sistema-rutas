-- ROLLBACK V5.3. Revisar primero el resultado del preflight de rollback.
-- El script se detiene si ya hay estimaciones enlazadas al recorrido/ciclo para
-- evitar borrar su contexto histórico. Exporte/decida explícitamente antes de forzar.
-- Restaura fn_registrar_llegada a su definición V5.2.
BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.recorridos') IS NULL
     OR to_regclass('public.recorrido_paradas') IS NULL
     OR to_regclass('public.unidad_recorrido_estado') IS NULL THEN
    RAISE EXCEPTION 'Rollback detenido: V5.3 no está instalada por completo; revisar el esquema antes de continuar.';
  END IF;
  IF to_regclass('public.estimaciones_eta') IS NOT NULL
     AND EXISTS (
       SELECT 1 FROM public.estimaciones_eta
        WHERE id_recorrido IS NOT NULL OR id_ciclo_operativo IS NOT NULL
     ) THEN
    RAISE EXCEPTION 'Rollback detenido: existen ETA con contexto V5.3. Exporte y archive el histórico antes de continuar.';
  END IF;
END
$guard$;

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
  UPDATE public.estimaciones_eta e
     SET tiempo_real_min = greatest(
           0.01,
           round((extract(epoch from (p_momento - e.fecha_calculo)) / 60.0)::numeric, 2)
         ),
         fecha_llegada = p_momento
   WHERE e.id_unidad = p_id_unidad
     AND e.id_parada_objetivo = p_id_parada
     AND e.tiempo_real_min IS NULL
     AND e.fecha_calculo <= p_momento
     AND e.fecha_calculo >= p_momento - interval '2 hours';
  GET DIAGNOSTICS v_filas = ROW_COUNT;
  RETURN v_filas;
END
$fn$;

DO $realtime$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_publication_tables
     WHERE pubname = 'supabase_realtime'
       AND schemaname = 'public'
       AND tablename = 'unidad_recorrido_estado'
  ) THEN
    ALTER PUBLICATION supabase_realtime DROP TABLE public.unidad_recorrido_estado;
  END IF;
END
$realtime$;

DROP FUNCTION IF EXISTS public.guardar_estado_recorrido(jsonb);
DROP TRIGGER IF EXISTS trg_validar_parada_de_recorrido ON public.recorrido_paradas;
DROP FUNCTION IF EXISTS public.validar_parada_de_recorrido();
DROP TRIGGER IF EXISTS trg_validar_contexto_estimacion_recorrido ON public.estimaciones_eta;
DROP FUNCTION IF EXISTS public.validar_contexto_estimacion_recorrido();
DROP VIEW IF EXISTS public.v_recorrido_paradas;
DROP VIEW IF EXISTS public.v_recorridos;
DROP INDEX IF EXISTS public.idx_estimaciones_eta_contexto_recorrido;
DROP TABLE IF EXISTS public.unidad_recorrido_estado;
DROP TABLE IF EXISTS public.recorrido_paradas;
DROP TABLE IF EXISTS public.recorridos;

ALTER TABLE public.estimaciones_eta
  DROP CONSTRAINT IF EXISTS estimaciones_eta_contexto_recorrido_check,
  DROP COLUMN IF EXISTS id_ciclo_operativo,
  DROP COLUMN IF EXISTS id_recorrido,
  DROP COLUMN IF EXISTS id_ruta;

DROP INDEX IF EXISTS public.idx_recorridos_trazado_gist;
DROP INDEX IF EXISTS public.idx_recorridos_terminales_gist;
DROP INDEX IF EXISTS public.idx_recorrido_paradas_parada;

COMMIT;
