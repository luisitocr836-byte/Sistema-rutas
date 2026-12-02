import { CONFIG_ETA_POR_DEFECTO, CONFIG_DETECCION_TERMINALES, ProveedorGoogleDirections, ProveedorOsrm, type ConfigDeteccionTerminales, type ConfigEta, type ProveedorRuteo } from '../core';
import { ProveedorConCacheYPresupuesto } from './proveedorConPresupuesto';

export interface ConfigWorker {
  supabaseUrl: string;
  supabaseServiceRoleKey: string;
  proveedor: 'osrm' | 'google' | 'none';
  osrmBaseUrl: string;
  googleApiKey: string | null;
  timeoutProveedorMs: number;
  presupuestoGooglePorMinuto: number;
  /** Intervalo mínimo (s) entre cálculos ETA de una misma unidad. */
  intervaloMinimoS: number;
  /** Cuántas lecturas recientes se usan para suavizar la velocidad. */
  lecturasParaSuavizado: number;
  eta: ConfigEta;
  recorrido: ConfigDeteccionTerminales;
}

type Env = Record<string, string | undefined>;

function numero(env: Env, clave: string, porDefecto: number, min: number, max: number): number {
  const bruto = env[clave];
  if (bruto === undefined || bruto.trim() === '') return porDefecto;
  const n = Number(bruto);
  if (!Number.isFinite(n) || n < min || n > max) {
    throw new Error(`${clave} debe ser un número entre ${min} y ${max} (valor recibido: "${bruto}").`);
  }
  return n;
}

/**
 * Lee y valida la configuración del worker desde variables de entorno.
 * No imprime ni devuelve secretos en mensajes de error.
 */
export function cargarConfigWorker(env: Env): ConfigWorker {
  const url = env.SUPABASE_URL?.trim() ?? '';
  const llave = env.SUPABASE_SERVICE_ROLE_KEY?.trim() ?? '';
  if (!/^https?:\/\//.test(url)) throw new Error('Falta SUPABASE_URL (debe iniciar con https://).');
  if (llave === '') throw new Error('Falta SUPABASE_SERVICE_ROLE_KEY (solo para servidor; nunca en la app).');

  const proveedor = (env.ETA_PROVIDER?.trim().toLowerCase() || 'osrm') as ConfigWorker['proveedor'];
  if (!['osrm', 'google', 'none'].includes(proveedor)) {
    throw new Error('ETA_PROVIDER debe ser osrm, google o none.');
  }
  const googleApiKey = env.GOOGLE_MAPS_API_KEY?.trim() || null;
  if (proveedor === 'google' && !googleApiKey) throw new Error('ETA_PROVIDER=google requiere GOOGLE_MAPS_API_KEY.');

  const base = CONFIG_ETA_POR_DEFECTO;
  const radioEntradaM = numero(
    env,
    'RECORRIDO_RADIO_ENTRADA_M',
    CONFIG_DETECCION_TERMINALES.radioEntradaM,
    5,
    200,
  );
  const radioSalidaM = numero(
    env,
    'RECORRIDO_RADIO_SALIDA_M',
    CONFIG_DETECCION_TERMINALES.radioSalidaM,
    10,
    500,
  );
  if (radioSalidaM <= radioEntradaM) {
    throw new Error('RECORRIDO_RADIO_SALIDA_M debe ser mayor que RECORRIDO_RADIO_ENTRADA_M.');
  }
  return {
    supabaseUrl: url,
    supabaseServiceRoleKey: llave,
    proveedor,
    osrmBaseUrl: env.OSRM_BASE_URL?.trim() || 'https://router.project-osrm.org',
    googleApiKey,
    timeoutProveedorMs: numero(env, 'ETA_TIMEOUT_PROVEEDOR_MS', 4000, 500, 30000),
    presupuestoGooglePorMinuto: numero(env, 'GOOGLE_MAPS_PRESUPUESTO_POR_MINUTO', 30, 1, 600),
    intervaloMinimoS: numero(env, 'ETA_INTERVALO_MINIMO_S', 5, 1, 300),
    lecturasParaSuavizado: numero(env, 'ETA_LECTURAS_SUAVIZADO', 8, 1, 50),
    recorrido: {
      ...CONFIG_DETECCION_TERMINALES,
      radioEntradaM,
      radioSalidaM,
      lecturasCompatibles: numero(
        env,
        'RECORRIDO_LECTURAS_COMPATIBLES',
        CONFIG_DETECCION_TERMINALES.lecturasCompatibles,
        2,
        10,
      ),
    },
    eta: {
      ...base,
      pesoProveedor: numero(env, 'ETA_PESO_PROVEEDOR', base.pesoProveedor, 0, 1),
      velocidadReferenciaKmh: numero(env, 'ETA_VELOCIDAD_REFERENCIA_KMH', base.velocidadReferenciaKmh, 5, 120),
      radioLlegadaM: numero(env, 'ETA_RADIO_LLEGADA_M', base.radioLlegadaM, 10, 200),
      velocidad: {
        ...base.velocidad,
        edadMaximaMs: numero(env, 'ETA_EDAD_MAXIMA_S', base.velocidad.edadMaximaMs / 1000, 5, 600) * 1000,
      },
    },
  };
}

export function crearProveedor(cfg: ConfigWorker): ProveedorRuteo | null {
  switch (cfg.proveedor) {
    case 'osrm':
      return new ProveedorOsrm(cfg.osrmBaseUrl, { timeoutMs: cfg.timeoutProveedorMs });
    case 'google':
      return new ProveedorConCacheYPresupuesto(
        new ProveedorGoogleDirections(cfg.googleApiKey as string, { timeoutMs: cfg.timeoutProveedorMs }),
        { cacheMs: 60_000, maxLlamadasPorMinuto: cfg.presupuestoGooglePorMinuto },
      );
    default:
      return null;
  }
}
