import {
  distanciaHaversineM,
  longitudPolilineaM,
  proyectarEnRuta,
  validarCoordenadas,
} from './geo';
import type { Coordenada, LecturaGps, Parada } from './types';

export type SentidoRecorrido = 'ida' | 'vuelta';
export type EstadoRecorrido =
  | 'ida'
  | 'llegada_terminal_destino'
  | 'espera_terminal_destino'
  | 'vuelta'
  | 'llegada_terminal_origen'
  | 'espera_terminal_origen'
  | 'indeterminado';

export interface RecorridoDireccional {
  idRecorrido: string;
  idRuta: number;
  sentido: SentidoRecorrido;
  terminalOrigen: Coordenada;
  terminalDestino: Coordenada;
  trazado: Coordenada[];
  paradas: Parada[];
}

export interface EstadoRecorridoOperativo {
  idUnidad: number;
  idRuta: number;
  idRecorrido: string | null;
  sentido: SentidoRecorrido | null;
  estado: EstadoRecorrido;
  idCiclo: string | null;
  progresoM: number | null;
  ultimaLecturaId: number;
  actualizadoEn: string;
  estadoConfirmado: Exclude<EstadoRecorrido, 'indeterminado'> | null;
  lecturasCompatibles: number;
  lecturasTerminales: number;
  lecturasSalida: number;
}

export interface ConfigDeteccionTerminales {
  radioEntradaM: number;
  radioSalidaM: number;
  lecturasCompatibles: number;
  radioTrazadoM: number;
  toleranciaRumboGrados: number;
  movimientoMinimoM: number;
  edadMaximaLecturaMs: number;
}

export const CONFIG_DETECCION_TERMINALES: ConfigDeteccionTerminales = {
  radioEntradaM: 30,
  radioSalidaM: 50,
  lecturasCompatibles: 3,
  radioTrazadoM: 75,
  toleranciaRumboGrados: 65,
  movimientoMinimoM: 3,
  edadMaximaLecturaMs: 60_000,
};

export interface EntradaActualizacionRecorrido {
  idUnidad: number;
  idRuta: number;
  recorridos: RecorridoDireccional[];
  lecturas: LecturaGps[];
  estadoAnterior: EstadoRecorridoOperativo | null;
  ahoraMs: number;
  nuevoIdCiclo: () => string;
  config?: ConfigDeteccionTerminales;
}

function rumbo(a: Coordenada, b: Coordenada): number {
  const rad = Math.PI / 180;
  const lat1 = a.latitud * rad;
  const lat2 = b.latitud * rad;
  const dLon = (b.longitud - a.longitud) * rad;
  const y = Math.sin(dLon) * Math.cos(lat2);
  const x = Math.cos(lat1) * Math.sin(lat2) -
    Math.sin(lat1) * Math.cos(lat2) * Math.cos(dLon);
  return (Math.atan2(y, x) * 180 / Math.PI + 360) % 360;
}

function diferenciaRumbo(a: number, b: number): number {
  const d = Math.abs(a - b) % 360;
  return Math.min(d, 360 - d);
}

function rumboDelTrazado(recorrido: RecorridoDireccional, punto: Coordenada): number {
  const p = proyectarEnRuta(recorrido.trazado, punto);
  const a = recorrido.trazado[p.indiceSegmento];
  const b = recorrido.trazado[p.indiceSegmento + 1];
  return rumbo(a, b);
}

function valido(
  lectura: LecturaGps,
  ahoraMs: number,
  config: ConfigDeteccionTerminales,
): boolean {
  return lectura.origen === 'real' &&
    validarCoordenadas(lectura.latitud, lectura.longitud).valido &&
    Number.isFinite(lectura.timestampMs) &&
    lectura.timestampMs <= ahoraMs + 5_000 &&
    ahoraMs - lectura.timestampMs <= config.edadMaximaLecturaMs &&
    lectura.precisionM !== null &&
    Number.isFinite(lectura.precisionM) &&
    lectura.precisionM > 0 &&
    lectura.precisionM <= 50;
}

interface Coincidencia {
  recorrido: RecorridoDireccional;
  progresoM: number;
  distanciaM: number;
}

function coincidencias(
  recorridos: RecorridoDireccional[],
  lectura: LecturaGps,
  anterior: LecturaGps | null,
  progresoAnterior: number | null,
  config: ConfigDeteccionTerminales,
): Coincidencia[] {
  const punto = { latitud: lectura.latitud, longitud: lectura.longitud };
  const movimiento = anterior
    ? distanciaHaversineM(anterior, lectura)
    : 0;
  const rumboMovimiento = anterior && movimiento >= config.movimientoMinimoM
    ? rumbo(anterior, lectura)
    : null;

  return recorridos.flatMap((recorrido) => {
    if (recorrido.trazado.length < 2) return [];
    const proyeccion = proyectarEnRuta(recorrido.trazado, punto);
    if (proyeccion.distanciaALineaM > config.radioTrazadoM) return [];
    if (progresoAnterior !== null &&
        progresoAnterior - proyeccion.distanciaAlolargoM > 20) return [];
    if (rumboMovimiento !== null &&
        diferenciaRumbo(rumboMovimiento, rumboDelTrazado(recorrido, punto)) >
          config.toleranciaRumboGrados) return [];
    return [{
      recorrido,
      progresoM: proyeccion.distanciaAlolargoM,
      distanciaM: proyeccion.distanciaALineaM,
    }];
  });
}

function confirmarCandidato(
  recorridos: RecorridoDireccional[],
  lecturas: LecturaGps[],
  config: ConfigDeteccionTerminales,
): Coincidencia | null {
  const recientes = lecturas.slice(-config.lecturasCompatibles);
  if (recientes.length < config.lecturasCompatibles) return null;

  let posibles = recorridos.map((recorrido) => ({
    recorrido,
    progresoM: null as number | null,
    coincidencia: null as Coincidencia | null,
  }));
  let lecturaAnterior: LecturaGps | null = null;
  for (const lectura of recientes) {
    posibles = posibles.flatMap((candidato) => {
      const actual = coincidencias(
        [candidato.recorrido],
        lectura,
        lecturaAnterior,
        candidato.progresoM,
        config,
      )[0];
      return actual
        ? [{ recorrido: candidato.recorrido, progresoM: actual.progresoM, coincidencia: actual }]
        : [];
    });
    lecturaAnterior = lectura;
    if (posibles.length === 0) return null;
  }
  return posibles.length === 1 ? posibles[0].coincidencia : null;
}

function crearEstado(
  anterior: EstadoRecorridoOperativo | null,
  valores: Partial<EstadoRecorridoOperativo> & Pick<EstadoRecorridoOperativo, 'idUnidad' | 'idRuta'>,
  ahoraMs: number,
): EstadoRecorridoOperativo {
  const mismaRuta = anterior?.idRuta === valores.idRuta;
  return {
    idUnidad: valores.idUnidad,
    idRuta: valores.idRuta,
    idRecorrido: valores.idRecorrido === undefined
      ? (mismaRuta ? anterior?.idRecorrido ?? null : null)
      : valores.idRecorrido,
    sentido: valores.sentido === undefined
      ? (mismaRuta ? anterior?.sentido ?? null : null)
      : valores.sentido,
    estado: valores.estado ?? (mismaRuta ? anterior?.estado : null) ?? 'indeterminado',
    idCiclo: valores.idCiclo === undefined
      ? (mismaRuta ? anterior?.idCiclo ?? null : null)
      : valores.idCiclo,
    progresoM: valores.progresoM === undefined
      ? (mismaRuta ? anterior?.progresoM ?? null : null)
      : valores.progresoM,
    ultimaLecturaId: valores.ultimaLecturaId ?? anterior?.ultimaLecturaId ?? 0,
    actualizadoEn: new Date(ahoraMs).toISOString(),
    estadoConfirmado: valores.estadoConfirmado === undefined
      ? (mismaRuta ? anterior?.estadoConfirmado ?? null : null)
      : valores.estadoConfirmado,
    lecturasCompatibles: valores.lecturasCompatibles ?? (mismaRuta ? anterior?.lecturasCompatibles : 0) ?? 0,
    lecturasTerminales: valores.lecturasTerminales ?? (mismaRuta ? anterior?.lecturasTerminales : 0) ?? 0,
    lecturasSalida: valores.lecturasSalida ?? (mismaRuta ? anterior?.lecturasSalida : 0) ?? 0,
  };
}

function rutaActiva(
  recorridos: RecorridoDireccional[],
  estado: EstadoRecorridoOperativo,
): RecorridoDireccional | null {
  return recorridos.find((r) =>
    r.idRuta === estado.idRuta && r.idRecorrido === estado.idRecorrido) ?? null;
}

function actualizarTerminal(
  estado: EstadoRecorridoOperativo,
  recorrido: RecorridoDireccional,
  lectura: LecturaGps,
  progresoM: number,
  contador: number,
  config: ConfigDeteccionTerminales,
): { estado: EstadoRecorrido; contador: number } {
  const finalM = longitudPolilineaM(recorrido.trazado);
  const distanciaTerminal = distanciaHaversineM(lectura, recorrido.terminalDestino);
  const cercaDelFinal = finalM - progresoM <= Math.max(100, config.radioTrazadoM);
  if (estado.estado === 'ida' || estado.estado === 'vuelta') {
    if (distanciaTerminal <= config.radioEntradaM && cercaDelFinal) {
      const siguiente = contador + 1;
      return {
        estado: siguiente >= config.lecturasCompatibles
          ? (recorrido.sentido === 'ida'
            ? 'llegada_terminal_destino'
            : 'llegada_terminal_origen')
          : estado.estado,
        contador: siguiente,
      };
    }
    return { estado: estado.estado, contador: 0 };
  }
  if (estado.estado === 'llegada_terminal_destino') {
    return { estado: 'espera_terminal_destino', contador: 0 };
  }
  if (estado.estado === 'llegada_terminal_origen') {
    return { estado: 'espera_terminal_origen', contador: 0 };
  }
  return { estado: estado.estado, contador };
}

function rutaDeSentido(
  recorridos: RecorridoDireccional[],
  idRuta: number,
  sentido: SentidoRecorrido,
): RecorridoDireccional | null {
  const opciones = recorridos.filter((r) => r.idRuta === idRuta && r.sentido === sentido);
  return opciones.length === 1 ? opciones[0] : null;
}

/**
 * Actualiza el estado desde lecturas reales y trazados/paradas explícitos por sentido.
 * Las lecturas sin identificador no cuentan para las confirmaciones acumuladas.
 */
export function actualizarRecorrido(
  entrada: EntradaActualizacionRecorrido,
): EstadoRecorridoOperativo {
  const config = entrada.config ?? CONFIG_DETECCION_TERMINALES;
  const estado = entrada.estadoAnterior;
  const recorridos = entrada.recorridos.filter((r) =>
    r.idRuta === entrada.idRuta &&
    r.trazado.length >= 2 &&
    r.paradas.every((p) => p.idRuta === entrada.idRuta));
  const nuevas = entrada.lecturas
    .filter((l) => valido(l, entrada.ahoraMs, config))
    .filter((l) => l.idLectura !== undefined &&
      l.idLectura > (estado?.ultimaLecturaId ?? 0))
    .sort((a, b) => a.timestampMs - b.timestampMs);

  if (recorridos.length < 2) {
    return crearEstado(estado, {
      idUnidad: entrada.idUnidad,
      idRuta: entrada.idRuta,
      estado: 'indeterminado',
      ultimaLecturaId: estado?.ultimaLecturaId ?? 0,
      lecturasCompatibles: 0,
      lecturasTerminales: 0,
      lecturasSalida: 0,
    }, entrada.ahoraMs);
  }
  if (nuevas.length === 0) {
    const lecturaReciente = entrada.lecturas.some((lectura) =>
      valido(lectura, entrada.ahoraMs, config) &&
      lectura.idLectura !== undefined &&
      lectura.idLectura <= (estado?.ultimaLecturaId ?? 0));
    if (lecturaReciente && estado && estado.idRuta === entrada.idRuta) {
      return crearEstado(estado, {
        idUnidad: entrada.idUnidad,
        idRuta: entrada.idRuta,
      }, entrada.ahoraMs);
    }
    return crearEstado(estado, {
      idUnidad: entrada.idUnidad,
      idRuta: entrada.idRuta,
      estado: 'indeterminado',
      ultimaLecturaId: estado?.ultimaLecturaId ?? 0,
      lecturasCompatibles: 0,
      lecturasTerminales: 0,
      lecturasSalida: 0,
    }, entrada.ahoraMs);
  }

  let actual = estado;
  const historial: LecturaGps[] = [];
  for (const lectura of nuevas) {
    historial.push(lectura);
    const idLectura = lectura.idLectura!;
    if (!actual || actual.idRuta !== entrada.idRuta ||
        actual.estado === 'indeterminado' && actual.estadoConfirmado === null) {
      const candidato = confirmarCandidato(recorridos, historial, config);
      if (candidato) {
        const mismoCiclo = actual?.idRuta === entrada.idRuta;
        actual = crearEstado(actual, {
          idUnidad: entrada.idUnidad,
          idRuta: entrada.idRuta,
          idRecorrido: candidato.recorrido.idRecorrido,
          sentido: candidato.recorrido.sentido,
          estado: candidato.recorrido.sentido,
          estadoConfirmado: candidato.recorrido.sentido,
          idCiclo: (mismoCiclo ? actual?.idCiclo : null) ?? entrada.nuevoIdCiclo(),
          progresoM: candidato.progresoM,
          ultimaLecturaId: idLectura,
        }, lectura.timestampMs);
      } else {
        actual = crearEstado(actual, {
          idUnidad: entrada.idUnidad,
          idRuta: entrada.idRuta,
          estado: 'indeterminado',
          estadoConfirmado: null,
          ultimaLecturaId: idLectura,
        }, lectura.timestampMs);
      }
      continue;
    }

    if (actual.estado === 'indeterminado' && actual.estadoConfirmado !== null) {
      const recorridoConfirmado = rutaActiva(recorridos, actual);
      if (!recorridoConfirmado) {
        actual = crearEstado(actual, {
          idUnidad: entrada.idUnidad,
          idRuta: entrada.idRuta,
          estadoConfirmado: null,
          lecturasCompatibles: 0,
          ultimaLecturaId: idLectura,
        }, lectura.timestampMs);
        continue;
      }
      const coincidenciaRecuperada = coincidencias(
        [recorridoConfirmado],
        lectura,
        historial.length > 1 ? historial[historial.length - 2] : null,
        actual.progresoM,
        config,
      )[0];
      if (!coincidenciaRecuperada) {
        actual = crearEstado(actual, {
          idUnidad: entrada.idUnidad,
          idRuta: entrada.idRuta,
          lecturasCompatibles: 0,
          ultimaLecturaId: idLectura,
        }, lectura.timestampMs);
        continue;
      }
      const lecturasCompatibles = actual.lecturasCompatibles + 1;
      if (lecturasCompatibles < config.lecturasCompatibles) {
        actual = crearEstado(actual, {
          idUnidad: entrada.idUnidad,
          idRuta: entrada.idRuta,
          progresoM: coincidenciaRecuperada.progresoM,
          lecturasCompatibles,
          ultimaLecturaId: idLectura,
        }, lectura.timestampMs);
        continue;
      }
      actual = crearEstado(actual, {
        idUnidad: entrada.idUnidad,
        idRuta: entrada.idRuta,
        estado: actual.estadoConfirmado,
        estadoConfirmado: actual.estadoConfirmado,
        progresoM: coincidenciaRecuperada.progresoM,
        lecturasCompatibles: 0,
        ultimaLecturaId: idLectura,
      }, lectura.timestampMs);
    }

    const activo = rutaActiva(recorridos, actual);
    if (!activo) {
      actual = crearEstado(actual, {
        idUnidad: entrada.idUnidad,
        idRuta: entrada.idRuta,
        estado: 'indeterminado',
        estadoConfirmado: null,
        ultimaLecturaId: idLectura,
      }, lectura.timestampMs);
      continue;
    }
    const estadoBase = actual.estado === 'indeterminado'
      ? actual.estadoConfirmado ?? 'indeterminado'
      : actual.estado;
    if (estadoBase === 'llegada_terminal_destino' ||
        estadoBase === 'llegada_terminal_origen') {
      const estadoEspera = estadoBase === 'llegada_terminal_destino'
        ? 'espera_terminal_destino'
        : 'espera_terminal_origen';
      actual = crearEstado(actual, {
        idUnidad: entrada.idUnidad,
        idRuta: entrada.idRuta,
        estado: estadoEspera,
        estadoConfirmado: estadoEspera,
        progresoM: actual.progresoM,
        lecturasTerminales: 0,
        lecturasSalida: 0,
        ultimaLecturaId: idLectura,
      }, lectura.timestampMs);
      continue;
    }
    if (estadoBase === 'espera_terminal_destino' ||
        estadoBase === 'espera_terminal_origen') {
      const sentidoSiguiente: SentidoRecorrido =
        estadoBase === 'espera_terminal_destino' ? 'vuelta' : 'ida';
      const siguiente = rutaDeSentido(recorridos, entrada.idRuta, sentidoSiguiente);
      if (!siguiente ||
          distanciaHaversineM(lectura, activo.terminalDestino) <= config.radioSalidaM) {
        actual = crearEstado(actual, {
          idUnidad: entrada.idUnidad,
          idRuta: entrada.idRuta,
          estado: estadoBase,
          estadoConfirmado: estadoBase,
          lecturasSalida: 0,
          ultimaLecturaId: idLectura,
        }, lectura.timestampMs);
        continue;
      }
      const anteriorLectura = historial.length > 1 ? historial[historial.length - 2] : null;
      const candidata = coincidencias([siguiente], lectura, anteriorLectura, null, config)[0];
      if (!candidata) {
        actual = crearEstado(actual, {
          idUnidad: entrada.idUnidad,
          idRuta: entrada.idRuta,
          estado: estadoBase,
          estadoConfirmado: estadoBase,
          lecturasSalida: 0,
          ultimaLecturaId: idLectura,
        }, lectura.timestampMs);
        continue;
      }
      const lecturasSalida = actual.lecturasSalida + 1;
      if (lecturasSalida >= config.lecturasCompatibles) {
        actual = crearEstado(actual, {
          idUnidad: entrada.idUnidad,
          idRuta: entrada.idRuta,
          idRecorrido: siguiente.idRecorrido,
          sentido: siguiente.sentido,
          estado: sentidoSiguiente,
          estadoConfirmado: sentidoSiguiente,
          idCiclo: sentidoSiguiente === 'ida'
            ? entrada.nuevoIdCiclo()
            : actual.idCiclo,
          progresoM: 0,
          lecturasSalida: 0,
          lecturasTerminales: 0,
          lecturasCompatibles: 0,
          ultimaLecturaId: idLectura,
        }, lectura.timestampMs);
      } else {
        actual = crearEstado(actual, {
          idUnidad: entrada.idUnidad,
          idRuta: entrada.idRuta,
          estado: estadoBase,
          estadoConfirmado: estadoBase,
          lecturasSalida,
          ultimaLecturaId: idLectura,
        }, lectura.timestampMs);
      }
      continue;
    }
    const anteriorLectura = historial.length > 1 ? historial[historial.length - 2] : null;
    const coincidencia = coincidencias(
      [activo],
      lectura,
      anteriorLectura,
      actual.progresoM,
      config,
    )[0];
    if (!coincidencia) {
      actual = crearEstado(actual, {
        idUnidad: entrada.idUnidad,
        idRuta: entrada.idRuta,
        estado: 'indeterminado',
        ultimaLecturaId: idLectura,
        lecturasCompatibles: 0,
        lecturasTerminales: 0,
        lecturasSalida: 0,
      }, lectura.timestampMs);
      continue;
    }

    const estadoParaActualizar = estadoBase === 'indeterminado'
      ? actual
      : { ...actual, estado: estadoBase };
    let contadorTerminal = actual.lecturasTerminales;
    const terminal = actualizarTerminal(
      estadoParaActualizar,
      activo,
      lectura,
      coincidencia.progresoM,
      contadorTerminal,
      config,
    );
    actual = crearEstado(actual, {
      idUnidad: entrada.idUnidad,
      idRuta: entrada.idRuta,
      progresoM: coincidencia.progresoM,
      estado: terminal.estado,
      estadoConfirmado: terminal.estado === 'indeterminado'
        ? actual.estadoConfirmado
        : terminal.estado,
      lecturasTerminales: terminal.contador,
      lecturasSalida: 0,
      ultimaLecturaId: idLectura,
    }, lectura.timestampMs);
  }
  return actual ?? crearEstado(null, {
    idUnidad: entrada.idUnidad,
    idRuta: entrada.idRuta,
    estado: 'indeterminado',
  }, entrada.ahoraMs);
}
