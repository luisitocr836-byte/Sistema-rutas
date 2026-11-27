import type { Coordenada, ProveedorRuteo, RespuestaRuteo } from '../core';

interface EntradaCache {
  expira: number;
  respuesta: RespuestaRuteo;
}

export class ProveedorConCacheYPresupuesto implements ProveedorRuteo {
  readonly nombre: string;
  private readonly cache = new Map<string, EntradaCache>();
  private readonly enCurso = new Map<string, Promise<RespuestaRuteo>>();
  private readonly llamadas: number[] = [];

  constructor(
    private readonly proveedor: ProveedorRuteo,
    private readonly opciones: {
      cacheMs: number;
      maxLlamadasPorMinuto: number;
      ahora?: () => number;
    },
  ) {
    if (!Number.isInteger(opciones.cacheMs) || opciones.cacheMs < 0 ||
        !Number.isInteger(opciones.maxLlamadasPorMinuto) ||
        opciones.maxLlamadasPorMinuto < 1) {
      throw new Error('Límites de caché/presupuesto Google inválidos.');
    }
    this.nombre = proveedor.nombre;
  }

  async obtenerRuta(origen: Coordenada, destino: Coordenada): Promise<RespuestaRuteo> {
    const ahora = this.opciones.ahora?.() ?? Date.now();
    const clave = [
      origen.latitud.toFixed(5),
      origen.longitud.toFixed(5),
      destino.latitud.toFixed(5),
      destino.longitud.toFixed(5),
    ].join(':');
    const cacheada = this.cache.get(clave);
    if (cacheada && cacheada.expira > ahora) return cacheada.respuesta;
    const pendiente = this.enCurso.get(clave);
    if (pendiente) return pendiente;

    while (this.llamadas.length > 0 && ahora - this.llamadas[0] >= 60_000) {
      this.llamadas.shift();
    }
    if (this.llamadas.length >= this.opciones.maxLlamadasPorMinuto) {
      throw new Error('Presupuesto de llamadas Google agotado para esta ventana.');
    }
    this.llamadas.push(ahora);
    const solicitud = this.proveedor.obtenerRuta(origen, destino)
      .then((respuesta) => {
        this.cache.set(clave, {
          expira: (this.opciones.ahora?.() ?? Date.now()) + this.opciones.cacheMs,
          respuesta,
        });
        return respuesta;
      })
      .finally(() => this.enCurso.delete(clave));
    this.enCurso.set(clave, solicitud);
    return solicitud;
  }
}
