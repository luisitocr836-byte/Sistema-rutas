import { randomUUID } from 'node:crypto';
import {
  calcularEtasParadas,
  distanciaHaversineM,
  actualizarRecorrido,
  CONFIG_DETECCION_TERMINALES,
  type ConfigEta,
  type ConfigDeteccionTerminales,
  type Parada,
  type ProveedorRuteo,
  type RecorridoDireccional,
  type ResultadoEta,
  type Ruta,
} from '../core';
import type { RepositorioEta } from './repositorio';

export interface OpcionesServicioEta {
  proveedor: ProveedorRuteo | null;
  config: ConfigEta;
  configRecorrido?: ConfigDeteccionTerminales;
  intervaloMinimoS: number;
  lecturasParaSuavizado: number;
  /** Reloj inyectable (pruebas). */
  ahora?: () => Date;
  /** Registro de eventos; por defecto no hace nada. */
  log?: (mensaje: string) => void;
}

export type EstadoProcesamiento =
  | 'estimacion_guardada'
  | 'omitido_por_intervalo'
  | 'unidad_no_encontrada'
  | 'unidad_no_operativa'
  | 'unidad_sin_ruta'
  | 'ruta_no_encontrada'
  | 'ruta_inactiva'
  | 'sentido_indeterminado'
  | 'estado_desactualizado'
  | 'espera_terminal'
  | 'sin_eta'
  | 'ya_en_parada';

export interface ResultadoProcesamiento {
  estado: EstadoProcesamiento;
  detalle: string;
  eta?: ResultadoEta;
  /** Siempre 0 hasta disponer de una identidad de recorrido y llegada evidenciada. */
  llegadasRegistradas: number;
}

/**
 * Orquesta el flujo del Objetivo 4 para una unidad cada vez que llega una lectura:
 *   última coordenada → ruta asignada → paradas pendientes → distancia vial → ETA → guardar estimaciones.
 */
export class ServicioEta {
  private readonly ultimoCalculo = new Map<string, number>();
  private readonly cacheRutas = new Map<number, { ruta: Ruta; paradas: Parada[]; expira: number }>();
  private readonly cacheRecorridos = new Map<number, { recorridos: RecorridoDireccional[]; expira: number }>();
  private readonly ahora: () => Date;
  private readonly log: (m: string) => void;

  constructor(
    private readonly repo: RepositorioEta,
    private readonly opciones: OpcionesServicioEta,
  ) {
    this.ahora = opciones.ahora ?? (() => new Date());
    this.log = opciones.log ?? (() => undefined);
  }

  private async rutaConParadas(idRuta: number) {
    const ahoraMs = this.ahora().getTime();
    const cache = this.cacheRutas.get(idRuta);
    if (cache && cache.expira > ahoraMs) return cache;
    const datos = await this.repo.obtenerRutaConParadas(idRuta);
    if (!datos) return null;
    const entrada = { ...datos, expira: ahoraMs + 5 * 60_000 };
    this.cacheRutas.set(idRuta, entrada);
    return entrada;
  }

  private async recorridosDeRuta(idRuta: number): Promise<RecorridoDireccional[]> {
    const ahoraMs = this.ahora().getTime();
    const cache = this.cacheRecorridos.get(idRuta);
    if (cache && cache.expira > ahoraMs) return cache.recorridos;
    const recorridos = await this.repo.obtenerRecorridosDireccionales(idRuta);
    this.cacheRecorridos.set(idRuta, { recorridos, expira: ahoraMs + 5 * 60_000 });
    return recorridos;
  }

  async procesarUnidad(idUnidad: number): Promise<ResultadoProcesamiento> {
    const ahora = this.ahora();
    const ahoraMs = ahora.getTime();

    const unidad = await this.repo.obtenerUnidad(idUnidad);
    if (!unidad) return { estado: 'unidad_no_encontrada', detalle: `Unidad ${idUnidad} no existe.`, llegadasRegistradas: 0 };
    if (unidad.estadoOperativo !== 'activa') {
      return { estado: 'unidad_no_operativa', detalle: `La unidad ${unidad.numeroEconomico} no está en ruta.`, llegadasRegistradas: 0 };
    }
    if (unidad.idRuta === null) {
      return { estado: 'unidad_sin_ruta', detalle: `La unidad ${unidad.numeroEconomico} no tiene ruta asignada.`, llegadasRegistradas: 0 };
    }
    const datosRuta = await this.rutaConParadas(unidad.idRuta);
    if (!datosRuta) return { estado: 'ruta_no_encontrada', detalle: `Ruta ${unidad.idRuta} no existe.`, llegadasRegistradas: 0 };
    if (!datosRuta.ruta.activa) {
      return { estado: 'ruta_inactiva', detalle: `La ruta ${unidad.idRuta} está inactiva.`, llegadasRegistradas: 0 };
    }
    const recorridos = await this.recorridosDeRuta(unidad.idRuta);
    if (!recorridos.some((r) => r.sentido === 'ida') ||
        !recorridos.some((r) => r.sentido === 'vuelta')) {
      return {
        estado: 'sentido_indeterminado',
        detalle: `La ruta ${unidad.idRuta} no tiene trazados y paradas configurados para ambos sentidos.`,
        llegadasRegistradas: 0,
      };
    }

    const lecturas = await this.repo.obtenerLecturasRecientes(
      idUnidad,
      unidad.idRuta,
      this.opciones.lecturasParaSuavizado,
      this.opciones.config.velocidad.precisionMaximaM,
    );
    const ultima = lecturas.length > 0 ? lecturas[lecturas.length - 1] : undefined;
    const estadoAnterior = await this.repo.obtenerEstadoRecorrido(idUnidad);
    const estadoRecorrido = actualizarRecorrido({
      idUnidad,
      idRuta: unidad.idRuta,
      recorridos,
      lecturas,
      estadoAnterior,
      ahoraMs,
      nuevoIdCiclo: randomUUID,
      config: this.opciones.configRecorrido ?? CONFIG_DETECCION_TERMINALES,
    });
    const estadoGuardado = await this.repo.guardarEstadoRecorrido(estadoRecorrido);
    if (!estadoGuardado) {
      return {
        estado: 'estado_desactualizado',
        detalle: 'Otra lectura más reciente actualizó el estado; se descarta este cálculo ETA.',
        llegadasRegistradas: 0,
      };
    }
    if (estadoRecorrido.estado === 'indeterminado' ||
        estadoRecorrido.idRecorrido === null ||
        estadoRecorrido.idCiclo === null) {
      return {
        estado: 'sentido_indeterminado',
        detalle: 'No hay lecturas suficientes y compatibles para identificar el recorrido activo.',
        llegadasRegistradas: 0,
      };
    }

    if (estadoRecorrido.estado.startsWith('espera_terminal') ||
        estadoRecorrido.estado.startsWith('llegada_terminal')) {
      return {
        estado: 'espera_terminal',
        detalle: 'La unidad llegó a la terminal y está esperando confirmación de salida.',
        llegadasRegistradas: 0,
      };
    }
    const recorridoActivo = recorridos.find((r) =>
      r.idRecorrido === estadoRecorrido.idRecorrido);
    if (!recorridoActivo ||
        recorridoActivo.sentido !== estadoRecorrido.sentido ||
        !['ida', 'vuelta'].includes(estadoRecorrido.estado)) {
      return {
        estado: 'sentido_indeterminado',
        detalle: 'El recorrido activo no coincide con la configuración direccional.',
        llegadasRegistradas: 0,
      };
    }

    // 1) Limitación de frecuencia por unidad.
    const claveCiclo = `${idUnidad}:${estadoRecorrido.idRecorrido}:${estadoRecorrido.idCiclo}`;
    const previo = this.ultimoCalculo.get(claveCiclo);
    if (previo !== undefined && ahoraMs - previo < this.opciones.intervaloMinimoS * 1000) {
      return { estado: 'omitido_por_intervalo', detalle: 'Cálculo omitido: intervalo mínimo no cumplido.', llegadasRegistradas: 0 };
    }

    // 2) ETA.
    const etas = await calcularEtasParadas({
      lecturas,
      trazado: recorridoActivo.trazado,
      paradas: recorridoActivo.paradas,
      proveedor: this.opciones.proveedor,
      ahoraMs,
      config: this.opciones.config,
    });
    for (const resultado of etas) {
      for (const advertencia of resultado.advertencias) {
        this.log(`[unidad ${idUnidad}] ${advertencia}`);
      }
    }

    let guardadas = 0;
    for (const eta of etas) {
      if (eta.estado !== 'ok' ||
          eta.paradaObjetivo === undefined ||
          eta.etaMin === undefined ||
          eta.distanciaRestanteM === undefined) {
        continue;
      }
      if (ultima && distanciaHaversineM(ultima, eta.paradaObjetivo) <= this.opciones.config.radioLlegadaM) {
        continue;
      }

      await this.repo.guardarEstimacion({
        idUnidad,
        idRuta: unidad.idRuta,
        idRecorrido: estadoRecorrido.idRecorrido,
        idCicloOperativo: estadoRecorrido.idCiclo,
        idParadaObjetivo: eta.paradaObjetivo.idParada,
        distanciaRestanteM: eta.distanciaRestanteM,
        velocidadSuavizadaKmh: eta.velocidadSuavizadaKmh ?? null,
        condicionTrafico: eta.condicionTrafico === 'desconocido' ? null : eta.condicionTrafico ?? null,
        fuenteCalculo: eta.fuenteCalculo ?? 'respaldo_ruta',
        etaEstimadoMin: eta.etaMin,
        latenciaRespuestaMs: eta.latenciaCalculoMs ?? 0,
        esSimulado: eta.esSimulado === true,
      });
      guardadas += 1;
    }

    this.ultimoCalculo.set(claveCiclo, ahoraMs);
    const eta = etas.find((resultado) => resultado.estado === 'ok') ?? etas[0];
    if (guardadas === 0) {
      const estado = eta?.estado === 'ok' ? 'ya_en_parada' : 'sin_eta';
      return {
        estado,
        detalle: eta?.estado === 'ok'
          ? 'No hay ETA que guardar para las paradas pendientes.'
          : eta?.mensaje ?? 'No hay información suficiente para calcular ETA.',
        eta,
        llegadasRegistradas: 0,
      };
    }
    return {
      estado: 'estimacion_guardada',
      detalle: `${guardadas} ETA(s) guardadas para las paradas pendientes.`,
      eta,
      llegadasRegistradas: 0,
    };
  }
}
