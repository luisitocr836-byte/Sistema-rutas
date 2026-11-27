-- Desactivación de emergencia no destructiva.
-- Ejecutar solo con acceso administrativo en staging/producción según el runbook.
-- No elimina registros, no toca estimaciones ETA públicas ni modifica GPS principal.
BEGIN;
DO $disable$
BEGIN
  IF to_regclass('moviqro_privado.gps_colaborativo_configuracion') IS NULL
     OR to_regclass('moviqro_privado.gps_colaboracion_consentimientos') IS NULL THEN
    RAISE EXCEPTION 'No está instalada la propuesta 006 V5.2.';
  END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('gps-colab-global-switch', 0)
  );
  UPDATE moviqro_privado.gps_colaborativo_configuracion
     SET habilitada = false
   WHERE unica;
  UPDATE moviqro_privado.gps_colaboracion_consentimientos
     SET activo = false,
         actualizado_en = pg_catalog.now(),
         expira_en = pg_catalog.now()
   WHERE activo;

  IF EXISTS (
    SELECT 1 FROM moviqro_privado.gps_colaborativo_configuracion
    WHERE unica AND habilitada
  ) THEN
    RAISE EXCEPTION 'No se pudo desactivar el interruptor colaborativo.';
  END IF;
  RAISE NOTICE 'Colaboración deshabilitada. El script no contiene DELETE ni modifica estimaciones_eta, coordenadas_log, unidades o triggers GPS.';
END
$disable$;
COMMIT;
