import { describe, expect, it } from 'vitest';
import {
  CONFIG_GPS_COLABORATIVO,
  fusionarGpsColaborativo,
  type ObservacionGpsColaborativa,
  type PosicionGpsPrincipal,
} from '../core';

const ahoraMs = 1_800_000_000_000;
const trazado = [
  { latitud: 20, longitud: -100 },
  { latitud: 20.01, longitud: -100 },
];

function principal(extra: Partial<PosicionGpsPrincipal> = {}): PosicionGpsPrincipal {
  return {
    idLectura: 10,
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

function observacion(
  sesion: string,
  ordinal: number,
  extra: Partial<ObservacionGpsColaborativa> = {},
): ObservacionGpsColaborativa {
  const timestampMs = ahoraMs - 9000 + ordinal * 4000;
  const latitud = 20.005 + ordinal * 0.00007;
  const base = principal({
    idLectura: ordinal + 1,
    latitud,
    timestampMs,
  });
  return {
    sampleId: `${sesion}-${ordinal}`,
    idObservacion: ordinal + 1,
    sessionId: sesion,
    idUnidad: 3,
    idRuta: 7,
    idLecturaPrincipal: ordinal + 1,
    latitud: latitud + 0.00001,
    longitud: -100,
    timestampMs,
    precisionM: 5,
    velocidadKmh: 19,
    rumboGrados: 1,
    precisionRumboGrados: 10,
    principalReferencia: base,
    ...extra,
  };
}

function racha(
  sesion: string,
  extra: Partial<ObservacionGpsColaborativa>[] = [],
) {
  return [0, 1, 2].map((n) => observacion(sesion, n, extra[n] ?? {}));
}

function fusionar(
  observations: ObservacionGpsColaborativa[],
  base = principal(),
  anterior?: { idUnidad: number; idRuta: number; latitud: number; longitud: number; timestampMs: number },
) {
  return fusionarGpsColaborativo({
    principal: base,
    observaciones: observations,
    ahoraMs,
    trazado,
    anterior,
  });
}

describe('fusionarGpsColaborativo', () => {
  it('exige tres lecturas consecutivas compatibles y conserva el principal si faltan', () => {
    const resultado = fusionar(racha('sesion-a').slice(0, 2));
    expect(resultado.estado).toBe('principal_solo');
    expect(resultado.posicion).toMatchObject({
      latitud: principal().latitud,
      longitud: principal().longitud,
    });
    expect(resultado.pesoPrincipal).toBe(1);
    expect(resultado.pesoColaborativo).toBe(0);
  });

  it('consolida tres lecturas compatibles sin superar el peso secundario', () => {
    const resultado = fusionar(racha('sesion-a'));
    expect(resultado.estado).toBe('fusion_evaluacion');
    expect(resultado.observacionesCompatibles).toBe(1);
    expect(resultado.pesoPrincipal).toBe(0.75);
    expect(resultado.pesoColaborativo).toBe(0.25);
    expect(resultado.posicion!.timestampMs).toBe(principal().timestampMs);
    expect(resultado.posicion!.latitud).toBeLessThan(principal().latitud);
    expect(resultado.posicion!.latitud).toBeGreaterThan(20.00514);
  });

  it('distribuye como máximo 25% entre múltiples colaboradores por precisión', () => {
    const resultado = fusionar([
      ...racha('sesion-a'),
      ...racha('sesion-b', [
        { precisionM: 6 },
        { precisionM: 6 },
        { precisionM: 6 },
      ]),
    ]);
    expect(resultado.estado).toBe('fusion_evaluacion');
    expect(resultado.observacionesCompatibles).toBe(2);
    expect(resultado.pesoPrincipal + resultado.pesoColaborativo).toBe(1);
    expect(resultado.pesoColaborativo).toBe(CONFIG_GPS_COLABORATIVO.pesoColaborativoMaximo);
  });

  it('rechaza lecturas fuera de rango, duplicadas, antiguas o imprecisas', () => {
    const outside = racha('fuera').map((o) => ({
      ...o,
      latitud: o.latitud + 0.0003,
    }));
    expect(fusionar(outside).estado).toBe('principal_solo');

    const repeated = racha('duplicada');
    repeated[2] = { ...repeated[1], timestampMs: repeated[2].timestampMs };
    expect(fusionar(repeated).estado).toBe('principal_solo');

    const imprecise = racha('imprecisa').map((o) => ({ ...o, precisionM: 20.1 }));
    expect(fusionar(imprecise).estado).toBe('principal_solo');

    const stale = racha('antigua').map((o) => ({
      ...o,
      timestampMs: ahoraMs - 30_000,
      principalReferencia: principal({ timestampMs: ahoraMs - 30_000 }),
    }));
    expect(fusionar(stale).estado).toBe('principal_solo');
  });

  it('no fusiona a un pasajero detenido con una unidad en movimiento', () => {
    const stopped = racha('parada').map((o) => ({
      ...o,
      velocidadKmh: 0,
      rumboGrados: null,
      precisionRumboGrados: null,
    }));
    expect(fusionar(stopped).estado).toBe('principal_solo');
  });

  it('rechaza incompatibilidad de velocidad y rumbo cuando ambos son confiables', () => {
    const differentSpeed = racha('velocidad').map((o) => ({
      ...o,
      velocidadKmh: 40,
    }));
    expect(fusionar(differentSpeed).estado).toBe('principal_solo');

    const differentBearing = racha('rumbo').map((o) => ({
      ...o,
      rumboGrados: 180,
    }));
    expect(fusionar(differentBearing).estado).toBe('principal_solo');
  });

  it('requiere compatibilidad entre lecturas consecutivas de la misma sesión', () => {
    const velocidades = racha('velocidad-variable', [
      { velocidadKmh: 10 },
      { velocidadKmh: 30 },
      { velocidadKmh: 10 },
    ]);
    expect(fusionar(velocidades).estado).toBe('principal_solo');
  });

  it('no acepta coordenadas idénticas como evidencia de desplazamiento conjunto', () => {
    const estacionarias = racha('estacionaria').map((o) => ({
      ...o,
      latitud: 20.005,
      longitud: -100,
      principalReferencia: {
        ...o.principalReferencia,
        latitud: 20.005,
      },
    }));
    expect(fusionar(estacionarias).estado).toBe('principal_solo');
  });

  it('rechaza observaciones de otra ruta y referencias principales repetidas', () => {
    const rutaDistinta = racha('otra-ruta').map((o) => ({ ...o, idRuta: 8 }));
    expect(fusionar(rutaDistinta).estado).toBe('principal_solo');

    const refsRepetidas = racha('misma-referencia').map((o) => ({
      ...o,
      idLecturaPrincipal: 1,
      principalReferencia: { ...o.principalReferencia, idLectura: 1 },
    }));
    expect(fusionar(refsRepetidas).estado).toBe('principal_solo');
  });

  it('rechaza una posición consolidada anterior de otra unidad o ruta', () => {
    const resultado = fusionar(racha('anterior-incompatible'), principal(), {
      idUnidad: 99,
      idRuta: 7,
      latitud: 20.005,
      longitud: -100,
      timestampMs: ahoraMs - 5000,
    });
    expect(resultado.estado).toBe('principal_solo');
  });

  it('no extiende la vigencia ni consolida con una lectura principal antigua', () => {
    const resultado = fusionar(
      racha('principal-antiguo'),
      principal({ timestampMs: ahoraMs - 20_000 }),
    );
    expect(resultado.estado).toBe('principal_invalido');
    expect(resultado.posicion).toBeNull();
  });

  it('usa solo el principal si el punto fusionado retrocede sobre la ruta', () => {
    const principalEnRuta = principal({
      longitud: -100,
      latitud: 20.005,
      rumboGrados: 0,
    });
    const observacionesEnRuta = racha('retroceso').map((o) => ({
      ...o,
      latitud: o.latitud + 0.0001,
      longitud: principalEnRuta.longitud,
      principalReferencia: principalEnRuta,
    }));
    const resultado = fusionar(
      observacionesEnRuta,
      principalEnRuta,
      {
        idUnidad: principalEnRuta.idUnidad,
        idRuta: principalEnRuta.idRuta,
        latitud: principalEnRuta.latitud + 0.0001,
        longitud: principalEnRuta.longitud,
        timestampMs: principalEnRuta.timestampMs - 4000,
      },
    );
    expect(resultado.estado).toBe('principal_solo');
  });
});
