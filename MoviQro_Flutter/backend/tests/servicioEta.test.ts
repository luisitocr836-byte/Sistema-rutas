import { describe, expect, it } from 'vitest';
import { CONFIG_ETA_POR_DEFECTO, proyectarEnRuta, type EstadoRecorridoOperativo, type LecturaGps, type ObservacionEta, type Parada, type RecorridoDireccional, type Ruta, type Unidad } from '../core';
import type { NuevaEstimacion, RepositorioEta } from '../src/repositorio';
import { ServicioEta } from '../src/servicioEta';
import { AHORA, PARADAS, RUTA, lectura, proveedorFijo, proveedorQueFalla, unidadBase } from './helpers';

class RepoMemoria implements RepositorioEta {
  estimaciones: NuevaEstimacion[] = [];
  aceptarEstado = true;
  estado: EstadoRecorridoOperativo = {
    idUnidad: 1,
    idRuta: RUTA.idRuta,
    idRecorrido: 'ida-demo',
    sentido: 'ida',
    estado: 'ida',
    idCiclo: 'ciclo-demo',
    progresoM: 0,
    ultimaLecturaId: 0,
    actualizadoEn: new Date(AHORA).toISOString(),
    estadoConfirmado: 'ida',
    lecturasCompatibles: 0,
    lecturasTerminales: 0,
    lecturasSalida: 0,
  };
  recorridos: RecorridoDireccional[] = [
    {
      idRecorrido: 'ida-demo',
      idRuta: RUTA.idRuta,
      sentido: 'ida',
      terminalOrigen: RUTA.trazado[0],
      terminalDestino: RUTA.trazado[RUTA.trazado.length - 1],
      trazado: RUTA.trazado,
      paradas: PARADAS,
    },
    {
      idRecorrido: 'vuelta-demo',
      idRuta: RUTA.idRuta,
      sentido: 'vuelta',
      terminalOrigen: RUTA.trazado[RUTA.trazado.length - 1],
      terminalDestino: RUTA.trazado[0],
      trazado: [...RUTA.trazado],
      paradas: [...PARADAS],
    },
  ];
  constructor(
    public unidad: Unidad | null = unidadBase,
    public lecturas: LecturaGps[] = [],
    public ruta: { ruta: Ruta; paradas: Parada[] } | null = { ruta: RUTA, paradas: PARADAS },
  ) {}
  async obtenerUnidad() { return this.unidad; }
  async obtenerRutaConParadas() { return this.ruta; }
  async obtenerRecorridosDireccionales() { return this.recorridos; }
  async obtenerEstadoRecorrido() { return this.estado; }
  async guardarEstadoRecorrido(estado: EstadoRecorridoOperativo) {
    if (this.aceptarEstado) this.estado = estado;
    return this.aceptarEstado;
  }
  async listarUnidadesActivas() { return [1]; }
  async obtenerLecturasRecientes() { return this.lecturas; }
  async guardarEstimacion(e: NuevaEstimacion) { this.estimaciones.push(e); }
  async obtenerObservaciones(): Promise<ObservacionEta[]> { return []; }
}

const posParada = (o: number) => proyectarEnRuta(RUTA.trazado, PARADAS.find((p) => p.ordenSecuencia === o)!).distanciaAlolargoM;

function crear(repo: RepoMemoria, proveedor = proveedorFijo(), reloj = { t: AHORA }) {
  const servicio = new ServicioEta(repo, {
    proveedor,
    config: CONFIG_ETA_POR_DEFECTO,
    intervaloMinimoS: 5,
    lecturasParaSuavizado: 8,
    ahora: () => new Date(reloj.t),
  });
  return { servicio, reloj };
}

describe('ServicioEta.procesarUnidad', () => {
  it('flujo completo: guarda ETAs de las paradas pendientes sobre la ruta', async () => {
    const repo = new RepoMemoria(unidadBase, [lectura(posParada(2) + 200)]);
    const { servicio } = crear(repo);
    const r = await servicio.procesarUnidad(1);
    expect(r.estado).toBe('estimacion_guardada');
    expect(repo.estimaciones.length).toBeGreaterThan(1);
    const e = repo.estimaciones[0];
    expect(e.idParadaObjetivo).toBe(PARADAS.find((p) => p.ordenSecuencia === 3)!.idParada);
    expect(repo.estimaciones.every((estimacion) =>
      PARADAS.find((p) => p.idParada === estimacion.idParadaObjetivo)!.ordenSecuencia >= 3)).toBe(true);
    expect(e.fuenteCalculo).toBe('osrm');
    expect(e.etaEstimadoMin).toBeGreaterThan(0);
    expect(e.esSimulado).toBe(false);
  });
  it('lecturas simuladas no crean ETAs ni registran llegadas', async () => {
    const repo = new RepoMemoria(unidadBase, [lectura(posParada(2) + 200, { origen: 'simulado' })]);
    const resultado = await crear(repo).servicio.procesarUnidad(1);
    expect(resultado.estado).toBe('sentido_indeterminado');
    expect(repo.estimaciones).toHaveLength(0);
  });
  it('respeta el intervalo mínimo por unidad', async () => {
    const repo = new RepoMemoria(unidadBase, [lectura(posParada(2) + 200)]);
    const { servicio, reloj } = crear(repo);
    expect((await servicio.procesarUnidad(1)).estado).toBe('estimacion_guardada');
    reloj.t += 2_000;
    expect((await servicio.procesarUnidad(1)).estado).toBe('omitido_por_intervalo');
    reloj.t += 4_000; // ya pasaron 6 s
    repo.lecturas = [lectura(posParada(2) + 300, { timestampMs: reloj.t - 1000 })];
    expect((await servicio.procesarUnidad(1)).estado).toBe('estimacion_guardada');
    expect(repo.estimaciones).toHaveLength(6);
  });
  it('si el proveedor falla igualmente guarda la estimación con fuente respaldo_ruta', async () => {
    const repo = new RepoMemoria(unidadBase, [lectura(posParada(2) + 200)]);
    const r = await crear(repo, proveedorQueFalla as never).servicio.procesarUnidad(1);
    expect(r.estado).toBe('estimacion_guardada');
    expect(repo.estimaciones[0].fuenteCalculo).toBe('respaldo_ruta');
  });

  it('no calcula ETA cuando falta la configuración de ambos sentidos', async () => {
    const repo = new RepoMemoria(unidadBase, [lectura(posParada(2) + 200)]);
    repo.recorridos = [];
    const resultado = await crear(repo).servicio.procesarUnidad(1);
    expect(resultado.estado).toBe('sentido_indeterminado');
    expect(repo.estimaciones).toHaveLength(0);
  });

  it('etiqueta cada ETA con ruta, recorrido y ciclo y recupera el estado tras reiniciar el servicio', async () => {
    const repo = new RepoMemoria(unidadBase, [lectura(posParada(2) + 200)]);
    const { servicio, reloj } = crear(repo);
    expect((await servicio.procesarUnidad(1)).estado).toBe('estimacion_guardada');
    expect(repo.estimaciones.every((e) =>
      e.idRuta === RUTA.idRuta &&
      e.idRecorrido === 'ida-demo' &&
      e.idCicloOperativo === 'ciclo-demo')).toBe(true);

    reloj.t += 6_000;
    repo.lecturas = [lectura(posParada(2) + 300, { timestampMs: reloj.t - 1_000 })];
    const servicioReiniciado = crear(repo, proveedorFijo(), reloj).servicio;
    expect((await servicioReiniciado.procesarUnidad(1)).estado).toBe('estimacion_guardada');
    expect(repo.estado.idCiclo).toBe('ciclo-demo');
    expect(repo.estimaciones.slice(-3).every((e) =>
      e.idRecorrido === repo.estado.idRecorrido &&
      e.idCicloOperativo === repo.estado.idCiclo)).toBe(true);
  });

  it('no calcula ni reutiliza ETA mientras la unidad espera en terminal', async () => {
    const repo = new RepoMemoria(unidadBase, [lectura(posParada(2) + 200)]);
    repo.estado = {
      ...repo.estado,
      estado: 'espera_terminal_destino',
      estadoConfirmado: 'espera_terminal_destino',
    };
    const resultado = await crear(repo).servicio.procesarUnidad(1);
    expect(resultado.estado).toBe('espera_terminal');
    expect(repo.estimaciones).toHaveLength(0);
  });

  it('descarta ETA si el estado persistido fue adelantado por otra lectura concurrente', async () => {
    const repo = new RepoMemoria(unidadBase, [lectura(posParada(2) + 200)]);
    repo.aceptarEstado = false;
    const resultado = await crear(repo).servicio.procesarUnidad(1);
    expect(resultado.estado).toBe('estado_desactualizado');
    expect(repo.estimaciones).toHaveLength(0);
  });
  it('datos faltantes: unidad inexistente, sin ruta, ruta inexistente, sin lecturas, registro antiguo', async () => {
    expect((await crear(new RepoMemoria(null)).servicio.procesarUnidad(1)).estado).toBe('unidad_no_encontrada');
    expect((await crear(new RepoMemoria({ ...unidadBase, idRuta: null })).servicio.procesarUnidad(1)).estado).toBe('unidad_sin_ruta');
    expect((await crear(new RepoMemoria(unidadBase, [], null)).servicio.procesarUnidad(1)).estado).toBe('ruta_no_encontrada');
    const sinLecturas = new RepoMemoria(unidadBase, []);
    expect((await crear(sinLecturas).servicio.procesarUnidad(1)).estado).toBe('sentido_indeterminado');
    const viejo = new RepoMemoria(unidadBase, [lectura(500, { timestampMs: AHORA - 300_000 })]);
    const r = await crear(viejo).servicio.procesarUnidad(1);
    expect(r.estado).toBe('sentido_indeterminado');
    expect(viejo.estimaciones).toHaveLength(0);
  });
  it('no inventa una llegada a partir de una sola lectura cercana a la parada', async () => {
    const repo = new RepoMemoria(unidadBase, [lectura(posParada(3) + 5)]);
    const r = await crear(repo).servicio.procesarUnidad(1);
    expect(r.llegadasRegistradas).toBe(0);
    expect(repo.estimaciones.some((estimacion) =>
      estimacion.idParadaObjetivo === PARADAS.find((p) => p.ordenSecuencia === 3)!.idParada)).toBe(false);
  });
  it('no estima una llegada con una lectura antigua', async () => {
    const repo = new RepoMemoria(unidadBase, [lectura(posParada(3) + 5, { timestampMs: AHORA - 600_000 })]);
    const resultado = await crear(repo).servicio.procesarUnidad(1);
    expect(resultado.llegadasRegistradas).toBe(0);
  });
});
