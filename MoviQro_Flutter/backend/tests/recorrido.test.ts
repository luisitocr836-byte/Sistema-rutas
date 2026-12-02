import { describe, expect, it } from 'vitest';
import {
  actualizarRecorrido,
  type EstadoRecorridoOperativo,
  type RecorridoDireccional,
} from '../core';
import { distanciaHaversineM, puntoAlolargoDeRuta } from '../core/geo';
import type { LecturaGps } from '../core/types';

const ida: RecorridoDireccional = {
  idRecorrido: 'recorrido-ida',
  idRuta: 38,
  sentido: 'ida',
  terminalOrigen: { latitud: 20, longitud: -100 },
  terminalDestino: { latitud: 20, longitud: -99.9991 },
  trazado: [
    { latitud: 20, longitud: -100 },
    { latitud: 20, longitud: -99.9997 },
    { latitud: 20, longitud: -99.9994 },
    { latitud: 20, longitud: -99.9991 },
  ],
  paradas: [
    { idParada: 1, idRuta: 38, nombre: 'Compartida', ordenSecuencia: 1, latitud: 20, longitud: -99.9998 },
    { idParada: 2, idRuta: 38, nombre: 'Solo ida', ordenSecuencia: 2, latitud: 20, longitud: -99.9995 },
  ],
};

const vuelta: RecorridoDireccional = {
  idRecorrido: 'recorrido-vuelta',
  idRuta: 38,
  sentido: 'vuelta',
  terminalOrigen: ida.terminalDestino,
  terminalDestino: ida.terminalOrigen,
  trazado: [
    { latitud: 20.00015, longitud: -99.9991 },
    { latitud: 20.00015, longitud: -99.9994 },
    { latitud: 20.00015, longitud: -99.9997 },
    { latitud: 20.00015, longitud: -100 },
  ],
  paradas: [
    { idParada: 1, idRuta: 38, nombre: 'Compartida', ordenSecuencia: 1, latitud: 20, longitud: -99.9998 },
    { idParada: 3, idRuta: 38, nombre: 'Solo vuelta, lado opuesto', ordenSecuencia: 2, latitud: 20.00015, longitud: -99.9995 },
  ],
};

let idLectura = 0;
let tiempo = 1_800_000_000_000;

function lectura(p: { latitud: number; longitud: number }): LecturaGps {
  idLectura += 1;
  tiempo += 5_000;
  return {
    ...p,
    idLectura,
    velocidadKmh: 15,
    precisionM: 5,
    timestampMs: tiempo,
    origen: 'real',
  };
}

function punto(recorrido: RecorridoDireccional, metros: number) {
  return puntoAlolargoDeRuta(recorrido.trazado, metros);
}

function aplicar(
  nuevas: LecturaGps[],
  estadoAnterior: EstadoRecorridoOperativo | null,
  recorridos = [ida, vuelta],
) {
  return actualizarRecorrido({
    idUnidad: 1,
    idRuta: 38,
    recorridos,
    lecturas: nuevas,
    estadoAnterior,
    ahoraMs: tiempo,
    nuevoIdCiclo: () => `ciclo-${tiempo}`,
  });
}

function iniciarIda(): EstadoRecorridoOperativo {
  const iniciales = [0, 20, 40].map((m) => lectura(punto(ida, m)));
  return aplicar(iniciales, null);
}

describe('máquina de estados del recorrido bidireccional', () => {
  it('identifica ida a mitad del recorrido mediante movimiento y trazado explícito', () => {
    const estado = iniciarIda();
    expect(estado.sentido).toBe('ida');
    expect(estado.idRecorrido).toBe(ida.idRecorrido);
    expect(estado.estado).toBe('ida');
    expect(estado.idCiclo).toBeTruthy();
  });

  it('identifica correctamente una transmisión que inicia a mitad de trayecto', () => {
    const estado = aplicar(
      [20, 40, 60].map((m) => lectura(punto(ida, m))),
      null,
    );
    expect(estado.estado).toBe('ida');
    expect(estado.progresoM).toBeGreaterThan(40);
  });

  it('requiere tres lecturas de llegada y conserva la espera antes de cambiar sentido', () => {
    let estado = iniciarIda();
    estado = aplicar([lectura(punto(ida, 65)), lectura(punto(ida, 85))], estado);
    expect(estado.estado).toBe('ida');
    estado = aplicar([lectura(ida.terminalDestino)], estado);
    expect(estado.estado).toBe('llegada_terminal_destino');
    expect(estado.sentido).toBe('ida');
    estado = aplicar([lectura(ida.terminalDestino)], estado);
    expect(estado.estado).toBe('espera_terminal_destino');
    expect(estado.sentido).toBe('ida');
  });

  it('confirma la vuelta solo tras salir del radio y tres lecturas compatibles', () => {
    let estado = iniciarIda();
    estado = aplicar([
      lectura(punto(ida, 65)),
      lectura(punto(ida, 85)),
      lectura(ida.terminalDestino),
      lectura(ida.terminalDestino),
      lectura(ida.terminalDestino),
      lectura(ida.terminalDestino),
    ], estado);
    expect(estado.estado).toBe('espera_terminal_destino');
    const cicloIda = estado.idCiclo;
    const salida = [55, 75, 90].map((m) => lectura(punto(vuelta, m)));
    estado = aplicar(salida, estado);
    expect(estado.estado).toBe('vuelta');
    expect(estado.sentido).toBe('vuelta');
    expect(estado.idRecorrido).toBe(vuelta.idRecorrido);
    expect(estado.idCiclo).toBe(cicloIda);
    expect(estado.progresoM).toBe(0);
  });

  it('reinicia el ciclo al salir de la terminal de origen tras completar la vuelta', () => {
    let estado = iniciarIda();
    estado = aplicar([
      lectura(punto(ida, 65)),
      lectura(punto(ida, 85)),
      lectura(ida.terminalDestino),
      lectura(ida.terminalDestino),
      lectura(ida.terminalDestino),
      lectura(ida.terminalDestino),
      ...[55, 75, 90].map((m) => lectura(punto(vuelta, m))),
    ], estado);
    const primerCiclo = estado.idCiclo;
    estado = aplicar([
      lectura(punto(vuelta, 65)),
      lectura(punto(vuelta, 85)),
      lectura(vuelta.terminalDestino),
      lectura(vuelta.terminalDestino),
      lectura(vuelta.terminalDestino),
      lectura(vuelta.terminalDestino),
      ...[65, 80, 90, 94].map((m) => lectura(punto(ida, m))),
    ], estado);
    expect(estado.estado).toBe('ida');
    expect(estado.sentido).toBe('ida');
    expect(estado.idRecorrido).toBe(ida.idRecorrido);
    expect(estado.idCiclo).not.toBe(primerCiclo);
  });

  it('no elige arbitrariamente un trazado cuando los recorridos superpuestos son ambiguos', () => {
    const superpuesto = { ...vuelta, trazado: ida.trazado };
    const estado = aplicar(
      [0, 20, 40].map((m) => lectura(punto(ida, m))),
      null,
      [ida, superpuesto],
    );
    expect(estado.estado).toBe('indeterminado');
    expect(estado.idRecorrido).toBeNull();
  });

  it('no usa lecturas simuladas, viejas o sin identificador para cambiar el sentido', () => {
    const anterior = iniciarIda();
    const muestra = lectura(ida.terminalDestino);
    const estado = aplicar([{
      ...muestra,
      origen: 'simulado',
      idLectura: muestra.idLectura! + 1,
    }], anterior);
    expect(estado.estado).toBe('indeterminado');
    expect(estado.sentido).toBe('ida');
    expect(estado.idCiclo).toBe(anterior.idCiclo);
  });

  it('restaura el estado estable solo después de tres lecturas tras una pérdida de señal', () => {
    const anterior = iniciarIda();
    const sinSenal = aplicar([], anterior);
    expect(sinSenal.estado).toBe('indeterminado');
    let recuperado = aplicar([lectura(punto(ida, 50))], sinSenal);
    expect(recuperado.estado).toBe('indeterminado');
    recuperado = aplicar([
      lectura(punto(ida, 60)),
      lectura(punto(ida, 70)),
    ], recuperado);
    expect(recuperado.estado).toBe('ida');
    expect(recuperado.sentido).toBe('ida');
  });

  it('admite secuencias de paradas diferentes y paradas compartidas entre sentidos', () => {
    expect(ida.paradas.map((p) => p.idParada)).toEqual([1, 2]);
    expect(vuelta.paradas.map((p) => p.idParada)).toEqual([1, 3]);
    expect(distanciaHaversineM(ida.paradas[1], vuelta.paradas[1])).toBeGreaterThan(10);
  });

  it('no cambia sentido tras una lectura aislada con ruido GPS en terminal', () => {
    let estado = iniciarIda();
    const ruido = {
      latitud: ida.terminalDestino.latitud + 0.00005,
      longitud: ida.terminalDestino.longitud,
    };
    estado = aplicar([lectura(ruido)], estado);
    expect(estado.estado).toBe('ida');
    expect(estado.sentido).toBe('ida');
  });
});
