import {
  puntoAlolargoDeRuta,
  longitudPolilineaM,
  type Coordenada,
  type LecturaGps,
  type Parada,
  type ProveedorRuteo,
  type RespuestaRuteo,
  type Ruta,
  type Unidad,
} from '../core';

/** Geometría sencilla usada únicamente por las pruebas del núcleo ETA. */
export const RUTA: Ruta = {
  idRuta: 999,
  numeroRuta: 'PRUEBA',
  nombre: 'Ruta de prueba',
  origen: 'Inicio',
  destino: 'Fin',
  distanciaKm: 4.2,
  colorHex: null,
  horarioInicio: null,
  horarioFin: null,
  frecuenciaPromedioMin: null,
  activa: true,
  fuenteDatos: 'levantamiento_equipo',
  trazado: [
    { latitud: 20.38, longitud: -100.00 },
    { latitud: 20.38, longitud: -99.99 },
    { latitud: 20.38, longitud: -99.98 },
    { latitud: 20.38, longitud: -99.97 },
    { latitud: 20.38, longitud: -99.96 },
  ],
};
export const PARADAS: Parada[] = RUTA.trazado.map((p, i) => ({
  ...p,
  idParada: i + 1,
  idRuta: RUTA.idRuta,
  nombre: `Parada ${i + 1}`,
  ordenSecuencia: i + 1,
}));
export const LARGO_RUTA_M = longitudPolilineaM(RUTA.trazado);

export const AHORA = 1_800_000_000_000; // instante fijo para pruebas deterministas
let siguienteIdLectura = 0;

/** Punto situado a `m` metros del inicio de la ruta. */
export const enRuta = (m: number): Coordenada => puntoAlolargoDeRuta(RUTA.trazado, m);

export function lectura(m: number, extra: Partial<LecturaGps> = {}): LecturaGps {
  const p = enRuta(m);
  return {
    idLectura: ++siguienteIdLectura,
    latitud: p.latitud,
    longitud: p.longitud,
    velocidadKmh: 20,
    precisionM: 5,
    timestampMs: AHORA - 2_000,
    origen: 'real',
    ...extra,
  };
}

export function proveedorFijo(r: Partial<RespuestaRuteo> = {}): ProveedorRuteo & { llamadas: number } {
  return {
    nombre: 'fijo',
    llamadas: 0,
    async obtenerRuta(origen, destino) {
      this.llamadas++;
      return {
        distanciaM: 1000,
        duracionS: 120,
        fuente: 'osrm',
        trazado: [origen, destino],
        ...r,
      };
    },
  };
}

export const proveedorQueFalla: ProveedorRuteo = {
  nombre: 'falla',
  async obtenerRuta() {
    throw new Error('servicio no disponible');
  },
};

export const unidadBase: Unidad = {
  idUnidad: 1,
  idRuta: RUTA.idRuta,
  numeroEconomico: 'PRUEBA-RUTA-01',
  estadoOperativo: 'activa',
  ultimaLatitud: null,
  ultimaLongitud: null,
  ultimaVelocidadKmh: null,
  ultimaActualizacion: null,
  ultimoOrigenDato: null,
};
