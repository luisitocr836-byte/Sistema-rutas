begin;
set local search_path = public, extensions;
create schema if not exists moviqro_privado;
revoke all on schema moviqro_privado from public, anon, authenticated;
-- No se crean tablas. Columnas de compatibilidad y procedencia.
alter table public.unidades add column if not exists ultimo_origen_dato text;
alter table public.unidades drop constraint if exists unidades_estado_operativo_check;
alter table public.unidades add constraint unidades_estado_operativo_check
  check (estado_operativo in ('activa','inactiva','mantenimiento','en_ruta','desvio','fuera_de_servicio'));
alter table public.coordenadas_log
  add column if not exists id_conductor integer references public.conductores(id_conductor) on delete set null,
  add column if not exists origen_dato text not null default 'desconocido',
  add column if not exists recibido_en timestamptz not null default now(),
  add column if not exists gps_rol text not null default 'historico',
  add column if not exists gps_usuario uuid,
  add column if not exists gps_lat_base double precision,
  add column if not exists gps_lon_base double precision;
alter table public.coordenadas_log alter column origen_dato set default 'desconocido';
alter table public.coordenadas_log drop constraint if exists coordenadas_log_origen_dato_check;
alter table public.coordenadas_log add constraint coordenadas_log_origen_dato_check check (origen_dato in ('real','simulado','desconocido'));
update public.coordenadas_log set origen_dato='desconocido' where gps_usuario is null and origen_dato='real';
alter table public.unidades drop constraint if exists unidades_ultimo_origen_dato_check;
alter table public.unidades add constraint unidades_ultimo_origen_dato_check check (ultimo_origen_dato is null or ultimo_origen_dato in ('real','simulado','desconocido'));
alter table public.unidades alter column ultimo_origen_dato set default 'desconocido';
update public.unidades u set ultimo_origen_dato='desconocido'
 where u.ultimo_origen_dato='real'
   and not exists (select 1 from public.coordenadas_log l where l.id_unidad=u.id_unidad and l.gps_rol='principal' and l.origen_dato='real' and l.gps_usuario is not null and l.fecha_hora=u.ultima_actualizacion);
alter table public.estimaciones_eta add column if not exists es_simulado boolean not null default false, add column if not exists fecha_llegada timestamptz, add column if not exists origen_dato text not null default 'desconocido';
alter table public.estimaciones_eta alter column origen_dato set default 'desconocido';
alter table public.estimaciones_eta drop constraint if exists estimaciones_eta_origen_dato_check;
alter table public.estimaciones_eta add constraint estimaciones_eta_origen_dato_check check (origen_dato in ('real','simulado','desconocido'));
create or replace view public.v_mae_por_ruta with (security_invoker = true) as
select u.id_ruta,
       count(*) as n,
       round(avg(e.error_absoluto_min), 3) as mae_min,
       round(avg(e.error_porcentual), 3) as mape_pct,
       max(e.error_absoluto_min) as max_error_min
  from public.estimaciones_eta e
  join public.unidades u on u.id_unidad = e.id_unidad
 where e.tiempo_real_min is not null
   and e.origen_dato = 'real'
   and not e.es_simulado
 group by u.id_ruta;

create or replace function public.fn_mae(
  p_id_ruta integer default null,
  p_desde timestamptz default null,
  p_incluir_simulados boolean default false
)
returns table (n bigint, mae_min numeric, mape_pct numeric, max_error_min numeric)
language sql stable
set search_path = public, extensions
as $$
  select count(*)::bigint,
         round(avg(e.error_absoluto_min), 3),
         round(avg(e.error_porcentual), 3),
         max(e.error_absoluto_min)
    from public.estimaciones_eta e
    join public.unidades u on u.id_unidad = e.id_unidad
   where e.tiempo_real_min is not null
     and (e.origen_dato = 'real' or (p_incluir_simulados and e.origen_dato = 'simulado'))
     and (p_incluir_simulados or not e.es_simulado)
     and (p_id_ruta is null or u.id_ruta = p_id_ruta)
     and (p_desde is null or e.fecha_calculo >= p_desde);
$$;
alter table public.rutas add column if not exists fuente_datos text;
alter table public.paradas add column if not exists fuente_datos text;
alter table public.incidencias_viales add column if not exists fuente_datos text;
create index if not exists gps_v2_log_idx on public.coordenadas_log(id_unidad,gps_rol,fecha_hora desc);
-- =====================================================================
-- MoviQro · Migración 003 · Funciones espaciales y triggers
-- =====================================================================
set search_path = public, extensions;

-- ---------------------------------------------------------------------
-- actualizado_en de rutas
-- ---------------------------------------------------------------------
create or replace function public.fn_tocar_actualizado_en()
returns trigger language plpgsql
set search_path = public, extensions
as $$
begin
  new.actualizado_en := now();
  return new;
end;
$$;

drop trigger if exists trg_rutas_actualizado on public.rutas;
create trigger trg_rutas_actualizado before update on public.rutas
  for each row execute function public.fn_tocar_actualizado_en();

-- ---------------------------------------------------------------------
-- coordenadas_log: validación y cálculo de geometría antes de insertar
-- ---------------------------------------------------------------------
create or replace function public.fn_coordenadas_antes_insertar()
returns trigger language plpgsql
set search_path = public, extensions
as $$
declare
  v_ruta integer;
begin
  -- No se aceptan marcas de tiempo en el futuro (tolerancia 5 min por desfase de reloj).
  if new.fecha_hora > now() + interval '5 minutes' then
    raise exception 'fecha_hora en el futuro (%).', new.fecha_hora using errcode = '22023';
  end if;

  if not (new.origen_dato = 'simulado' and current_user in ('postgres', 'service_role'))
     and (new.origen_dato is distinct from 'real'
       or new.gps_rol is distinct from 'principal'
       or new.gps_usuario is null
       or new.id_conductor is null) then
    raise exception 'Solo telemetría GPS principal autorizada';
  end if;
  -- Orden PostGIS: (longitud, latitud).
  new.punto_geom := ST_SetSRID(ST_MakePoint(new.longitud, new.latitud), 4326);

  -- Si no se envió la ruta, se toma la asignada a la unidad.
  if new.id_ruta is null then
    select u.id_ruta into v_ruta from public.unidades u where u.id_unidad = new.id_unidad;
    new.id_ruta := v_ruta;
  end if;

  new.recibido_en := now();
  new.latencia_transmision_ms :=
    greatest(0, (extract(epoch from (new.recibido_en - new.fecha_hora)) * 1000)::integer);

  return new;
end;
$$;

drop trigger if exists trg_coordenadas_antes on public.coordenadas_log;
create trigger trg_coordenadas_antes before insert on public.coordenadas_log
  for each row execute function public.fn_coordenadas_antes_insertar();

-- ---------------------------------------------------------------------
-- coordenadas_log → unidades.ultima_* (solo si el registro es más reciente)
-- security definer: el transmisor no tiene permiso de UPDATE sobre unidades.
-- ---------------------------------------------------------------------
create or replace function public.fn_coordenadas_despues_insertar()
returns trigger language plpgsql security definer
set search_path = public, extensions
as $$
begin
  if new.gps_rol <> 'principal' or new.origen_dato <> 'real' then return new; end if;
  update public.unidades u
     set ultima_latitud       = new.latitud,
         ultima_longitud      = new.longitud,
         ultima_velocidad_kmh = new.velocidad_kmh,
         ultima_posicion      = new.punto_geom,
         ultima_actualizacion = new.fecha_hora,
         ultimo_origen_dato   = new.origen_dato
   where u.id_unidad = new.id_unidad
     and (u.ultima_actualizacion is null or u.ultima_actualizacion <= new.fecha_hora);
  return new;
end;
$$;

drop trigger if exists trg_coordenadas_despues on public.coordenadas_log;
create trigger trg_coordenadas_despues after insert on public.coordenadas_log
  for each row execute function public.fn_coordenadas_despues_insertar();

-- ---------------------------------------------------------------------
-- fn_siguiente_parada: siguiente parada relevante de una unidad.
-- Proyecta la unidad y las paradas sobre el trazado (ST_LineLocatePoint) y devuelve la primera
-- parada, por orden_secuencia, que aún no se ha rebasado (tolerancia 25 m).
-- NOTA: ST_LineLocatePoint trabaja con la fracción planar del trazado; la distancia por ruta se
-- obtiene multiplicando por la longitud geodésica. La versión TypeScript (core/siguienteParada.ts)
-- calcula en metros y puede diferir en centímetros/metros; ambas son aproximaciones urbanas.
-- ---------------------------------------------------------------------
create or replace function public.fn_siguiente_parada(p_id_unidad integer)
returns table (
  id_parada integer,
  nombre varchar,
  orden_secuencia integer,
  distancia_por_ruta_m double precision,
  distancia_lineal_m double precision
)
language sql stable
set search_path = public, extensions
as $$
  with u as (
    select un.id_unidad, un.id_ruta, un.ultima_posicion as pos
      from public.unidades un
     where un.id_unidad = p_id_unidad
       and un.id_ruta is not null
       and un.ultima_posicion is not null
  ),
  r as (
    select ru.id_ruta, ru.trazado, ST_Length(ru.trazado::geography) as largo_m
      from public.rutas ru join u on u.id_ruta = ru.id_ruta
     where ST_Length(ru.trazado::geography) > 0
  ),
  base as (
    select r.largo_m, ST_LineLocatePoint(r.trazado, u.pos) as frac_unidad, u.pos, r.trazado, r.id_ruta
      from r join u on u.id_ruta = r.id_ruta
  )
  select p.id_parada,
         p.nombre,
         p.orden_secuencia,
         greatest(0, (ST_LineLocatePoint(b.trazado, p.ubicacion) - b.frac_unidad) * b.largo_m) as distancia_por_ruta_m,
         ST_DistanceSphere(b.pos, p.ubicacion) as distancia_lineal_m
    from base b
    join public.paradas p on p.id_ruta = b.id_ruta
   where ST_LineLocatePoint(b.trazado, p.ubicacion) >= b.frac_unidad - (25.0 / b.largo_m)
   order by p.orden_secuencia
   limit 1;
$$;

-- ---------------------------------------------------------------------
-- fn_rutas_cercanas: rutas cuyo trazado pasa a menos de p_radio_m metros del punto.
-- ---------------------------------------------------------------------
create or replace function public.fn_rutas_cercanas(p_latitud double precision, p_longitud double precision, p_radio_m double precision default 500)
returns table (id_ruta integer, numero_ruta varchar, nombre varchar, distancia_m double precision)
language sql stable
set search_path = public, extensions
as $$
  select r.id_ruta, r.numero_ruta, r.nombre,
         ST_Distance(r.trazado::geography, ST_SetSRID(ST_MakePoint(p_longitud, p_latitud), 4326)::geography) as distancia_m
    from public.rutas r
   where r.activa
     and p_latitud between -90 and 90 and p_longitud between -180 and 180
     and p_radio_m > 0 and p_radio_m <= 20000
     and ST_DWithin(r.trazado::geography, ST_SetSRID(ST_MakePoint(p_longitud, p_latitud), 4326)::geography, p_radio_m)
   order by distancia_m;
$$;

-- ---------------------------------------------------------------------
-- fn_registrar_llegada: registra el tiempo real observado para las estimaciones pendientes
-- de una unidad hacia una parada. tiempo_real = momento de llegada − fecha_calculo.
-- Solo para service_role (worker). Devuelve cuántas estimaciones actualizó.
-- ---------------------------------------------------------------------
create or replace function public.fn_registrar_llegada(p_id_unidad integer, p_id_parada integer, p_momento timestamptz default now())
returns integer
language plpgsql security definer
set search_path = public, extensions
as $$
declare
  v_filas integer;
begin
  update public.estimaciones_eta e
     set tiempo_real_min = greatest(0.01, round((extract(epoch from (p_momento - e.fecha_calculo)) / 60.0)::numeric, 2)),
         fecha_llegada   = p_momento
   where e.id_unidad = p_id_unidad
     and e.id_parada_objetivo = p_id_parada
     and e.tiempo_real_min is null
     and e.fecha_calculo <= p_momento
     and e.fecha_calculo >= p_momento - interval '2 hours';
  get diagnostics v_filas = row_count;
  return v_filas;
end;
$$;

-- ---------------------------------------------------------------------
-- fn_mae: Error Absoluto Medio con observaciones válidas (tiempo_real_min no nulo).
-- Por defecto EXCLUYE estimaciones simuladas: la validación de campo debe usar datos reales.
-- ---------------------------------------------------------------------
create or replace function public.fn_mae(p_id_ruta integer default null, p_desde timestamptz default null, p_incluir_simulados boolean default false)
returns table (n bigint, mae_min numeric, mape_pct numeric, max_error_min numeric)
language sql stable
set search_path = public, extensions
as $$
  select count(*)::bigint,
         round(avg(e.error_absoluto_min), 3),
         round(avg(e.error_porcentual), 3),
         max(e.error_absoluto_min)
    from public.estimaciones_eta e
    join public.unidades u on u.id_unidad = e.id_unidad
   where e.tiempo_real_min is not null
     and (p_incluir_simulados or not e.es_simulado)
     and (p_id_ruta is null or u.id_ruta = p_id_ruta)
     and (p_desde is null or e.fecha_calculo >= p_desde);
$$;

-- =====================================================================
-- MoviQro · Migración 004 · Vistas para el cliente y publicación Realtime
-- =====================================================================
set search_path = public, extensions;

-- PostgREST devuelve las columnas geometry como WKB hexadecimal; para la app se exponen
-- vistas con GeoJSON y lat/lon planos. security_invoker = true => se aplica RLS del usuario.

create or replace view public.v_rutas with (security_invoker = true) as
select r.id_ruta, r.numero_ruta, r.nombre, r.origen, r.destino, r.distancia_km, r.color_hex,
       r.horario_inicio, r.horario_fin, r.frecuencia_promedio_min, r.activa, r.fuente_datos,
       ST_AsGeoJSON(r.trazado)::jsonb as trazado_geojson,
       (select count(*) from public.paradas p where p.id_ruta = r.id_ruta)::integer as total_paradas
  from public.rutas r;

create or replace view public.v_paradas with (security_invoker = true) as
select p.id_parada, p.id_ruta, p.nombre, p.referencia_vial, p.orden_secuencia, p.es_nodo_transferencia,
       p.fuente_datos,
       ST_Y(p.ubicacion) as latitud,
       ST_X(p.ubicacion) as longitud
  from public.paradas p;

create or replace view public.v_incidencias with (security_invoker = true) as
select i.id_incidencia, i.id_ruta_afectada, i.tipo_incidencia, i.descripcion, i.retraso_estimado_min,
       i.activa, i.fecha_reporte, i.fuente_datos,
       case when i.ubicacion_incidencia is null then null else ST_Y(i.ubicacion_incidencia) end as latitud,
       case when i.ubicacion_incidencia is null then null else ST_X(i.ubicacion_incidencia) end as longitud
  from public.incidencias_viales i;

-- Resumen de validación por ruta (solo observaciones reales con tiempo observado).
create or replace view public.v_mae_por_ruta with (security_invoker = true) as
select u.id_ruta,
       count(*)                           as n,
       round(avg(e.error_absoluto_min), 3) as mae_min,
       round(avg(e.error_porcentual), 3)   as mape_pct,
       max(e.error_absoluto_min)           as max_error_min
  from public.estimaciones_eta e
  join public.unidades u on u.id_unidad = e.id_unidad
 where e.tiempo_real_min is not null and not e.es_simulado
 group by u.id_ruta;

-- ---------------------------------------------------------------------
-- Supabase Realtime: publicar cambios de unidades (posición), estimaciones y telemetría.
-- Se protege con RLS: Realtime solo entrega filas que el rol puede leer.
-- Si la publicación no existe (PostgreSQL fuera de Supabase) se omite sin error.
-- ---------------------------------------------------------------------
do $$
declare
  t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['unidades', 'estimaciones_eta', 'coordenadas_log'] loop
      if not exists (
        select 1 from pg_publication_tables
         where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t
      ) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  else
    raise notice 'Publicación supabase_realtime no encontrada: se omite la configuración de Realtime.';
  end if;
end;
$$;

-- La autorización proviene del perfil activo de conductores, no de metadata editable del cliente.
create or replace function public.gps_autorizacion()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'id_conductor', c.id_conductor,
    'nombre', c.nombre,
    'id_unidad', u.id_unidad,
    'id_ruta', u.id_ruta,
    'numero_economico', u.numero_economico,
    'numero_ruta', r.numero_ruta,
    'rol_gps', c.rol_gps,
    'dispositivo_id', c.dispositivo_id,
    'activo', c.activo
  )
  from public.conductores c
  inner join public.unidades u on u.id_unidad = c.id_unidad
  inner join public.rutas r on r.id_ruta = u.id_ruta and r.activa
  where c.auth_user_id = auth.uid()
    and c.activo
    and c.rol_gps = 'principal'
    and u.id_ruta is not null
    and u.estado_operativo in ('activa', 'en_ruta', 'desvio');
$$;
revoke all on function public.gps_autorizacion() from public,anon;
revoke all on function public.gps_autorizacion() from authenticated;
grant execute on function public.gps_autorizacion() to authenticated;
create or replace function moviqro_privado.recibir_gps(p_filas jsonb)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions
as $$
declare
  autorizacion jsonb;
  conductor public.conductores%rowtype;
  unidad public.unidades%rowtype;
  fila jsonb;
  lat double precision;
  lon double precision;
  precision_m double precision;
  velocidad double precision;
  capturada_en timestamptz;
  aceptadas integer := 0;
  publicadas integer := 0;
begin
  autorizacion := public.gps_autorizacion();
  if autorizacion is null then
    raise exception 'GPS no autorizado';
  end if;

  select * into conductor
    from public.conductores
   where id_conductor = (autorizacion->>'id_conductor')::integer
     and auth_user_id = auth.uid()
   for update;
  if not found or not conductor.activo or conductor.rol_gps <> 'principal' then
    raise exception 'Conductor no autorizado para GPS principal';
  end if;

  select * into unidad
    from public.unidades
   where id_unidad = conductor.id_unidad
   for update;
  if not found
     or unidad.id_ruta is null
     or unidad.estado_operativo not in ('activa', 'en_ruta', 'desvio') then
    raise exception 'Unidad no operativa o sin ruta asignada';
  end if;
  if not exists (
    select 1 from public.rutas
     where id_ruta = unidad.id_ruta
       and activa
  ) then
    raise exception 'La ruta asignada no está activa';
  end if;

  if jsonb_typeof(p_filas) is distinct from 'array' then
    raise exception 'Lote GPS inválido';
  end if;
  if jsonb_array_length(p_filas) > 20 then
    raise exception 'Lote GPS excede 20 lecturas';
  end if;

  for fila in
    select value from jsonb_array_elements(p_filas) order by value->>'fecha_hora'
  loop
    lat := (fila->>'latitud')::double precision;
    lon := (fila->>'longitud')::double precision;
    precision_m := (fila->>'precision_gps_m')::double precision;
    velocidad := (fila->>'velocidad_kmh')::double precision;
    capturada_en := (fila->>'fecha_hora')::timestamptz;

    if (fila->>'id_unidad')::integer is distinct from unidad.id_unidad
       or fila->>'origen_dato' is distinct from 'real' then
      raise exception 'Unidad u origen GPS inválido';
    end if;
    if lat is null
       or lon is null
       or precision_m is null
       or capturada_en is null
       or not (lat between -90 and 90 and lon between -180 and 180 and precision_m between 0.1 and 20)
       or (lat = 0 and lon = 0)
       or (velocidad is not null and not (velocidad between 0 and 110))
       or capturada_en < now() - interval '15 seconds'
       or capturada_en > now() + interval '2 seconds' then
      continue;
    end if;

    if exists (
      select 1
        from public.coordenadas_log
       where id_unidad = unidad.id_unidad
         and id_conductor = conductor.id_conductor
         and fecha_hora >= capturada_en
    ) or exists (
      select 1
        from public.coordenadas_log
       where id_unidad = unidad.id_unidad
         and gps_rol = 'principal'
         and fecha_hora >= capturada_en
    ) then
      continue;
    end if;

    insert into public.coordenadas_log (
      id_unidad,
      id_conductor,
      id_ruta,
      latitud,
      longitud,
      velocidad_kmh,
      precision_gps_m,
      punto_geom,
      fecha_hora,
      origen_dato,
      gps_rol,
      gps_usuario,
      gps_lat_base,
      gps_lon_base
    ) values (
      unidad.id_unidad,
      conductor.id_conductor,
      unidad.id_ruta,
      lat,
      lon,
      coalesce(velocidad, 0),
      precision_m,
      extensions.st_setsrid(extensions.st_makepoint(lon, lat), 4326),
      capturada_en,
      'real',
      'principal',
      auth.uid(),
      lat,
      lon
    );
    aceptadas := aceptadas + 1;
    publicadas := publicadas + 1;
  end loop;

  return jsonb_build_object(
    'aceptadas', aceptadas,
    'publicadas', publicadas,
    'descartadas', jsonb_array_length(p_filas) - aceptadas
  );
end;
$$;
revoke all on function moviqro_privado.recibir_gps(jsonb) from public, anon, authenticated;

create or replace function public.gps_recibir(p_filas jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  return moviqro_privado.recibir_gps(p_filas);
end;
$$;
revoke all on function public.gps_recibir(jsonb) from public,anon;
revoke all on function public.gps_recibir(jsonb) from authenticated;
grant execute on function public.gps_recibir(jsonb) to authenticated;
revoke insert,update,delete on public.coordenadas_log from public,anon,authenticated;
revoke update on public.unidades from public,anon,authenticated;
revoke all on function public.fn_registrar_llegada(integer,integer,timestamptz) from public,anon,authenticated;
grant execute on function public.fn_registrar_llegada(integer,integer,timestamptz) to service_role;
-- Evitar exponer muestras secundarias e identificadores a clientes públicos.
revoke select on public.coordenadas_log from public,anon,authenticated;
-- Permisos de lectura para vistas y tablas de consulta; RLS existente sigue aplicando.
grant select on public.v_rutas,public.v_paradas,public.v_incidencias to anon,authenticated,service_role;
commit;
