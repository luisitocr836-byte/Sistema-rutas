import { createHash } from 'node:crypto';
import {
  calcularEta,
  fusionarGpsColaborativo,
  seleccionarSiguienteParada,
  type RecorridoDireccional,
  type LecturaGps,
  type ProveedorRuteo,
} from '../core';
import type { RepositorioGpsColaborativo, RepositorioEta } from './repositorio';

export interface OpcionesServicioGpsColaborativo {
  proveedor: ProveedorRuteo | null;
  configEta: Parameters<typeof calcularEta>[0]['config'];
  lecturasParaSuavizado: number;
  ahora?: () => Date;
  log?: (mensaje: string) => void;
}

export class ServicioGpsColaborativo {
  private readonly ahora: () => Date;
  private readonly log: (mensaje: string) => void;

  constructor(
    private readonly repo: RepositorioGpsColaborativo & RepositorioEta,
    private readonly opciones: OpcionesServicioGpsColaborativo,
  ) {
    this.ahora = opciones.ahora ?? (() => new Date());
    this.log = opciones.log ?? (() => undefined);
  }

  async procesarUnidad(idUnidad: number): Promise<void> {
    const lote = await this.repo.obtenerLoteGpsColaborativo(idUnidad);
    if (!lote.habilitada || !lote.principal) return;
    const principal = lote.principal;
    if (principal.idUnidad !== idUnidad) {
      throw new Error('RPC colaborativa devolvió una unidad principal distinta.');
    }

    const estadoRecorrido = await this.repo.obtenerEstadoRecorrido(idUnidad);
    if (!estadoRecorrido ||
        estadoRecorrido.idRuta !== principal.idRuta ||
        estadoRecorrido.estado === 'indeterminado' ||
        (estadoRecorrido.estado !== 'ida' && estadoRecorrido.estado !== 'vuelta') ||
        estadoRecorrido.idRecorrido === null) {
      this.log(`[gps-colaborativo unidad ${idUnidad}] sentido no confirmado; se conserva GPS principal.`);
      return;
    }
    const recorridos = await this.repo.obtenerRecorridosDireccionales(principal.idRuta);
    const recorrido = recorridos.find((r) =>
      r.idRecorrido === estadoRecorrido.idRecorrido &&
      r.sentido === estadoRecorrido.sentido);
    if (!recorrido) {
      this.log(`[gps-colaborativo unidad ${idUnidad}] trazado direccional no disponible; se conserva GPS principal.`);
      return;
    }

    const ahoraMs = this.ahora().getTime();
    const resultado = fusionarGpsColaborativo({
      principal,
      observaciones: lote.observaciones,
      ahoraMs,
      trazado: recorrido.trazado,
      anterior: lote.anterior,
    });
    if (!resultado.posicion || resultado.estado === 'principal_invalido') {
      this.log(
        `[gps-colaborativo unidad ${idUnidad} lectura ${principal.idLectura}] ` +
        `rechazado: ${resultado.motivo ?? 'principal inválido'}`,
      );
      return;
    }

    const firma = createHash('sha256')
      .update([
        principal.idUnidad,
        principal.idRuta,
        principal.idLectura,
        ...lote.observaciones.map((o) => o.idObservacion).sort((a, b) => a - b),
      ].join(':'))
      .digest('hex');
    const idPosicion = await this.repo.guardarPosicionGpsColaborativa(
      principal,
      resultado,
      firma,
    );
    if (idPosicion === null) return;

    if (resultado.estado === 'principal_solo') {
      this.log(
        `[gps-colaborativo unidad ${idUnidad} lectura ${principal.idLectura}] ` +
        `sin fusión: ${resultado.motivo ?? 'evidencia insuficiente'}`,
      );
    } else {
      this.log(
        `[gps-colaborativo unidad ${idUnidad} lectura ${principal.idLectura}] ` +
        `evaluación guardada; observaciones=${resultado.observacionesCompatibles}`,
      );
    }

    await this.evaluarEta(principal, resultado.posicion, idPosicion, recorrido);
  }

  private async evaluarEta(
    principal: NonNullable<Awaited<ReturnType<RepositorioGpsColaborativo['obtenerLoteGpsColaborativo']>>['principal']>,
    consolidada: NonNullable<ReturnType<typeof fusionarGpsColaborativo>['posicion']>,
    idPosicion: number,
    recorrido: RecorridoDireccional,
  ): Promise<void> {
    const candidata = seleccionarSiguienteParada(
      recorrido.trazado,
      recorrido.paradas,
      principal,
    );
    if (!candidata) return;

    const lecturas = await this.repo.obtenerLecturasRecientes(
      principal.idUnidad,
      principal.idRuta,
      this.opciones.lecturasParaSuavizado,
      this.opciones.configEta?.velocidad.precisionMaximaM ?? 20,
    );
    const historial = prepararHistorial(lecturas, principal);
    if (historial.length === 0) return;
    const principalLecturas = historial;
    const ultima = principalLecturas[principalLecturas.length - 1];
    const colaborativaLecturas = [
      ...principalLecturas.slice(0, -1),
      {
        ...ultima,
        latitud: consolidada.latitud,
        longitud: consolidada.longitud,
        timestampMs: principal.timestampMs,
      },
    ];
    const ahoraMs = principal.timestampMs;
    const [etaPrincipal, etaConsolidada] = await Promise.all([
      calcularEta({
        lecturas: principalLecturas,
        trazado: recorrido.trazado,
        paradas: recorrido.paradas,
        idParadaObjetivo: candidata.parada.idParada,
        proveedor: this.opciones.proveedor,
        ahoraMs,
        config: this.opciones.configEta,
      }),
      calcularEta({
        lecturas: colaborativaLecturas,
        trazado: recorrido.trazado,
        paradas: recorrido.paradas,
        idParadaObjetivo: candidata.parada.idParada,
        proveedor: this.opciones.proveedor,
        ahoraMs,
        config: this.opciones.configEta,
      }),
    ]);
    await this.repo.guardarEtaGpsColaborativa({
      idPosicion,
      idUnidad: principal.idUnidad,
      idRuta: principal.idRuta,
      idParada: candidata.parada.idParada,
      referenciaEn: new Date(principal.timestampMs),
      etaPrincipalMin: etaPrincipal.estado === 'ok' ? etaPrincipal.etaMin! : null,
      etaConsolidadaMin: etaConsolidada.estado === 'ok' ? etaConsolidada.etaMin! : null,
    });
    if (etaPrincipal.estado !== 'ok' || etaConsolidada.estado !== 'ok') {
      this.log(
        `[gps-colaborativo unidad ${principal.idUnidad} parada ${candidata.parada.idParada}] ` +
        `ETA experimental no disponible: principal=${etaPrincipal.estado}, ` +
        `consolidada=${etaConsolidada.estado}`,
      );
    }
  }
}

function prepararHistorial(
  lecturas: LecturaGps[],
  principal: {
    latitud: number;
    longitud: number;
    timestampMs: number;
    precisionM: number | null;
    velocidadKmh: number | null;
  },
): LecturaGps[] {
  const historial = lecturas
    .filter((l) =>
      l.origen === 'real' &&
      Number.isFinite(l.timestampMs) &&
      l.timestampMs <= principal.timestampMs &&
      l.timestampMs >= principal.timestampMs - 60_000)
    .sort((a, b) => a.timestampMs - b.timestampMs);
  if (historial.length === 0 ||
      historial[historial.length - 1].timestampMs !== principal.timestampMs) {
    historial.push({
      latitud: principal.latitud,
      longitud: principal.longitud,
      timestampMs: principal.timestampMs,
      precisionM: principal.precisionM,
      velocidadKmh: principal.velocidadKmh,
      origen: 'real',
    });
  }
  return historial;
}
