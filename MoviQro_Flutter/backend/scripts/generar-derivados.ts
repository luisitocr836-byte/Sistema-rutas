
/**
 * MoviQro - Generador de datos cartográficos.
 *
 * Procesa los archivos datos-espaciales/ruta_*.geojson
 * y genera el archivo SQL de rutas y paradas para Supabase.
 *
 * Únicamente admite información cartográfica real.
 *
 * Archivo generado:
 * backend-sql/seeds/001_rutas_y_paradas.sql
 *
 * Uso: npm run datos:generar
 */

import {
  readdirSync,
  readFileSync,
  writeFileSync,
} from 'node:fs';

import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

import {
  parsearRutaGeoJson,
  trazadoAWkt,
  type RutaImportada,
} from '../core/geojson';

const raiz = resolve(
  dirname(fileURLToPath(import.meta.url)),
  '..',
  '..',
);

const dirDatos = join(raiz, 'datos-espaciales');

type ArchivoRuta = {
  archivo: string;
  ruta: RutaImportada;
};

/**
 * Escapa cadenas para su utilización en SQL.
 */
const sq = (s: string | null) =>
  s === null
    ? 'null'
    : `'${s.replace(/'/g, "''")}'`;

/**
 * Carga y valida los archivos cartográficos.
 */
function cargarRutas(): ArchivoRuta[] {
  const archivos = readdirSync(dirDatos)
    .filter((f) => /^ruta_.*\.geojson$/.test(f))
    .sort();

  if (archivos.length === 0) {
    throw new Error(
      `No hay archivos ruta_*.geojson en ${dirDatos}`,
    );
  }

  return archivos.map((archivo) => {
    try {
      const contenido = readFileSync(
        join(dirDatos, archivo),
        'utf8',
      );

      const ruta = parsearRutaGeoJson(
        JSON.parse(contenido),
      );

      if (ruta.fuenteDatos === 'demostracion') {
        throw new Error(
          'El archivo contiene datos demostrativos. ' +
          'Se requiere información cartográfica real.',
        );
      }

      if (ruta.trazado.length < 2) {
        throw new Error(
          'El trazado no contiene suficientes coordenadas.',
        );
      }

      return { archivo, ruta };

    } catch (e) {
      throw new Error(
        `${archivo}: ${
          e instanceof Error ? e.message : String(e)
        }`,
      );
    }
  });
}

/**
 * Genera SQL compatible con las tablas existentes
 * de rutas y paradas en Supabase.
 *
 * Actualiza exclusivamente rutas previamente registradas.
 * No asigna identificadores artificiales.
 */
function generarSeedSql(rutas: ArchivoRuta[]): string {
  const out: string[] = [];

  out.push('-- ============================================');
  out.push('-- MoviQro - Actualización cartográfica');
  out.push('-- Datos procedentes de archivos GeoJSON.');
  out.push('-- Generado automáticamente.');
  out.push('-- Coordenadas: longitud, latitud. SRID 4326.');
  out.push('-- ============================================');

  out.push('BEGIN;');
  out.push('SET LOCAL search_path = public, extensions;');
  out.push('');

  // Evita modificaciones concurrentes durante la carga.
  out.push(
    'LOCK TABLE public.rutas, public.paradas ' +
    'IN SHARE ROW EXCLUSIVE MODE;',
  );

  for (const { archivo, ruta } of rutas) {
    out.push(`-- Archivo: ${archivo}`);
    out.push('');

    // Verifica que la ruta exista en Supabase.
    out.push(`
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.rutas
    WHERE numero_ruta = ${sq(ruta.numeroRuta)}
  ) THEN
    RAISE EXCEPTION
      'La ruta no está registrada en Supabase';
  END IF;
END;
$$;
`);

    // Actualiza la información de la ruta existente.
    out.push(`
UPDATE public.rutas
SET
  nombre = ${sq(ruta.nombre)},
  origen = ${sq(ruta.origen)},
  destino = ${sq(ruta.destino)},
  color_hex = ${sq(ruta.colorHex)},
  horario_inicio = ${sq(ruta.horarioInicio)},
  horario_fin = ${sq(ruta.horarioFin)},
  frecuencia_promedio_min =
    ${ruta.frecuenciaPromedioMin ?? 'null'},
  trazado = ST_GeomFromText(
    ${sq(trazadoAWkt(ruta.trazado))},
    4326
  ),
  actualizado_en = now()
WHERE numero_ruta = ${sq(ruta.numeroRuta)};
`);

    // Calcula la distancia real del trazado almacenado.
    out.push(`
UPDATE public.rutas
SET distancia_km = ROUND(
  (ST_Length(trazado::geography) / 1000.0)::numeric,
  3
)
WHERE numero_ruta = ${sq(ruta.numeroRuta)};
`);

    for (const p of ruta.paradas) {
      if (
        !Number.isFinite(p.latitud) ||
        !Number.isFinite(p.longitud) ||
        Math.abs(p.latitud) > 90 ||
        Math.abs(p.longitud) > 180 ||
        !Number.isInteger(p.ordenSecuencia)
      ) {
        throw new Error(
          `Parada inválida en ${archivo}: ${p.nombre}`,
        );
      }

      // Actualiza la parada si ya existe.
      out.push(`
UPDATE public.paradas AS p
SET
  nombre = ${sq(p.nombre)},
  referencia_vial = ${sq(p.referenciaVial)},
  es_nodo_transferencia = ${p.esNodoTransferencia},
  ubicacion = ST_SetSRID(
    ST_MakePoint(${p.longitud}, ${p.latitud}),
    4326
  )
FROM public.rutas AS r
WHERE p.id_ruta = r.id_ruta
  AND r.numero_ruta = ${sq(ruta.numeroRuta)}
  AND p.orden_secuencia = ${p.ordenSecuencia};
`);

      // Registra la parada únicamente si no existe.
      out.push(`
INSERT INTO public.paradas (
  id_ruta,
  nombre,
  referencia_vial,
  orden_secuencia,
  es_nodo_transferencia,
  ubicacion
)
SELECT
  r.id_ruta,
  ${sq(p.nombre)},
  ${sq(p.referenciaVial)},
  ${p.ordenSecuencia},
  ${p.esNodoTransferencia},
  ST_SetSRID(
    ST_MakePoint(${p.longitud}, ${p.latitud}),
    4326
  )
FROM public.rutas AS r
WHERE r.numero_ruta = ${sq(ruta.numeroRuta)}
AND NOT EXISTS (
  SELECT 1
  FROM public.paradas AS p
  WHERE p.id_ruta = r.id_ruta
    AND p.orden_secuencia = ${p.ordenSecuencia}
);
`);
    }

    out.push('');
  }

  out.push('COMMIT;');

  return out.join('\n');
}

/**
 * Ejecución del generador cartográfico.
 */
const rutas = cargarRutas();

const archivoSalida = join(
  raiz,
  'backend-sql',
  'seeds',
  '001_rutas_y_paradas.sql',
);

writeFileSync(
  archivoSalida,
  generarSeedSql(rutas),
  'utf8',
);

console.log('========================================');
console.log('MoviQro - Generación cartográfica');
console.log('========================================');
console.log(`Rutas procesadas: ${rutas.length}`);
console.log(
  `Rutas: ${rutas.map((r) => r.ruta.numeroRuta).join(', ')}`,
);
console.log(`Archivo generado: ${archivoSalida}`);
console.log('Proceso finalizado correctamente.');
