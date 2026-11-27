import { distanciaHaversineM, proyectarEnRuta, validarCoordenadas } from './geo';
import { CONFIG_GPS_COLABORATIVO as config } from './configGpsColaborativo';
import type { Coordenada } from './types';

export interface PosicionGpsPrincipal extends Coordenada {
  idLectura: number;
  idUnidad: number;
  idRuta: number;
  timestampMs: number;
  precisionM: number | null;
  velocidadKmh: number | null;
  rumboGrados: number | null;
  precisionRumboGrados: number | null;
}

export interface ObservacionGpsColaborativa extends Coordenada {
  /** UUID de idempotencia creado para esta muestra, no identificador del dispositivo. */
  sampleId: string;
  idObservacion: number;
  /** UUID anónimo de Supabase; solo se usa como clave efímera de agrupación. */
  sessionId: string;
  idUnidad: number;
  idRuta: number;
  idLecturaPrincipal: number;
  timestampMs: number;
  precisionM: number;
  velocidadKmh: number | null;
  rumboGrados: number | null;
  precisionRumboGrados: number | null;
  /** Lectura principal que el servidor utilizó al aceptar esta muestra. */
  principalReferencia: PosicionGpsPrincipal;
}

export interface PosicionConsolidadaGps extends Coordenada {
  timestampMs: number;
  idUnidad: number;
  idRuta: number;
}

export interface ResultadoFusionGps {
  estado: 'principal_solo' | 'fusion_evaluacion' | 'principal_invalido';
  posicion: PosicionConsolidadaGps | null;
  observacionesCompatibles: number;
  pesoPrincipal: number;
  pesoColaborativo: number;
  observacionesUtilizadas: number[];
  lecturasPrincipalesUtilizadas: number[];
  motivo?: string;
}

export interface LoteGpsColaborativo {
  habilitada: boolean;
  principal: PosicionGpsPrincipal | null;
  observaciones: ObservacionGpsColaborativa[];
  anterior: PosicionConsolidadaGps | null;
}

function distanciaRumbos(a: number, b: number): number {
  const delta = Math.abs(((a - b) % 360 + 360) % 360);
  return Math.min(delta, 360 - delta);
}

function rumboEntre(a: Coordenada, b: Coordenada): number {
  const lat1 = a.latitud * Math.PI / 180;
  const lat2 = b.latitud * Math.PI / 180;
  const deltaLongitud = (b.longitud - a.longitud) * Math.PI / 180;
  const y = Math.sin(deltaLongitud) * Math.cos(lat2);
  const x = Math.cos(lat1) * Math.sin(lat2) -
    Math.sin(lat1) * Math.cos(lat2) * Math.cos(deltaLongitud);
  return (Math.atan2(y, x) * 180 / Math.PI + 360) % 360;
}

function velocidadValida(velocidad: number | null): boolean {
  return velocidad === null ||
    (Number.isFinite(velocidad) && velocidad >= 0 && velocidad <= config.velocidadMaximaKmh);
}

function rumboValido(rumbo: number | null, precision: number | null): boolean {
  return (rumbo === null || (Number.isFinite(rumbo) && rumbo >= 0 && rumbo <= 360)) &&
    (precision === null ||
      (Number.isFinite(precision) && precision > 0 && precision <= 180));
}

function compatibleConPrincipal(
  observacion: ObservacionGpsColaborativa,
  principal: PosicionGpsPrincipal,
  ahoraMs: number,
): boolean {
  const coordenadas = validarCoordenadas(observacion.latitud, observacion.longitud);
  const edad = ahoraMs - observacion.timestampMs;
  const referencia = observacion.principalReferencia;
  const edadReferencia = ahoraMs - referencia.timestampMs;
  const diferenciaTemporal = Math.abs(observacion.timestampMs - referencia.timestampMs);

  if (!observacion.sampleId ||
      !Number.isFinite(observacion.timestampMs) ||
      !Number.isFinite(referencia.timestampMs) ||
      !coordenadas.valido ||
      !Number.isFinite(observacion.precisionM) ||
      observacion.precisionM <= 0 ||
      observacion.precisionM > config.precisionMaximaM ||
      !Number.isInteger(observacion.idUnidad) ||
      !Number.isInteger(observacion.idRuta) ||
      observacion.idUnidad !== principal.idUnidad ||
      observacion.idRuta !== principal.idRuta ||
      edad > config.antiguedadMaximaMs ||
      edad < -config.toleranciaTemporalMs ||
      edadReferencia > config.antiguedadMaximaMs ||
      edadReferencia < -config.toleranciaTemporalMs ||
      diferenciaTemporal > config.toleranciaTemporalMs ||
      observacion.idLecturaPrincipal !== referencia.idLectura ||
      !Number.isInteger(referencia.idLectura) ||
      referencia.idLectura <= 0 ||
      !velocidadValida(observacion.velocidadKmh) ||
      !rumboValido(observacion.rumboGrados, observacion.precisionRumboGrados) ||
      observacion.idUnidad !== principal.idUnidad ||
      observacion.idRuta !== principal.idRuta ||
      referencia.idUnidad !== principal.idUnidad ||
      referencia.idRuta !== principal.idRuta ||
      !validarCoordenadas(referencia.latitud, referencia.longitud).valido ||
      referencia.precisionM === null ||
      !Number.isFinite(referencia.precisionM) ||
      referencia.precisionM <= 0 ||
      referencia.precisionM > config.precisionMaximaM ||
      !velocidadValida(referencia.velocidadKmh) ||
      !rumboValido(referencia.rumboGrados, referencia.precisionRumboGrados) ||
      distanciaHaversineM(observacion, referencia) > config.radioMaximoM) {
    return false;
  }

  const velPasajero = observacion.velocidadKmh;
  const velUnidad = referencia.velocidadKmh;
  if (velPasajero === null ||
      velUnidad === null ||
      velPasajero < config.umbralUnidadEnMovimientoKmh ||
      velUnidad < config.umbralUnidadEnMovimientoKmh ||
      observacion.rumboGrados === null ||
      observacion.precisionRumboGrados === null ||
      observacion.precisionRumboGrados > config.precisionRumboMaximaGrados ||
      referencia.rumboGrados === null ||
      referencia.precisionRumboGrados === null ||
      referencia.precisionRumboGrados > config.precisionRumboMaximaGrados) {
    return false;
  }
  if (velPasajero !== null && velUnidad !== null) {
    if (velUnidad >= config.umbralUnidadEnMovimientoKmh &&
        velPasajero <= config.umbralPasajeroDetenidoKmh) {
      return false;
    }
    if (Math.abs(velPasajero - velUnidad) > config.diferenciaMaximaVelocidadKmh) {
      return false;
    }
  }

  const rumboConfiable =
    observacion.rumboGrados !== null &&
    observacion.precisionRumboGrados !== null &&
    observacion.precisionRumboGrados <= config.precisionRumboMaximaGrados &&
    observacion.velocidadKmh !== null &&
    observacion.velocidadKmh >= config.umbralUnidadEnMovimientoKmh &&
    referencia.rumboGrados !== null &&
    referencia.precisionRumboGrados !== null &&
    referencia.precisionRumboGrados <= config.precisionRumboMaximaGrados &&
    referencia.velocidadKmh !== null &&
    referencia.velocidadKmh >= config.umbralUnidadEnMovimientoKmh;

  if (rumboConfiable &&
      distanciaRumbos(observacion.rumboGrados!, referencia.rumboGrados!) >
          config.diferenciaMaximaRumboGrados) {
    return false;
  }
  return true;
}

function lecturasConsecutivasCompatibles(
  anterior: ObservacionGpsColaborativa,
  actual: ObservacionGpsColaborativa,
): boolean {
  const deltaMs = actual.timestampMs - anterior.timestampMs;
  if (deltaMs <= 0 ||
      deltaMs > config.intervaloMs + config.toleranciaTemporalMs ||
      actual.idUnidad !== anterior.idUnidad) {
    return false;
  }
  const distanciaMaxima =
      config.velocidadMaximaKmh / 3.6 * (deltaMs / 1000) +
      anterior.precisionM +
      actual.precisionM;
  if (distanciaHaversineM(anterior, actual) > distanciaMaxima) return false;

  if (actual.velocidadKmh !== null &&
      anterior.velocidadKmh !== null &&
      Math.abs(actual.velocidadKmh - anterior.velocidadKmh) >
          config.diferenciaMaximaVelocidadKmh) {
    return false;
  }
  const rumbosConfiables =
      actual.rumboGrados !== null &&
      actual.precisionRumboGrados !== null &&
      actual.precisionRumboGrados <= config.precisionRumboMaximaGrados &&
      anterior.rumboGrados !== null &&
      anterior.precisionRumboGrados !== null &&
      anterior.precisionRumboGrados <= config.precisionRumboMaximaGrados &&
      actual.velocidadKmh !== null &&
      anterior.velocidadKmh !== null &&
      actual.velocidadKmh >= config.umbralUnidadEnMovimientoKmh &&
      anterior.velocidadKmh >= config.umbralUnidadEnMovimientoKmh;
  return !rumbosConfiables ||
      distanciaRumbos(actual.rumboGrados!, anterior.rumboGrados!) <=
          config.diferenciaMaximaRumboGrados;
}

function desplazamientoConjunto(
  muestras: ObservacionGpsColaborativa[],
): boolean {
  if (muestras.length < config.observacionesConsecutivasMinimas) return false;
  const ultimas = muestras.slice(-config.observacionesConsecutivasMinimas);
  const idsMuestra = new Set(ultimas.map((m) => m.sampleId));
  const tiempos = new Set(ultimas.map((m) => m.timestampMs));
  const idsLectura = new Set(ultimas.map((m) => m.idLecturaPrincipal));
  if (idsMuestra.size !== ultimas.length ||
      tiempos.size !== ultimas.length ||
      idsLectura.size !== ultimas.length) return false;

  for (let i = 1; i < ultimas.length; i++) {
    const previa = ultimas[i - 1];
    const actual = ultimas[i];
    const dt = (actual.timestampMs - previa.timestampMs) / 1000;
    const desplazamientoSecundario = distanciaHaversineM(previa, actual);
    const desplazamientoPrincipal = distanciaHaversineM(
      previa.principalReferencia,
      actual.principalReferencia,
    );
    const movimientoMinimo = Math.max(
      3,
      (previa.precisionM + actual.precisionM) / 2,
      ((previa.principalReferencia.precisionM ?? 0) +
        (actual.principalReferencia.precisionM ?? 0)) / 2,
    );
    if (desplazamientoSecundario < movimientoMinimo ||
        desplazamientoPrincipal < movimientoMinimo) return false;
    if (distanciaRumbos(
          rumboEntre(previa, actual),
          rumboEntre(previa.principalReferencia, actual.principalReferencia),
        ) > config.diferenciaMaximaRumboGrados ||
        distanciaRumbos(
          actual.rumboGrados!,
          rumboEntre(previa, actual),
        ) > config.diferenciaMaximaRumboGrados ||
        distanciaRumbos(
          actual.principalReferencia.rumboGrados!,
          rumboEntre(previa.principalReferencia, actual.principalReferencia),
        ) > config.diferenciaMaximaRumboGrados) return false;

    const toleranciaDesplazamiento = Math.max(
      10,
      previa.precisionM + actual.precisionM +
        (previa.principalReferencia.precisionM ?? 0) +
        (actual.principalReferencia.precisionM ?? 0),
      config.diferenciaMaximaVelocidadKmh / 3.6 * dt,
    );
    if (Math.abs(desplazamientoSecundario - desplazamientoPrincipal) >
        toleranciaDesplazamiento) return false;
  }
  return true;
}

function validarPrincipal(principal: PosicionGpsPrincipal, ahoraMs: number): boolean {
  const edad = ahoraMs - principal.timestampMs;
  return Number.isInteger(principal.idLectura) &&
      principal.idLectura > 0 &&
      Number.isInteger(principal.idUnidad) &&
      principal.idUnidad > 0 &&
      Number.isInteger(principal.idRuta) &&
      principal.idRuta > 0 &&
      validarCoordenadas(principal.latitud, principal.longitud).valido &&
      principal.precisionM !== null &&
      Number.isFinite(principal.precisionM) &&
      principal.precisionM > 0 &&
      principal.precisionM <= config.precisionMaximaM &&
      edad <= config.antiguedadMaximaMs &&
      edad >= -config.toleranciaTemporalMs &&
      Number.isFinite(principal.timestampMs) &&
      velocidadValida(principal.velocidadKmh) &&
      rumboValido(principal.rumboGrados, principal.precisionRumboGrados);
}

function sinFusion(
  principal: PosicionGpsPrincipal,
  motivo: string,
  observacionesCompatibles = 0,
): ResultadoFusionGps {
  return {
    estado: 'principal_solo',
    posicion: {
      idUnidad: principal.idUnidad,
      idRuta: principal.idRuta,
      latitud: principal.latitud,
      longitud: principal.longitud,
      timestampMs: principal.timestampMs,
    },
    observacionesCompatibles,
    pesoPrincipal: 1,
    pesoColaborativo: 0,
    observacionesUtilizadas: [],
    lecturasPrincipalesUtilizadas: [principal.idLectura],
    motivo,
  };
}

/**
 * Consolida observaciones solo para evaluación. Nunca modifica la posición principal.
 * Cada colaborador aporta como máximo un punto tras tres muestras consecutivas compatibles;
 * su peso total se limita al 25 %, distribuido por precisión horizontal.
 */
export function fusionarGpsColaborativo(input: {
  principal: PosicionGpsPrincipal;
  observaciones: ObservacionGpsColaborativa[];
  ahoraMs: number;
  trazado: Coordenada[];
  anterior?: PosicionConsolidadaGps | null;
}): ResultadoFusionGps {
  const { principal, observaciones, ahoraMs, trazado, anterior } = input;
  if (!validarPrincipal(principal, ahoraMs)) {
    return {
      estado: 'principal_invalido',
      posicion: null,
      observacionesCompatibles: 0,
      pesoPrincipal: 1,
      pesoColaborativo: 0,
      observacionesUtilizadas: [],
      lecturasPrincipalesUtilizadas: [],
      motivo: 'La lectura principal no está vigente o no cumple calidad mínima.',
    };
  }

  if (trazado.length < 2) {
    return sinFusion(principal, 'No hay trazado suficiente para limitar el desplazamiento.');
  }

  const vistos = new Set<string>();
  const porSesion = new Map<string, ObservacionGpsColaborativa[]>();
  for (const observacion of observaciones) {
    if (vistos.has(observacion.sampleId)) continue;
    vistos.add(observacion.sampleId);
    if (!observacion.sessionId ||
        !compatibleConPrincipal(observacion, observacion.principalReferencia, ahoraMs)) {
      continue;
    }
    const grupo = porSesion.get(observacion.sessionId) ?? [];
    grupo.push(observacion);
    porSesion.set(observacion.sessionId, grupo);
  }

  const contribuyentes: ObservacionGpsColaborativa[] = [];
  const muestrasUtilizadas: ObservacionGpsColaborativa[] = [];

  for (const grupo of porSesion.values()) {
    grupo.sort((a, b) => a.timestampMs - b.timestampMs);
    let racha: ObservacionGpsColaborativa[] = [];
    for (const observacion of grupo) {
      const previa = racha[racha.length - 1];
      const progresoPrevio = previa
        ? proyectarEnRuta(trazado, previa).distanciaAlolargoM
        : null;
      const progresoActual = proyectarEnRuta(trazado, observacion).distanciaAlolargoM;
      if (previa &&
          (!lecturasConsecutivasCompatibles(previa, observacion) ||
            progresoActual < progresoPrevio! - config.retrocesoMaximoM ||
            proyectarEnRuta(trazado, observacion).distanciaALineaM >
              config.desviacionMaximaTrazadoM ||
            proyectarEnRuta(trazado, observacion.principalReferencia).distanciaALineaM >
              config.desviacionMaximaTrazadoM)) {
        racha = [];
      }
      if (proyectarEnRuta(trazado, observacion).distanciaALineaM >
            config.desviacionMaximaTrazadoM ||
          proyectarEnRuta(trazado, observacion.principalReferencia).distanciaALineaM >
            config.desviacionMaximaTrazadoM) {
        racha = [];
        continue;
      }
      racha.push(observacion);
    }
    if (racha.length < config.observacionesConsecutivasMinimas) continue;

    const ultima = racha[racha.length - 1];
    if (Math.abs(ultima.timestampMs - principal.timestampMs) >
            config.toleranciaTemporalMs ||
        distanciaHaversineM(ultima, principal) > config.radioMaximoM ||
        !compatibleConPrincipal(ultima, principal, ahoraMs) ||
        !desplazamientoConjunto(racha)) {
      continue;
    }
    contribuyentes.push(ultima);
    muestrasUtilizadas.push(...racha.slice(-config.observacionesConsecutivasMinimas));
  }

  if (contribuyentes.length === 0) {
    return sinFusion(principal, 'No hay tres lecturas consecutivas compatibles.');
  }

  const pesos = contribuyentes.map((o) => 1 / Math.max(1, o.precisionM) ** 2);
  const sumaPesos = pesos.reduce((suma, peso) => suma + peso, 0);
  const secundaria = contribuyentes.reduce(
    (suma, o, i) => ({
      latitud: suma.latitud + o.latitud * pesos[i] / sumaPesos,
      longitud: suma.longitud + o.longitud * pesos[i] / sumaPesos,
    }),
    { latitud: 0, longitud: 0 },
  );
  const pesoSecundario = config.pesoColaborativoMaximo;
  const pesoPrincipal = config.pesoPrincipal;
  const fusionada: PosicionConsolidadaGps = {
    idUnidad: principal.idUnidad,
    idRuta: principal.idRuta,
    timestampMs: principal.timestampMs,
    latitud: principal.latitud * pesoPrincipal + secundaria.latitud * pesoSecundario,
    longitud: principal.longitud * pesoPrincipal + secundaria.longitud * pesoSecundario,
  };

  const progresoPrincipal = proyectarEnRuta(trazado, principal).distanciaAlolargoM;
  const progresoFusionado = proyectarEnRuta(trazado, fusionada).distanciaAlolargoM;
  if (progresoFusionado < progresoPrincipal - config.retrocesoMaximoM) {
    return sinFusion(principal, 'La fusión retrocede sobre el trazado.', contribuyentes.length);
  }

  if (anterior) {
    const deltaMs = principal.timestampMs - anterior.timestampMs;
    if (anterior.idUnidad !== principal.idUnidad ||
        anterior.idRuta !== principal.idRuta ||
        !validarCoordenadas(anterior.latitud, anterior.longitud).valido ||
        !Number.isFinite(anterior.timestampMs) ||
        deltaMs <= 0 ||
        deltaMs > config.antiguedadMaximaMs ||
        progresoFusionado < proyectarEnRuta(trazado, anterior).distanciaAlolargoM -
            config.retrocesoMaximoM) {
      return sinFusion(principal, 'La fusión no es monótona en el tiempo.', contribuyentes.length);
    }
    const distanciaMaxima =
        config.velocidadMaximaKmh / 3.6 * (deltaMs / 1000) +
        (principal.precisionM ?? 0) +
        Math.max(...contribuyentes.map((o) => o.precisionM));
    if (distanciaHaversineM(anterior, fusionada) > distanciaMaxima) {
      return sinFusion(principal, 'El desplazamiento consolidado es físicamente incompatible.', contribuyentes.length);
    }
  }

  return {
    estado: 'fusion_evaluacion',
    posicion: fusionada,
    observacionesCompatibles: contribuyentes.length,
    pesoPrincipal,
    pesoColaborativo: pesoSecundario,
    observacionesUtilizadas: muestrasUtilizadas.map((o) => o.idObservacion),
    lecturasPrincipalesUtilizadas: [
      principal.idLectura,
      ...muestrasUtilizadas.map((o) => o.idLecturaPrincipal),
    ],
  };
}
