-- Rollback destructivo de las tablas privadas V5.2.
-- Preferir gps_colaboracion_desactivar_emergencia() para una desactivación operativa:
-- conserva consentimientos, observaciones y resultados, y no toca el GPS principal.
-- Ejecutar este rollback solo después de exportar/retener los datos requeridos y detener
-- worker/clientes. Nunca restaura INSERT ni permisos de secuencia sobre estimaciones_eta.
BEGIN;

DO $preflight$
BEGIN
  IF to_regnamespace('moviqro_privado') IS NULL
     OR to_regclass('moviqro_privado.gps_colaborativo_configuracion') IS NULL THEN
    RAISE EXCEPTION 'No se encontró la instalación V5.2; no se ejecuta rollback.';
  END IF;
  UPDATE moviqro_privado.gps_colaborativo_configuracion
     SET habilitada = false
   WHERE unica;
  UPDATE moviqro_privado.gps_colaboracion_consentimientos
     SET activo = false, actualizado_en = pg_catalog.now(), expira_en = pg_catalog.now()
   WHERE activo;
END
$preflight$;

DROP FUNCTION IF EXISTS public.gps_colaboracion_desactivar_emergencia();
DROP FUNCTION IF EXISTS public.gps_colaboracion_purgar();
DROP FUNCTION IF EXISTS public.gps_colaboracion_guardar_eta_evaluacion(jsonb);
DROP FUNCTION IF EXISTS public.gps_colaboracion_guardar_evaluacion(jsonb);
DROP FUNCTION IF EXISTS public.gps_colaboracion_worker_lote(integer);
DROP FUNCTION IF EXISTS public.gps_recibir_colaboracion(jsonb);
DROP FUNCTION IF EXISTS public.gps_colaboracion_consentimiento(boolean);

DROP FUNCTION IF EXISTS moviqro_privado._gps_desactivar_emergencia_impl();
DROP FUNCTION IF EXISTS moviqro_privado._gps_purgar_impl();
DROP FUNCTION IF EXISTS moviqro_privado._gps_guardar_eta_evaluacion_impl(jsonb);
DROP FUNCTION IF EXISTS moviqro_privado._gps_guardar_evaluacion_impl(jsonb);
DROP FUNCTION IF EXISTS moviqro_privado._gps_worker_lote_impl(integer);
DROP FUNCTION IF EXISTS moviqro_privado._gps_recibir_colaboracion_impl(jsonb);
DROP FUNCTION IF EXISTS moviqro_privado._gps_colaboracion_consentimiento_impl(boolean);

DROP TABLE IF EXISTS moviqro_privado.gps_eta_colaborativo_evaluacion;
DROP TABLE IF EXISTS moviqro_privado.gps_posiciones_consolidadas_evaluacion;
DROP TABLE IF EXISTS moviqro_privado.gps_observaciones_secundarias;
DROP TABLE IF EXISTS moviqro_privado.gps_colaboracion_consentimientos;
DROP TABLE IF EXISTS moviqro_privado.gps_colaborativo_configuracion;

-- Intencionalmente no se revocan ni se conceden permisos en estimaciones_eta,
-- su secuencia, coordenadas_log, unidades o funciones del GPS principal.
COMMIT;
