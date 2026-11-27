-- Corrección de ACL independiente de la colaboración GPS.
-- Aplicar primero en staging. No modifica filas ni permisos de service_role.
BEGIN;

DO $preflight$
DECLARE
  v_tabla regclass;
  v_nombre_tabla text;
  v_columna record;
  v_secuencia text;
  v_permiso text;
BEGIN
  IF to_regrole('anon') IS NULL OR to_regrole('authenticated') IS NULL THEN
    RAISE EXCEPTION 'Faltan los roles Supabase cliente.';
  END IF;
  IF NOT has_table_privilege('anon', 'public.rutas', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.rutas', 'SELECT')
     OR NOT has_table_privilege('anon', 'public.paradas', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.paradas', 'SELECT')
     OR NOT has_table_privilege('anon', 'public.estimaciones_eta', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.estimaciones_eta', 'SELECT') THEN
    RAISE EXCEPTION 'No se revocará escritura: faltan permisos de lectura pública requeridos.';
  END IF;

  FOREACH v_tabla IN ARRAY ARRAY[
    'public.rutas'::regclass,
    'public.paradas'::regclass,
    'public.estimaciones_eta'::regclass
  ] LOOP
    SELECT pg_catalog.format('%I.%I', n.nspname, c.relname)
      INTO v_nombre_tabla
      FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
     WHERE c.oid = v_tabla;
    FOREACH v_permiso IN ARRAY ARRAY['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE'] LOOP
      IF has_table_privilege('service_role', v_tabla, v_permiso) THEN
        EXECUTE pg_catalog.format('GRANT %s ON TABLE %s TO service_role', v_permiso, v_nombre_tabla);
      END IF;
    END LOOP;
    EXECUTE pg_catalog.format(
      'REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON TABLE %s FROM PUBLIC, anon, authenticated',
      v_nombre_tabla
    );
    FOR v_columna IN
      SELECT a.attname
      FROM pg_catalog.pg_attribute a
      WHERE a.attrelid = v_tabla AND a.attnum > 0 AND NOT a.attisdropped
    LOOP
      IF NOT has_table_privilege('service_role', v_tabla, 'INSERT')
         AND has_column_privilege('service_role', v_tabla, v_columna.attname, 'INSERT') THEN
        EXECUTE pg_catalog.format(
          'GRANT INSERT (%1$I) ON TABLE %2$s TO service_role',
          v_columna.attname, v_nombre_tabla
        );
      END IF;
      IF NOT has_table_privilege('service_role', v_tabla, 'UPDATE')
         AND has_column_privilege('service_role', v_tabla, v_columna.attname, 'UPDATE') THEN
        EXECUTE pg_catalog.format(
          'GRANT UPDATE (%1$I) ON TABLE %2$s TO service_role',
          v_columna.attname, v_nombre_tabla
        );
      END IF;
      EXECUTE pg_catalog.format(
        'REVOKE INSERT (%1$I), UPDATE (%1$I) ON TABLE %2$s FROM PUBLIC, anon, authenticated',
        v_columna.attname, v_nombre_tabla
      );
    END LOOP;
  END LOOP;

  v_secuencia := pg_catalog.pg_get_serial_sequence('public.estimaciones_eta', 'id_estimacion');
  IF v_secuencia IS NOT NULL THEN
    FOREACH v_permiso IN ARRAY ARRAY['USAGE', 'SELECT', 'UPDATE'] LOOP
      IF has_sequence_privilege('service_role', v_secuencia, v_permiso) THEN
        EXECUTE pg_catalog.format('GRANT %s ON SEQUENCE %s TO service_role', v_permiso, v_secuencia);
      END IF;
    END LOOP;
    EXECUTE pg_catalog.format(
      'REVOKE ALL ON SEQUENCE %s FROM PUBLIC, anon, authenticated',
      v_secuencia
    );
  END IF;

  IF EXISTS (
    SELECT 1
    FROM (VALUES ('anon'), ('authenticated')) AS cliente(rol)
    CROSS JOIN (VALUES
      ('public.rutas'::regclass),
      ('public.paradas'::regclass),
      ('public.estimaciones_eta'::regclass)
    ) AS objetivo(tabla)
    WHERE has_table_privilege(cliente.rol, objetivo.tabla, 'INSERT')
       OR has_table_privilege(cliente.rol, objetivo.tabla, 'UPDATE')
       OR has_table_privilege(cliente.rol, objetivo.tabla, 'DELETE')
       OR has_table_privilege(cliente.rol, objetivo.tabla, 'TRUNCATE')
       OR EXISTS (
         SELECT 1
         FROM pg_catalog.pg_attribute a
         WHERE a.attrelid = objetivo.tabla AND a.attnum > 0 AND NOT a.attisdropped
           AND (
             has_column_privilege(cliente.rol, objetivo.tabla, a.attname, 'INSERT')
             OR has_column_privilege(cliente.rol, objetivo.tabla, a.attname, 'UPDATE')
           )
       )
  ) THEN
    RAISE EXCEPTION 'Persisten permisos de escritura efectivos para roles cliente.';
  END IF;
  IF v_secuencia IS NOT NULL AND (
       has_sequence_privilege('anon', v_secuencia, 'USAGE')
       OR has_sequence_privilege('anon', v_secuencia, 'SELECT')
       OR has_sequence_privilege('anon', v_secuencia, 'UPDATE')
       OR has_sequence_privilege('authenticated', v_secuencia, 'USAGE')
       OR has_sequence_privilege('authenticated', v_secuencia, 'SELECT')
       OR has_sequence_privilege('authenticated', v_secuencia, 'UPDATE')
     ) THEN
    RAISE EXCEPTION 'Persisten permisos efectivos de cliente sobre la secuencia ETA.';
  END IF;

  RAISE NOTICE 'Escritura cliente revocada; lectura pública y grants de service_role no fueron modificados.';
END
$preflight$;

COMMIT;
