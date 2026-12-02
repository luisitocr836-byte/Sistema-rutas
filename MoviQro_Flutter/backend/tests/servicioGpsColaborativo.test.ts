import { describe, expect, it } from 'vitest';
import {
  CONFIG_ETA_POR_DEFECTO,
  type EstadoRecorridoOperativo,
  type LecturaGps,
  type LoteGpsColaborativo,
  type ObservacionEta,
  type Parada,
  type PosicionGpsPrincipal,
  type RecorridoDireccional,
  type ResultadoFusionGps,
  type Ruta,
  type Unidad,
} from '../core';
import type {
  NuevaEstimacion,
  RepositorioEta,
  RepositorioGpsColaborativo,
} from '../src/repositorio';
import { ServicioGpsColaborativo } from '../src/servicioGpsColaborativo';
import { RUTA } from './helpers';

const ahoraMs = 1_800_000_000_000;
const ruta: Ruta = {
  ...RUTA,
  idRuta: 7,
  trazado: [
    { latitud: 20, longitud: -100 },
    { latitud: 20.01, longitud: -100 },
  ],
};
const parada: Parada = {
  idParada: 9,
  idRuta: 7,
  nombre: 'Destino',
  ordenSecuencia: 1,
  latitud: 20.009,
  longitud: -100,
};
const recorrido: RecorridoDireccional = {
  idRecorrido: 'recorrido-ida',
  idRuta: 7,
  sentido: 'ida',
  terminalOrigen: ruta.trazado[0],
  terminalDestino: ruta.trazado[ruta.trazado.length - 1],
  trazado: ruta.trazado,
  paradas: [parada],
};

function principal(extra: Partial<PosicionGpsPrincipal> = {}): PosicionGpsPrincipal {
  return {
    idLectura: 104,
    idUnidad: 3,
    idRuta: 7,
    latitud: 20.00516,
    longitud: -100,
    timestampMs: ahoraMs - 1000,
    precisionM: 5,
    velocidadKmh: 20,
    rumboGrados: 0,
    precisionRumboGrados: 10,
    ...extra,
  };
}

function observaciones(): LoteGpsColaborativo['observaciones'] {
  return [0, 1, 2].map((n) => {
    const latitud = 20.005 + n * 0.00007;
    const timestampMs = ahoraMs - 9000 + n * 4000;
    const referencia = principal({
      idLectura: 101 + n,
      latitud,
      timestampMs,
    });
    return {
      idObservacion: 201 + n,
      sampleId: `sample-${n}`,
      sessionId: 'session-one',
      idUnidad: 3,
      idRuta: 7,
      idLecturaPrincipal: referencia.idLectura,
      latitud: latitud + 0.00001,
      longitud: -100,
      timestampMs,
      precisionM: 5,
      velocidadKmh: 19,
      rumboGrados: 0,
      precisionRumboGrados: 10,
      principalReferencia: referencia,
    };
  });
}

class RepoMemoria implements RepositorioGpsColaborativo, RepositorioEta {
  lote: LoteGpsColaborativo = {
    habilitada: true,
    principal: principal(),
    anterior: null,
    observaciones: observaciones(),
  };
  guardadas: Array<{ resultado: ResultadoFusionGps; firma: string }> = [];
  eta: unknown[] = [];
  estado: EstadoRecorridoOperativo = {
    idUnidad: 3,
    idRuta: 7,
    idRecorrido: recorrido.idRecorrido,
    sentido: 'ida',
    estado: 'ida',
    idCiclo: '00000000-0000-0000-0000-000000000001',
    progresoM: 0,
    ultimaLecturaId: 104,
    actualizadoEn: new Date(ahoraMs).toISOString(),
    estadoConfirmado: 'ida',
    lecturasCompatibles: 0,
    lecturasTerminales: 0,
    lecturasSalida: 0,
  };

  async obtenerLoteGpsColaborativo(): Promise<LoteGpsColaborativo> {
    return this.lote;
  }
  async guardarPosicionGpsColaborativa(
    _principal: PosicionGpsPrincipal,
    resultado: ResultadoFusionGps,
    firma: string,
  ): Promise<number | null> {
    if (this.guardadas.some((r) => r.firma === firma)) return null;
    this.guardadas.push({ resultado, firma });
    return this.guardadas.length;
  }
  async guardarEtaGpsColaborativa(entrada: unknown) {
    this.eta.push(entrada);
  }
  async obtenerUnidad(): Promise<Unidad | null> { return null; }
  async obtenerRutaConParadas() { return { ruta, paradas: [parada] }; }
  async obtenerRecorridosDireccionales() { return [recorrido]; }
  async obtenerEstadoRecorrido(): Promise<EstadoRecorridoOperativo | null> { return this.estado; }
  async guardarEstadoRecorrido(_estado: EstadoRecorridoOperativo) { return true; }
  async listarUnidadesActivas() { return []; }
  async obtenerLecturasRecientes(): Promise<LecturaGps[]> { return []; }
  async guardarEstimacion(_e: NuevaEstimacion) {}
  async obtenerObservaciones(): Promise<ObservacionEta[]> { return []; }
}

describe('ServicioGpsColaborativo', () => {
  it('guarda evaluación experimental con trazabilidad y ETA emparejado', async () => {
    const repo = new RepoMemoria();
    const logs: string[] = [];
    const servicio = new ServicioGpsColaborativo(repo, {
      proveedor: null,
      configEta: CONFIG_ETA_POR_DEFECTO,
      lecturasParaSuavizado: 8,
      ahora: () => new Date(ahoraMs),
      log: (mensaje) => logs.push(mensaje),
    });

    await servicio.procesarUnidad(3);

    expect(repo.guardadas).toHaveLength(1);
    expect(repo.guardadas[0].resultado.estado).toBe('fusion_evaluacion');
    expect(repo.guardadas[0].resultado.observacionesUtilizadas).toEqual([201, 202, 203]);
    expect(repo.eta).toHaveLength(1);
    expect(logs.join('\n')).not.toContain('20.005');
  });

  it('respeta el interruptor global y no guarda si está apagado', async () => {
    const repo = new RepoMemoria();
    repo.lote.habilitada = false;
    const servicio = new ServicioGpsColaborativo(repo, {
      proveedor: null,
      configEta: CONFIG_ETA_POR_DEFECTO,
      lecturasParaSuavizado: 8,
      ahora: () => new Date(ahoraMs),
    });
    await servicio.procesarUnidad(3);
    expect(repo.guardadas).toHaveLength(0);
    expect(repo.eta).toHaveLength(0);
  });

  it('no vuelve a procesar un conjunto de lecturas con la misma firma', async () => {
    const repo = new RepoMemoria();
    const servicio = new ServicioGpsColaborativo(repo, {
      proveedor: null,
      configEta: CONFIG_ETA_POR_DEFECTO,
      lecturasParaSuavizado: 8,
      ahora: () => new Date(ahoraMs),
    });
    await servicio.procesarUnidad(3);
    await servicio.procesarUnidad(3);
    expect(repo.guardadas).toHaveLength(1);
    expect(repo.eta).toHaveLength(1);
  });
});
