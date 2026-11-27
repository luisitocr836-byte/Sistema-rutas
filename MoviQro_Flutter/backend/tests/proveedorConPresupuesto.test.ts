import { describe, expect, it } from 'vitest';
import { ProveedorConCacheYPresupuesto } from '../src/proveedorConPresupuesto';
import type { ProveedorRuteo } from '../core';

function proveedorContador(): ProveedorRuteo & { llamadas: number } {
  return {
    nombre: 'google-test',
    llamadas: 0,
    async obtenerRuta(origen, destino) {
      this.llamadas++;
      return {
        distanciaM: 500,
        duracionS: 60,
        fuente: 'google_distance_matrix',
        trazado: [origen, destino],
      };
    },
  };
}

describe('ProveedorConCacheYPresupuesto', () => {
  it('reutiliza una ruta cacheada y aplica el presupuesto por minuto', async () => {
    let ahora = 1_000;
    const interno = proveedorContador();
    const protegido = new ProveedorConCacheYPresupuesto(interno, {
      cacheMs: 60_000,
      maxLlamadasPorMinuto: 1,
      ahora: () => ahora,
    });
    const origen = { latitud: 20, longitud: -100 };
    const destino = { latitud: 20.01, longitud: -100 };

    await protegido.obtenerRuta(origen, destino);
    await protegido.obtenerRuta(
      { latitud: 20.000001, longitud: -100 },
      destino,
    );
    expect(interno.llamadas).toBe(1);
    await expect(protegido.obtenerRuta(origen, {
      latitud: 20.02,
      longitud: -100,
    })).rejects.toThrow(/presupuesto/i);

    ahora += 60_001;
    await protegido.obtenerRuta(origen, { latitud: 20.02, longitud: -100 });
    expect(interno.llamadas).toBe(2);
  });

  it('coalesce llamadas concurrentes a la misma ruta', async () => {
    const interno = proveedorContador();
    const protegido = new ProveedorConCacheYPresupuesto(interno, {
      cacheMs: 1_000,
      maxLlamadasPorMinuto: 1,
    });
    const origen = { latitud: 20, longitud: -100 };
    const destino = { latitud: 20.01, longitud: -100 };
    await Promise.all([
      protegido.obtenerRuta(origen, destino),
      protegido.obtenerRuta(origen, destino),
    ]);
    expect(interno.llamadas).toBe(1);
  });
});
