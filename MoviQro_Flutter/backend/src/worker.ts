/**
 * Worker ETA (proceso de servidor).
 * Escucha por Supabase Realtime los INSERT en coordenadas_log y, por cada lectura, calcula y guarda
 * el ETA de la unidad (ServicioEta). Usa la clave service_role: ejecutar SOLO en un servidor de confianza.
 *
 *   cp ../.env.example .env   (completar SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY)
 *   npm run worker
 */
import 'dotenv/config';
import { createClient } from '@supabase/supabase-js';
import { cargarConfigWorker, crearProveedor } from './config';
import { RepositorioSupabase } from './repositorio';
import { ServicioGpsColaborativo } from './servicioGpsColaborativo';
import { ServicioEta } from './servicioEta';

const log = (m: string) => console.log(`${new Date().toISOString()} ${m}`);

async function main() {
  const cfg = cargarConfigWorker(process.env);
  const db = createClient(cfg.supabaseUrl, cfg.supabaseServiceRoleKey, { auth: { persistSession: false } });
  const repositorio = new RepositorioSupabase(db);
  const proveedor = crearProveedor(cfg);
  const servicio = new ServicioEta(repositorio, {
    proveedor,
    config: cfg.eta,
    configRecorrido: cfg.recorrido,
    intervaloMinimoS: cfg.intervaloMinimoS,
    lecturasParaSuavizado: cfg.lecturasParaSuavizado,
    log,
  });
  const servicioGpsColaborativo = new ServicioGpsColaborativo(repositorio, {
    proveedor,
    configEta: cfg.eta,
    lecturasParaSuavizado: cfg.lecturasParaSuavizado,
    log,
  });

  // Cola simple por unidad para no procesar dos lecturas de la misma unidad a la vez.
  const enCurso = new Set<number>();
  const procesarUnidad = async (idUnidad: number) => {
    if (!Number.isInteger(idUnidad) || enCurso.has(idUnidad)) return;
    enCurso.add(idUnidad);
    try {
      const r = await servicio.procesarUnidad(idUnidad);
      if (r.estado !== 'omitido_por_intervalo') log(`[unidad ${idUnidad}] ${r.estado}: ${r.detalle}`);
      if (r.llegadasRegistradas > 0) log(`[unidad ${idUnidad}] llegada registrada en ${r.llegadasRegistradas} estimación(es).`);
    } catch (e) {
      log(`[unidad ${idUnidad}] ERROR ETA: ${e instanceof Error ? e.message : String(e)}`);
    }
    try {
      await servicioGpsColaborativo.procesarUnidad(idUnidad);
    } catch (e) {
      log(`[unidad ${idUnidad}] ERROR módulo GPS colaborativo: ${e instanceof Error ? e.message : String(e)}`);
    } finally {
      enCurso.delete(idUnidad);
    }
  };

  const canal = db
    .channel('worker-eta')
    .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'coordenadas_log' }, (payload) => {
      if ((payload.new as { origen_dato?: string }).origen_dato !== 'real') return;
      const idUnidad = Number((payload.new as { id_unidad?: unknown }).id_unidad);
      void procesarUnidad(idUnidad);
    })
    .subscribe((estado, err) => {
      log(`Canal Realtime: ${estado}${err ? ` (${err.message})` : ''}`);
    });

  const temporizadorRetencion = setInterval(() => {
    void Promise.resolve(db.rpc('gps_colaboracion_purgar'))
      .then(({ error }) => {
        if (error) log(`ERROR retención GPS colaborativa: ${error.message}`);
      })
      .catch((error: unknown) => {
        log(`ERROR retención GPS colaborativa: ${error instanceof Error ? error.message : String(error)}`);
      });
  }, 60 * 60 * 1000);

  const salir = async () => {
    log('Cerrando worker…');
    clearInterval(temporizadorRetencion);
    await db.removeChannel(canal);
    process.exit(0);
  };
  process.on('SIGINT', salir);
  process.on('SIGTERM', salir);
  log(`Worker ETA iniciado. Proveedor: ${cfg.proveedor}.`);
  const activas = await repositorio.listarUnidadesActivas();
  await Promise.all(activas.map((idUnidad) => procesarUnidad(idUnidad)));
  log(`Recuperación inicial procesada: ${activas.length} unidad(es) activa(s).`);
}

main().catch((e) => {
  console.error(`No se pudo iniciar el worker: ${e instanceof Error ? e.message : String(e)}`);
  process.exit(1);
});
