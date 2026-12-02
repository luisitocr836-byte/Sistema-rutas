import type { SupabaseClient } from '@supabase/supabase-js';
import {
  lineStringGeoJsonACoordenadas,
  type CondicionTrafico,
  type FuenteCalculo,
  type LecturaGps,
  type LoteGpsColaborativo,
  type ObservacionEta,
  type Parada,
  type Ruta,
  type Unidad,
  type PosicionGpsPrincipal,
  type ObservacionGpsColaborativa,
  type PosicionConsolidadaGps,
  type ResultadoFusionGps,
  type RecorridoDireccional,
  type EstadoRecorridoOperativo,
} from '../core';

export interface NuevaEstimacion {
  idUnidad: number;
  idRuta: number;
  idRecorrido: string;
  idCicloOperativo: string;
  idParadaObjetivo: number;
  distanciaRestanteM: number;
  velocidadSuavizadaKmh: number | null;
  condicionTrafico: CondicionTrafico | null;
  fuenteCalculo: FuenteCalculo;
  etaEstimadoMin: number;
  latenciaRespuestaMs: number;
  esSimulado: boolean;
}

/** Acceso a datos que necesita el servicio ETA. Se abstrae para poder probarlo sin red. */
export interface RepositorioEta {
  obtenerUnidad(idUnidad: number): Promise<Unidad | null>;
  obtenerRutaConParadas(idRuta: number): Promise<{ ruta: Ruta; paradas: Parada[] } | null>;
  obtenerRecorridosDireccionales(idRuta: number): Promise<RecorridoDireccional[]>;
  obtenerEstadoRecorrido(idUnidad: number): Promise<EstadoRecorridoOperativo | null>;
  guardarEstadoRecorrido(estado: EstadoRecorridoOperativo): Promise<boolean>;
  listarUnidadesActivas(): Promise<number[]>;
  /** Lecturas más recientes de la unidad, en orden cronológico ascendente. */
  obtenerLecturasRecientes(
    idUnidad: number,
    idRuta: number,
    limite: number,
    precisionMaximaM?: number,
  ): Promise<LecturaGps[]>;
  guardarEstimacion(e: NuevaEstimacion): Promise<void>;
  obtenerObservaciones(idRuta?: number): Promise<ObservacionEta[]>;
}

export interface RepositorioGpsColaborativo {
  obtenerLoteGpsColaborativo(idUnidad: number): Promise<LoteGpsColaborativo>;
  guardarPosicionGpsColaborativa(
    principal: PosicionGpsPrincipal,
    resultado: ResultadoFusionGps,
    firma: string,
  ): Promise<number | null>;
  guardarEtaGpsColaborativa(entrada: {
    idPosicion: number;
    idUnidad: number;
    idRuta: number;
    idParada: number;
    referenciaEn: Date;
    etaPrincipalMin: number | null;
    etaConsolidadaMin: number | null;
  }): Promise<void>;
}

function registro(valor: unknown): Record<string, unknown> | null {
  return typeof valor === 'object' && valor !== null && !Array.isArray(valor)
    ? valor as Record<string, unknown>
    : null;
}

function numero(valor: unknown, campo: string): number {
  if (typeof valor !== 'number' || !Number.isFinite(valor)) {
    throw new Error(`Lote GPS colaborativo inválido: ${campo}.`);
  }
  return valor;
}

function numeroNulo(valor: unknown, campo: string): number | null {
  return valor === null ? null : numero(valor, campo);
}

function posicionPrincipal(valor: unknown): PosicionGpsPrincipal | null {
  const fila = registro(valor);
  if (!fila) return null;
  return {
    idLectura: numero(fila.idLectura, 'idLectura'),
    idUnidad: numero(fila.idUnidad, 'idUnidad'),
    idRuta: numero(fila.idRuta, 'idRuta'),
    latitud: numero(fila.latitud, 'latitud'),
    longitud: numero(fila.longitud, 'longitud'),
    timestampMs: numero(fila.timestampMs, 'timestampMs'),
    precisionM: numeroNulo(fila.precisionM, 'precisionM'),
    velocidadKmh: numeroNulo(fila.velocidadKmh, 'velocidadKmh'),
    rumboGrados: numeroNulo(fila.rumboGrados, 'rumboGrados'),
    precisionRumboGrados: numeroNulo(fila.precisionRumboGrados, 'precisionRumboGrados'),
  };
}

function posicionConsolidada(valor: unknown): PosicionConsolidadaGps | null {
  const fila = registro(valor);
  if (!fila) return null;
  return {
    idUnidad: numero(fila.idUnidad, 'idUnidad'),
    idRuta: numero(fila.idRuta, 'idRuta'),
    latitud: numero(fila.latitud, 'latitud'),
    longitud: numero(fila.longitud, 'longitud'),
    timestampMs: numero(fila.timestampMs, 'timestampMs'),
  };
}

function observacionColaborativa(valor: unknown): ObservacionGpsColaborativa {
  const fila = registro(valor);
  const referencia = posicionPrincipal(fila?.principalReferencia);
  if (!fila || !referencia ||
      typeof fila.sampleId !== 'string' ||
      typeof fila.sessionId !== 'string') {
    throw new Error('Lote GPS colaborativo inválido: observación.');
  }
  return {
    idObservacion: numero(fila.idObservacion, 'idObservacion'),
    sampleId: fila.sampleId,
    sessionId: fila.sessionId,
    idUnidad: numero(fila.idUnidad, 'idUnidad'),
    idRuta: numero(fila.idRuta, 'idRuta'),
    idLecturaPrincipal: numero(fila.idLecturaPrincipal, 'idLecturaPrincipal'),
    latitud: numero(fila.latitud, 'latitud'),
    longitud: numero(fila.longitud, 'longitud'),
    timestampMs: numero(fila.timestampMs, 'timestampMs'),
    precisionM: numero(fila.precisionM, 'precisionM'),
    velocidadKmh: numeroNulo(fila.velocidadKmh, 'velocidadKmh'),
    rumboGrados: numeroNulo(fila.rumboGrados, 'rumboGrados'),
    precisionRumboGrados: numeroNulo(fila.precisionRumboGrados, 'precisionRumboGrados'),
    principalReferencia: referencia,
  };
}

function aError(contexto: string, error: { message: string } | null): never {
  // Mensaje acotado: no se vuelca el objeto de error completo (podría incluir URL/cabeceras).
  throw new Error(`${contexto}: ${error?.message ?? 'error desconocido'}`);
}

/** Implementación sobre Supabase. Requiere un cliente con service_role (solo servidor). */
export class RepositorioSupabase implements RepositorioEta, RepositorioGpsColaborativo {
  constructor(private readonly db: SupabaseClient) {}

  async obtenerUnidad(idUnidad: number): Promise<Unidad | null> {
    const { data, error } = await this.db.from('unidades').select('*').eq('id_unidad', idUnidad).maybeSingle();
    if (error) aError('No se pudo leer la unidad', error);
    if (!data) return null;
    return {
      idUnidad: data.id_unidad,
      idRuta: data.id_ruta,
      numeroEconomico: data.numero_economico,
      estadoOperativo: ['en_ruta', 'desvio'].includes(data.estado_operativo) ? 'activa' : data.estado_operativo === 'activa' ? 'activa' : 'inactiva',
      ultimaLatitud: data.ultima_latitud,
      ultimaLongitud: data.ultima_longitud,
      ultimaVelocidadKmh: data.ultima_velocidad_kmh,
      ultimaActualizacion: data.ultima_actualizacion,
      ultimoOrigenDato: data.ultimo_origen_dato,
    };
  }

  async obtenerRutaConParadas(idRuta: number): Promise<{ ruta: Ruta; paradas: Parada[] } | null> {
    const { data: r, error: e1 } = await this.db.from('v_rutas').select('*').eq('id_ruta', idRuta).maybeSingle();
    if (e1) aError('No se pudo leer la ruta', e1);
    if (!r) return null;
    const { data: ps, error: e2 } = await this.db.from('v_paradas').select('*').eq('id_ruta', idRuta).order('orden_secuencia');
    if (e2) aError('No se pudieron leer las paradas', e2);
    const ruta: Ruta = {
      idRuta: r.id_ruta,
      numeroRuta: r.numero_ruta,
      nombre: r.nombre,
      origen: r.origen,
      destino: r.destino,
      distanciaKm: r.distancia_km,
      colorHex: r.color_hex,
      horarioInicio: r.horario_inicio,
      horarioFin: r.horario_fin,
      frecuenciaPromedioMin: r.frecuencia_promedio_min,
      activa: r.activa,
      trazado: lineStringGeoJsonACoordenadas(r.trazado_geojson),
      fuenteDatos: r.fuente_datos,
    };
    const paradas: Parada[] = (ps ?? []).map((p) => ({
      idParada: p.id_parada,
      idRuta: p.id_ruta,
      nombre: p.nombre,
      referenciaVial: p.referencia_vial,
      ordenSecuencia: p.orden_secuencia,
      esNodoTransferencia: p.es_nodo_transferencia,
      latitud: p.latitud,
      longitud: p.longitud,
    }));
    return { ruta, paradas };
  }

  async obtenerLecturasRecientes(
    idUnidad: number,
    idRuta: number,
    limite: number,
    precisionMaximaM = 50,
  ): Promise<LecturaGps[]> {
    const { data: unidad, error: errorUnidad } = await this.db
      .from('unidades')
      .select('id_ruta, estado_operativo')
      .eq('id_unidad', idUnidad)
      .maybeSingle();
    if (errorUnidad) aError('No se pudo validar la ruta actual de la unidad', errorUnidad);
    if (!unidad || unidad.id_ruta !== idRuta || !['en_ruta', 'desvio'].includes(unidad.estado_operativo)) {
      return [];
    }

    const ahora = Date.now();
    const { data, error } = await this.db
      .from('coordenadas_log')
      .select('id_log, latitud, longitud, velocidad_kmh, precision_gps_m, fecha_hora, origen_dato, conductores!inner(id_conductor,rol_gps,activo,id_unidad)')
      .eq('id_unidad', idUnidad)
      .eq('id_ruta', idRuta)
      .eq('origen_dato', 'real')
      .eq('conductores.rol_gps', 'principal')
      .eq('conductores.activo', true)
      .eq('conductores.id_unidad', idUnidad)
      .not('fecha_hora', 'is', null)
      .gt('precision_gps_m', 0)
      .lte('precision_gps_m', precisionMaximaM)
      .gte('fecha_hora', new Date(ahora - 60_000).toISOString())
      .lte('fecha_hora', new Date(ahora + 5_000).toISOString())
      .order('fecha_hora', { ascending: false })
      .limit(limite);
    if (error) aError('No se pudieron leer las lecturas', error);
    return (data ?? [])
      .map((l) => ({
        idLectura: l.id_log,
        latitud: l.latitud,
        longitud: l.longitud,
        velocidadKmh: l.velocidad_kmh,
        precisionM: l.precision_gps_m,
        timestampMs: new Date(l.fecha_hora).getTime(),
        origen: l.origen_dato,
      }))
      .reverse();
  }

  async obtenerRecorridosDireccionales(idRuta: number): Promise<RecorridoDireccional[]> {
    const { data: recorridos, error: errorRecorridos } = await this.db
      .from('v_recorridos')
      .select('id_recorrido, id_ruta, sentido, terminal_origen_geojson, terminal_destino_geojson, trazado_geojson')
      .eq('id_ruta', idRuta)
      .eq('activo', true);
    if (errorRecorridos) aError('No se pudieron leer los recorridos direccionales', errorRecorridos);
    if (!recorridos?.length) return [];

    const ids = recorridos.map((r) => r.id_recorrido);
    const { data: paradas, error: errorParadas } = await this.db
      .from('v_recorrido_paradas')
      .select('id_recorrido, id_parada, id_ruta, nombre, referencia_vial, orden_secuencia, es_nodo_transferencia, ubicacion_geojson')
      .in('id_recorrido', ids)
      .order('orden_secuencia');
    if (errorParadas) aError('No se pudieron leer las paradas por sentido', errorParadas);

    return recorridos.map((r) => {
      const origen = puntoGeoJsonACoordenada(r.terminal_origen_geojson);
      const destino = puntoGeoJsonACoordenada(r.terminal_destino_geojson);
      const trazado = lineStringGeoJsonACoordenadas(r.trazado_geojson);
      if (!origen || !destino || trazado.length < 2 ||
          !['ida', 'vuelta'].includes(r.sentido)) {
        throw new Error(`El recorrido ${r.id_recorrido} tiene geometría o sentido inválido.`);
      }
      return {
        idRecorrido: r.id_recorrido,
        idRuta: r.id_ruta,
        sentido: r.sentido,
        terminalOrigen: origen,
        terminalDestino: destino,
        trazado,
        paradas: (paradas ?? []).flatMap((fila) => {
          if (fila.id_recorrido !== r.id_recorrido) return [];
          const ubicacion = puntoGeoJsonACoordenada(fila.ubicacion_geojson);
          if (!ubicacion) throw new Error(`Parada inválida en recorrido ${r.id_recorrido}.`);
          return [{
            idParada: numero(fila.id_parada, 'id_parada'),
            idRuta: numero(fila.id_ruta, 'id_ruta'),
            nombre: String(fila.nombre),
            referenciaVial: typeof fila.referencia_vial === 'string' ? fila.referencia_vial : null,
            ordenSecuencia: numero(fila.orden_secuencia, 'orden_secuencia'),
            esNodoTransferencia: fila.es_nodo_transferencia === true,
            ...ubicacion,
          }];
        }),
      };
    });
  }

  async obtenerEstadoRecorrido(idUnidad: number): Promise<EstadoRecorridoOperativo | null> {
    const { data, error } = await this.db
      .from('unidad_recorrido_estado')
      .select('*')
      .eq('id_unidad', idUnidad)
      .maybeSingle();
    if (error) aError('No se pudo leer el estado persistido del recorrido', error);
    if (!data) return null;
    return {
      idUnidad: data.id_unidad,
      idRuta: data.id_ruta,
      idRecorrido: data.id_recorrido,
      sentido: data.sentido,
      estado: data.estado,
      idCiclo: data.id_ciclo_operativo,
      progresoM: data.progreso_m === null ? null : Number(data.progreso_m),
      ultimaLecturaId: data.ultima_lectura_id,
      actualizadoEn: data.actualizado_en,
      estadoConfirmado: data.estado_confirmado,
      lecturasCompatibles: data.lecturas_compatibles,
      lecturasTerminales: data.lecturas_terminales,
      lecturasSalida: data.lecturas_salida,
    };
  }

  async guardarEstadoRecorrido(estado: EstadoRecorridoOperativo): Promise<boolean> {
    const { data, error } = await this.db.rpc('guardar_estado_recorrido', {
      p_estado: {
        id_unidad: estado.idUnidad,
        id_ruta: estado.idRuta,
        id_recorrido: estado.idRecorrido,
        sentido: estado.sentido,
        estado: estado.estado,
        id_ciclo_operativo: estado.idCiclo,
        progreso_m: estado.progresoM,
        ultima_lectura_id: estado.ultimaLecturaId,
        actualizado_en: estado.actualizadoEn,
        estado_confirmado: estado.estadoConfirmado,
        lecturas_compatibles: estado.lecturasCompatibles,
        lecturas_terminales: estado.lecturasTerminales,
        lecturas_salida: estado.lecturasSalida,
      },
    });
    if (error) aError('No se pudo persistir el estado del recorrido', error);
    if (typeof data !== 'boolean') {
      throw new Error('La RPC de estado de recorrido devolvió una respuesta inválida.');
    }
    return data;
  }

  async listarUnidadesActivas(): Promise<number[]> {
    const { data, error } = await this.db
      .from('unidades')
      .select('id_unidad')
      .in('estado_operativo', ['en_ruta', 'desvio']);
    if (error) aError('No se pudieron consultar las unidades activas', error);
    return (data ?? []).map((r) => numero(r.id_unidad, 'id_unidad'));
  }

  async guardarEstimacion(e: NuevaEstimacion): Promise<void> {
    const { error } = await this.db.from('estimaciones_eta').insert({
      id_unidad: e.idUnidad,
      id_ruta: e.idRuta,
      id_recorrido: e.idRecorrido,
      id_ciclo_operativo: e.idCicloOperativo,
      id_parada_objetivo: e.idParadaObjetivo,
      distancia_restante_m: Math.round(e.distanciaRestanteM * 100) / 100,
      velocidad_suavizada_kmh: e.velocidadSuavizadaKmh === null ? null : Math.round(e.velocidadSuavizadaKmh * 100) / 100,
      condicion_trafico: e.condicionTrafico === 'denso'
        ? 'congestion_alta'
        : e.condicionTrafico,
      fuente_calculo: {
        osrm: 'OSRM',
        google_distance_matrix: 'Google_Distance_Matrix',
        respaldo_ruta: 'PostGIS_Base',
      }[e.fuenteCalculo],
      eta_estimado_min: Math.round(e.etaEstimadoMin * 100) / 100,
      latencia_respuesta_ms: Math.round(e.latenciaRespuestaMs),
      es_simulado: e.esSimulado,
      origen_dato: e.esSimulado ? 'simulado' : 'real',
    });
    if (error) aError('No se pudo guardar la estimación', error);
  }

  async obtenerLoteGpsColaborativo(idUnidad: number): Promise<LoteGpsColaborativo> {
    const { data, error } = await this.db.rpc('gps_colaboracion_worker_lote', {
      p_id_unidad: idUnidad,
    });
    if (error) aError('No se pudo consultar el lote GPS colaborativo', error);
    const lote = registro(data);
    if (!lote || typeof lote.habilitada !== 'boolean') {
      throw new Error('La RPC de lote GPS colaborativo devolvió una respuesta inválida.');
    }
    const filas = lote.observaciones;
    if (filas !== undefined && !Array.isArray(filas)) {
      throw new Error('La RPC de lote GPS colaborativo devolvió observaciones inválidas.');
    }
    return {
      habilitada: lote.habilitada,
      principal: posicionPrincipal(lote.principal),
      anterior: posicionConsolidada(lote.anterior),
      observaciones: (filas ?? []).map(observacionColaborativa),
    };
  }

  async guardarPosicionGpsColaborativa(
    principal: PosicionGpsPrincipal,
    resultado: ResultadoFusionGps,
    firma: string,
  ): Promise<number | null> {
    if (!resultado.posicion) {
      throw new Error('No se puede guardar una fusión sin posición de evaluación.');
    }
    const { data, error } = await this.db.rpc('gps_colaboracion_guardar_evaluacion', {
      p_evaluacion: {
        id_unidad: principal.idUnidad,
        id_ruta: principal.idRuta,
        id_log_principal: principal.idLectura,
        latitud: resultado.posicion.latitud,
        longitud: resultado.posicion.longitud,
        peso_principal: resultado.pesoPrincipal,
        peso_colaborativo: resultado.pesoColaborativo,
        observaciones_compatibles: resultado.observacionesCompatibles,
        estado: resultado.estado,
        motivo: resultado.motivo ?? null,
        ids_observaciones: resultado.observacionesUtilizadas,
        ids_lecturas_principales: resultado.lecturasPrincipalesUtilizadas,
        conjunto_firma: firma,
      },
    });
    if (error) aError('No se pudo guardar la posición experimental', error);
    const respuesta = registro(data);
    if (!respuesta || typeof respuesta.guardada !== 'boolean') {
      throw new Error('La RPC de evaluación GPS devolvió una respuesta inválida.');
    }
    if (!respuesta.guardada) return null;
    return numero(respuesta.id_posicion, 'id_posicion');
  }

  async guardarEtaGpsColaborativa(entrada: {
    idPosicion: number;
    idUnidad: number;
    idRuta: number;
    idParada: number;
    referenciaEn: Date;
    etaPrincipalMin: number | null;
    etaConsolidadaMin: number | null;
  }): Promise<void> {
    const { data, error } = await this.db.rpc('gps_colaboracion_guardar_eta_evaluacion', {
      p_eta: {
        id_posicion: entrada.idPosicion,
        id_unidad: entrada.idUnidad,
        id_ruta: entrada.idRuta,
        id_parada: entrada.idParada,
        referencia_en: entrada.referenciaEn.toISOString(),
        eta_principal_min: entrada.etaPrincipalMin,
        eta_consolidada_min: entrada.etaConsolidadaMin,
      },
    });
    if (error) aError('No se pudo guardar el ETA experimental', error);
    if (typeof data !== 'boolean') {
      throw new Error('La RPC de ETA experimental devolvió una respuesta inválida.');
    }
  }

  async obtenerObservaciones(idRuta?: number): Promise<ObservacionEta[]> {
    let q = this.db
      .from('estimaciones_eta')
      .select('eta_estimado_min, tiempo_real_min, es_simulado, origen_dato, unidades!inner(id_ruta)')
      .not('tiempo_real_min', 'is', null)
      .eq('origen_dato', 'real')
      .eq('es_simulado', false);
    if (idRuta !== undefined) q = q.eq('unidades.id_ruta', idRuta);
    const { data, error } = await q;
    if (error) aError('No se pudieron leer las observaciones', error);
    return (data ?? []).map((o) => ({
      etaEstimadoMin: Number(o.eta_estimado_min),
      tiempoRealMin: o.tiempo_real_min === null ? null : Number(o.tiempo_real_min),
    }));
  }
}

function puntoGeoJsonACoordenada(valor: unknown): { latitud: number; longitud: number } | null {
  const punto = registro(valor);
  const coordenadas = punto?.coordinates;
  if (!Array.isArray(coordenadas) || coordenadas.length < 2 ||
      typeof coordenadas[0] !== 'number' || typeof coordenadas[1] !== 'number') {
    return null;
  }
  return { latitud: coordenadas[1], longitud: coordenadas[0] };
}
