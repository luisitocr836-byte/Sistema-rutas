import type { Coordenada, ProveedorRuteo, RespuestaRuteo } from './types';

export type FetchLike = (
  url: string,
  init?: { signal?: AbortSignal },
) => Promise<{ ok: boolean; status: number; json(): Promise<unknown> }>;

export interface OpcionesProveedor {
  /** Tiempo máximo de espera por consulta (ms). */
  timeoutMs: number;
  fetchImpl?: FetchLike;
}

const OPCIONES_POR_DEFECTO: OpcionesProveedor = { timeoutMs: 4000 };

async function pedirJson(url: string, opciones: OpcionesProveedor): Promise<unknown> {
  const fetchFn: FetchLike = opciones.fetchImpl ?? ((globalThis as unknown as { fetch: FetchLike }).fetch);
  const controlador = new AbortController();
  const temporizador = setTimeout(() => controlador.abort(), opciones.timeoutMs);
  try {
    const resp = await fetchFn(url, { signal: controlador.signal });
    if (!resp.ok) throw new Error(`El proveedor respondió HTTP ${resp.status}.`);
    return await resp.json();
  } catch (e) {
    if (controlador.signal.aborted) throw new Error(`Tiempo de espera agotado (${opciones.timeoutMs} ms).`);
    throw e;
  } finally {
    clearTimeout(temporizador);
  }
}

function esNumeroPositivoOCero(x: unknown): x is number {
  return typeof x === 'number' && Number.isFinite(x) && x >= 0;
}

/**
 * Proveedor OSRM (Open Source Routing Machine) vía API HTTP /route/v1.
 *
 * ⚠ El servidor público https://router.project-osrm.org es solo de demostración
 * (sin garantías de disponibilidad ni uso intensivo). Para validación real se
 * recomienda una instancia propia. Se configura con OSRM_BASE_URL.
 * OSRM no incorpora tráfico en vivo: su duración es "sin tráfico".
 */
export class ProveedorOsrm implements ProveedorRuteo {
  readonly nombre = 'osrm';
  private readonly baseUrl: string;
  private readonly opciones: OpcionesProveedor;

  constructor(baseUrl: string, opciones: Partial<OpcionesProveedor> = {}) {
    if (!/^https?:\/\//.test(baseUrl)) throw new Error('OSRM_BASE_URL debe iniciar con http:// o https://');
    this.baseUrl = baseUrl.replace(/\/+$/, '');
    this.opciones = { ...OPCIONES_POR_DEFECTO, ...opciones };
  }

  async obtenerRuta(origen: Coordenada, destino: Coordenada): Promise<RespuestaRuteo> {
    // OSRM espera lon,lat (mismo orden que PostGIS).
    const coords = `${origen.longitud},${origen.latitud};${destino.longitud},${destino.latitud}`;
    const url = `${this.baseUrl}/route/v1/driving/${coords}?overview=full&geometries=geojson&alternatives=false&steps=false`;
    const datos = (await pedirJson(url, this.opciones)) as {
      code?: string;
      routes?: {
        distance?: unknown;
        duration?: unknown;
        geometry?: { coordinates?: unknown };
      }[];
    };
    if (datos.code !== 'Ok' || !datos.routes || datos.routes.length === 0) {
      throw new Error(`OSRM no devolvió ruta (code=${String(datos.code)}).`);
    }
    const { distance, duration, geometry } = datos.routes[0];
    if (!esNumeroPositivoOCero(distance) || !esNumeroPositivoOCero(duration)) {
      throw new Error('Respuesta de OSRM con distancia/duración inválidas.');
    }
    const trazado = coordenadasDeGeoJson(geometry?.coordinates);
    if (trazado.length < 2) throw new Error('OSRM no devolvió geometría de ruta.');
    return { distanciaM: distance, duracionS: duration, fuente: 'osrm', trazado };
  }
}

function coordenadasDeGeoJson(valor: unknown): Coordenada[] {
  if (!Array.isArray(valor)) return [];
  return valor.flatMap((punto): Coordenada[] => {
    if (!Array.isArray(punto) ||
        typeof punto[0] !== 'number' ||
        typeof punto[1] !== 'number' ||
        !Number.isFinite(punto[0]) ||
        !Number.isFinite(punto[1])) {
      return [];
    }
    return [{ longitud: punto[0], latitud: punto[1] }];
  });
}

function decodificarPolilinea(codificada: string): Coordenada[] {
  const puntos: Coordenada[] = [];
  let indice = 0;
  let latitud = 0;
  let longitud = 0;

  while (indice < codificada.length) {
    const leerDelta = () => {
      let resultado = 0;
      let desplazamiento = 0;
      let valor: number;
      do {
        if (indice >= codificada.length) throw new Error('Polyline truncada.');
        valor = codificada.charCodeAt(indice++) - 63;
        resultado |= (valor & 0x1f) << desplazamiento;
        desplazamiento += 5;
      } while (valor >= 0x20);
      return (resultado & 1) !== 0 ? ~(resultado >> 1) : resultado >> 1;
    };

    latitud += leerDelta();
    longitud += leerDelta();
    puntos.push({ latitud: latitud / 1e5, longitud: longitud / 1e5 });
  }
  return puntos;
}

/** Google Directions devuelve geometría, a diferencia de Distance Matrix, para validar la ruta. */
export class ProveedorGoogleDirections implements ProveedorRuteo {
  readonly nombre = 'google_directions';
  private readonly opciones: OpcionesProveedor;

  constructor(
    private readonly apiKey: string,
    opciones: Partial<OpcionesProveedor> = {},
  ) {
    if (!apiKey) throw new Error('Falta GOOGLE_MAPS_API_KEY.');
    this.opciones = { ...OPCIONES_POR_DEFECTO, ...opciones };
  }

  async obtenerRuta(origen: Coordenada, destino: Coordenada): Promise<RespuestaRuteo> {
    const params = new URLSearchParams({
      origin: `${origen.latitud},${origen.longitud}`,
      destination: `${destino.latitud},${destino.longitud}`,
      mode: 'driving',
      departure_time: 'now',
      key: this.apiKey,
    });
    const url = `https://maps.googleapis.com/maps/api/directions/json?${params.toString()}`;
    const datos = (await pedirJson(url, this.opciones)) as {
      status?: string;
      routes?: {
        overview_polyline?: { points?: unknown };
        legs?: {
          distance?: { value?: unknown };
          duration?: { value?: unknown };
          duration_in_traffic?: { value?: unknown };
        }[];
      }[];
    };
    const ruta = datos.routes?.[0];
    const tramo = ruta?.legs?.[0];
    if (datos.status !== 'OK' || !ruta || !tramo) {
      throw new Error(`Google Directions sin resultado (status=${String(datos.status)}).`);
    }
    const distancia = tramo.distance?.value;
    const duracion = tramo.duration_in_traffic?.value ?? tramo.duration?.value;
    const codificada = ruta.overview_polyline?.points;
    if (!esNumeroPositivoOCero(distancia) ||
        !esNumeroPositivoOCero(duracion) ||
        typeof codificada !== 'string') {
      throw new Error('Respuesta de Google Directions inválida.');
    }
    const trazado = decodificarPolilinea(codificada);
    if (trazado.length < 2) throw new Error('Google Directions no devolvió geometría suficiente.');
    return {
      distanciaM: distancia,
      duracionS: duracion,
      fuente: 'google_distance_matrix',
      trazado,
    };
  }
}

/**
 * Proveedor Google Maps Distance Matrix (opcional). Requiere clave (GOOGLE_MAPS_API_KEY)
 * y debe ejecutarse del lado servidor (worker), nunca embebido en la app.
 * Usa duration_in_traffic cuando Google la devuelve.
 */
export class ProveedorGoogleDistanceMatrix implements ProveedorRuteo {
  readonly nombre = 'google_distance_matrix';
  private readonly opciones: OpcionesProveedor;

  constructor(
    private readonly apiKey: string,
    opciones: Partial<OpcionesProveedor> = {},
  ) {
    if (!apiKey) throw new Error('Falta GOOGLE_MAPS_API_KEY.');
    this.opciones = { ...OPCIONES_POR_DEFECTO, ...opciones };
  }

  async obtenerRuta(origen: Coordenada, destino: Coordenada): Promise<RespuestaRuteo> {
    const params = new URLSearchParams({
      origins: `${origen.latitud},${origen.longitud}`,
      destinations: `${destino.latitud},${destino.longitud}`,
      mode: 'driving',
      departure_time: 'now',
      key: this.apiKey,
    });
    const url = `https://maps.googleapis.com/maps/api/distancematrix/json?${params.toString()}`;
    const datos = (await pedirJson(url, this.opciones)) as {
      status?: string;
      rows?: {
        elements?: {
          status?: string;
          distance?: { value?: unknown };
          duration?: { value?: unknown };
          duration_in_traffic?: { value?: unknown };
        }[];
      }[];
    };
    const el = datos.rows?.[0]?.elements?.[0];
    if (datos.status !== 'OK' || !el || el.status !== 'OK') {
      throw new Error(`Distance Matrix sin resultado (status=${String(datos.status)}/${String(el?.status)}).`);
    }
    const distancia = el.distance?.value;
    const duracion = el.duration_in_traffic?.value ?? el.duration?.value;
    if (!esNumeroPositivoOCero(distancia) || !esNumeroPositivoOCero(duracion)) {
      throw new Error('Respuesta de Distance Matrix con valores inválidos.');
    }
    return { distanciaM: distancia, duracionS: duracion, fuente: 'google_distance_matrix' };
  }
}
