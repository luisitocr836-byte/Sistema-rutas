import {
  distanciaHaversineM,
  proyectarEnRuta,
  validarCoordenadas,
} from './geo';
import {
  seleccionarParadaObjetivo,
  seleccionarSiguienteParada,
} from './siguienteParada';
import {
  CONFIG_VELOCIDAD_POR_DEFECTO,
  clasificarCondicionTrafico,
  esRegistroAntiguo,
  estaDetenida,
  suavizarVelocidadKmh,
  velocidadEsConfiable,
  type ConfigVelocidad,
} from './velocidad';
import type { CondicionTrafico, Coordenada, FuenteCalculo, LecturaGps, Parada, ProveedorRuteo } from './types';

export interface ConfigEta {
  velocidad: ConfigVelocidad;
  /**
   * Peso (0..1) de la duración vial del proveedor frente a la duración basada en la
   * velocidad del vehículo cuando ambas existen. 1 = solo proveedor.
   * VALOR INICIAL SIN CALIBRAR: debe ajustarse con el MAE de la validación de campo.
   */
  pesoProveedor: number;
  /** Velocidad de referencia (km/h) para clasificar la condición de tráfico. */
  velocidadReferenciaKmh: number;
  /** Margen en metros para considerar que la unidad llegó a la parada. */
  radioLlegadaM: number;
}

export const CONFIG_ETA_POR_DEFECTO: ConfigEta = {
  velocidad: CONFIG_VELOCIDAD_POR_DEFECTO,
  pesoProveedor: 0.6,
  velocidadReferenciaKmh: 30,
  radioLlegadaM: 40,
};

export type EstadoEta =
  | 'ok'
  | 'sin_datos_gps'
  | 'coordenada_invalida'
  | 'registro_antiguo'
  | 'sin_ruta'
  | 'sin_parada_pendiente';

export interface EntradaEta {
  /** Lecturas recientes de la unidad en orden cronológico ascendente (la última es la más reciente). */
  lecturas: LecturaGps[];
  trazado: Coordenada[];
  paradas: Parada[];
  proveedor: ProveedorRuteo | null;
  ahoraMs: number;
  idParadaObjetivo?: number;
  config?: ConfigEta;
}

export interface ResultadoEta {
  estado: EstadoEta;
  mensaje: string;
  /** Presentes solo cuando estado === 'ok'. */
  paradaObjetivo?: Parada;
  etaMin?: number;
  distanciaRestanteM?: number;
  velocidadSuavizadaKmh?: number | null;
  condicionTrafico?: CondicionTrafico;
  fuenteCalculo?: FuenteCalculo;
  unidadDetenida?: boolean;
  /** true si la lectura base fue simulada (se debe etiquetar "Demostración"). */
  esSimulado?: boolean;
  /** Avisos no fatales (p. ej. falló el proveedor y se usó el respaldo). */
  advertencias: string[];
  latenciaCalculoMs?: number;
}

const segundosAMin = (s: number) => s / 60;

function proveedorCompatibleConTrazado(
  trazadoAsignado: Coordenada[],
  trazadoProveedor: Coordenada[] | undefined,
  origen: Coordenada,
  destino: Coordenada,
): boolean {
  if (!trazadoProveedor ||
      trazadoProveedor.length < 2 ||
      trazadoAsignado.length < 2) {
    return false;
  }
  if (distanciaHaversineM(trazadoProveedor[0], origen) > 50 ||
      distanciaHaversineM(trazadoProveedor[trazadoProveedor.length - 1], destino) > 50) {
    return false;
  }

  let progresoAnterior = -Infinity;
  for (const punto of trazadoProveedor) {
    if (!validarCoordenadas(punto.latitud, punto.longitud).valido) return false;
    const proyeccion = proyectarEnRuta(trazadoAsignado, punto);
    if (proyeccion.distanciaALineaM > 40 ||
        proyeccion.distanciaAlolargoM < progresoAnterior - 25) {
      return false;
    }
    progresoAnterior = proyeccion.distanciaAlolargoM;
  }
  return true;
}

/**
 * Motor de estimación ETA (Objetivo específico 4, Etapa 4).
 *
 * 1. Toma la última coordenada válida de la unidad.
 * 2. Descarta registros antiguos o inválidos (no inventa un ETA).
 * 3. Determina la siguiente parada relevante sobre el trazado de la ruta asignada.
 * 4. Consulta distancia y duración vial al proveedor (OSRM / Google). Si falla, usa un
 *    respaldo basado en la distancia por el trazado de la ruta.
 * 5. Combina la duración vial con la velocidad suavizada del vehículo cuando ésta es
 *    confiable y la unidad está en movimiento. Si está detenida, usa solo la duración vial
 *    (no se divide entre una velocidad ≈ 0).
 *
 * No genera valores aleatorios. Si no hay datos suficientes devuelve un estado explícito.
 */
export async function calcularEta(entrada: EntradaEta): Promise<ResultadoEta> {
  const t0 = Date.now();
  const config = entrada.config ?? CONFIG_ETA_POR_DEFECTO;
  const advertencias: string[] = [];

  const ultima = entrada.lecturas.length > 0 ? entrada.lecturas[entrada.lecturas.length - 1] : undefined;
  if (!ultima || ultima.origen !== 'real') {
    return { estado: 'sin_datos_gps', mensaje: 'Aún no hay posiciones GPS de esta unidad.', advertencias };
  }
  const valid = validarCoordenadas(ultima.latitud, ultima.longitud);
  if (!valid.valido) {
    return { estado: 'coordenada_invalida', mensaje: valid.motivo ?? 'Coordenada inválida.', advertencias };
  }
  if (esRegistroAntiguo(ultima, entrada.ahoraMs, config.velocidad)) {
    const seg = Math.round((entrada.ahoraMs - ultima.timestampMs) / 1000);
    return {
      estado: 'registro_antiguo',
      mensaje: seg < 0
        ? 'La última posición está fuera de tolerancia temporal futura.'
        : `La última posición tiene ${seg} s de antigüedad; no se calcula ETA con datos viejos.`,
      advertencias,
    };
  }
  if (entrada.trazado.length < 2) {
    return { estado: 'sin_ruta', mensaje: 'La ruta asignada no tiene trazado disponible.', advertencias };
  }

  const siguiente = entrada.idParadaObjetivo === undefined
    ? seleccionarSiguienteParada(entrada.trazado, entrada.paradas, ultima)
    : seleccionarParadaObjetivo(
        entrada.trazado,
        entrada.paradas,
        ultima,
        entrada.idParadaObjetivo,
      );
  if (!siguiente) {
    return {
      estado: 'sin_parada_pendiente',
      mensaje: entrada.idParadaObjetivo === undefined
        ? 'No hay paradas pendientes (la unidad ya rebasó la última parada o no hay paradas).'
        : 'La parada seleccionada ya fue rebasada o no pertenece a esta ruta.',
      advertencias,
    };
  }

  const lecturasValidas = entrada.lecturas.filter((l) =>
    l.origen === 'real' &&
    validarCoordenadas(l.latitud, l.longitud).valido &&
    !esRegistroAntiguo(l, entrada.ahoraMs, config.velocidad) &&
    l.precisionM !== null &&
    Number.isFinite(l.precisionM) &&
    l.precisionM > 0 &&
    l.precisionM <= config.velocidad.precisionMaximaM);
  const velocidadSuavizada = suavizarVelocidadKmh(lecturasValidas, config.velocidad);
  const detenida = estaDetenida(velocidadSuavizada, config.velocidad);
  const velConfiable = velocidadEsConfiable(ultima, config.velocidad) && velocidadSuavizada !== null;

  const distanciaM = siguiente.distanciaPorRutaM;
  let duracionVialMin: number | null = null;
  let fuente: FuenteCalculo = 'respaldo_ruta';

  if (entrada.proveedor) {
    try {
      const r = await entrada.proveedor.obtenerRuta(ultima, siguiente.parada);
      if (!Number.isFinite(r.duracionS) || r.duracionS < 0 ||
          !Number.isFinite(r.distanciaM) || r.distanciaM < 0) {
        throw new Error('El proveedor devolvió distancia o duración inválida.');
      }
      if (proveedorCompatibleConTrazado(
        entrada.trazado,
        r.trazado,
        ultima,
        siguiente.parada,
      )) {
        duracionVialMin = segundosAMin(r.duracionS);
        fuente = r.fuente;
      } else {
        advertencias.push(
          'El proveedor no devolvió una ruta compatible con el recorrido establecido; se usa el respaldo por trazado.',
        );
      }
    } catch (e) {
      const motivo = e instanceof Error ? e.message : String(e);
      advertencias.push(`Proveedor de ruteo no disponible (${motivo}); se usó el respaldo por trazado.`);
    }

  } else {
    advertencias.push('No hay proveedor de ruteo configurado; se usó el respaldo por trazado.');
  }

  let etaMin: number;
  const velParaTiempo = velocidadSuavizada !== null && velocidadSuavizada >= config.velocidad.umbralDetenidaKmh
    ? velocidadSuavizada
    : null;

  if (duracionVialMin !== null) {
    if (velConfiable && !detenida && velParaTiempo !== null) {
      const duracionVehiculoMin = distanciaM / 1000 / velParaTiempo * 60;
      etaMin = config.pesoProveedor * duracionVialMin + (1 - config.pesoProveedor) * duracionVehiculoMin;
    } else {
      etaMin = duracionVialMin;
      if (detenida) advertencias.push('La unidad está detenida; el ETA usa solo la duración vial y puede subestimar la espera.');
    }
  } else {
    // Respaldo: distancia por trazado ÷ velocidad (del vehículo si es confiable; si no, supuesto configurable).
    let velKmh: number;
    if (velConfiable && velParaTiempo !== null) {
      velKmh = velParaTiempo;
    } else {
      return { estado: 'sin_datos_gps', mensaje: 'Tiempo de llegada no disponible: sin velocidad real confiable.', advertencias };
    }
    etaMin = distanciaM / 1000 / velKmh * 60;
  }

  return {
    estado: 'ok',
    mensaje: 'ETA calculado.',
    paradaObjetivo: siguiente.parada,
    etaMin,
    distanciaRestanteM: distanciaM,
    velocidadSuavizadaKmh: velocidadSuavizada,
    condicionTrafico: clasificarCondicionTrafico(velocidadSuavizada, config.velocidadReferenciaKmh),
    fuenteCalculo: fuente,
    unidadDetenida: detenida,
    esSimulado: false,
    advertencias,
    latenciaCalculoMs: Date.now() - t0,
  };
}

/** Calcula una ETA independiente para cada parada que aún no se ha rebasado. */
export async function calcularEtasParadas(
  entrada: Omit<EntradaEta, 'idParadaObjetivo'>,
): Promise<ResultadoEta[]> {
  if (entrada.lecturas.length === 0 || entrada.trazado.length < 2) {
    return [await calcularEta(entrada)];
  }
  const ultima = entrada.lecturas[entrada.lecturas.length - 1];
  if (!validarCoordenadas(ultima.latitud, ultima.longitud).valido) {
    return [await calcularEta(entrada)];
  }

  const progresoUnidad = proyectarEnRuta(entrada.trazado, ultima).distanciaAlolargoM;
  const pendientes = entrada.paradas
    .map((parada) => ({
      parada,
      progreso: proyectarEnRuta(entrada.trazado, parada).distanciaAlolargoM,
    }))
    .filter((dato) => dato.progreso >= progresoUnidad - 25)
    .sort((a, b) => a.parada.ordenSecuencia - b.parada.ordenSecuencia);

  const resultados: ResultadoEta[] = [];
  for (const { parada } of pendientes) {
    resultados.push(await calcularEta({
      ...entrada,
      idParadaObjetivo: parada.idParada,
    }));
  }
  return resultados;
}

/** ¿La unidad está dentro del radio de llegada de la parada? (distancia en línea recta, solo para detectar llegada) */
export function haLlegadoAParada(posicion: Coordenada, parada: Coordenada, radioM: number): boolean {
  return distanciaHaversineM(posicion, parada) <= radioM;
}
