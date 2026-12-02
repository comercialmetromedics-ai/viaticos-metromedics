-- =====================================================================
--  Viáticos de campo · Metromedics S.A.S
--  Esquema de base de datos para Supabase (PostgreSQL)
--  Cómo usarlo: Supabase → SQL Editor → New query → pegar TODO → Run.
--  Se puede ejecutar una sola vez sobre un proyecto nuevo.
-- =====================================================================

-- ---------- Perfiles de usuario ----------
create table public.perfiles (
  id uuid primary key references auth.users(id) on delete cascade,
  nombre text not null,
  email text,
  rol text not null default 'tecnico' check (rol in ('tecnico','admin')),
  activo boolean not null default false,
  created_at timestamptz not null default now()
);

create or replace function public.es_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from perfiles where id = auth.uid() and rol = 'admin' and activo)
$$;

create or replace function public.es_activo() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from perfiles where id = auth.uid() and activo)
$$;

-- Al registrarse un usuario se crea su perfil (inactivo hasta que el administrador lo active)
create or replace function public.crear_perfil() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into perfiles (id, nombre, email)
  values (new.id, coalesce(nullif(trim(new.raw_user_meta_data->>'nombre'),''), split_part(new.email,'@',1)), new.email)
  on conflict (id) do nothing;
  return new;
end $$;
create trigger al_crear_usuario after insert on auth.users
  for each row execute function public.crear_perfil();

-- ---------- Catálogos ----------
create table public.ciudades (
  id serial primary key,
  nombre text not null unique,
  orden int not null default 0,
  activo boolean not null default true
);

create table public.conceptos (
  id text primary key,
  nombre text not null,
  unidad text not null default 'por gasto',
  subtipos text[] not null default '{}',
  requiere_descripcion boolean not null default false,
  por_noche boolean not null default false,
  activo boolean not null default true,
  orden int not null default 0
);

create table public.topes (
  concepto_id text not null references public.conceptos(id) on delete cascade,
  ciudad_id int not null references public.ciudades(id) on delete cascade,
  valor integer check (valor is null or valor >= 0),
  primary key (concepto_id, ciudad_id)
);

create table public.config (
  id int primary key default 1 check (id = 1),
  lim_lv time not null default '20:00',
  lim_sab time not null default '11:00',
  lim_dom time not null default '20:00',
  avisos int[] not null default '{60,15}',
  politica text not null default 'marcar' check (politica in ('marcar','bloquear')),
  zona text not null default 'America/Bogota'
);

create table public.habilitaciones (
  tecnico uuid not null references public.perfiles(id) on delete cascade,
  fecha date not null,
  creado_por uuid default auth.uid(),
  primary key (tecnico, fecha)
);

-- ---------- Órdenes de servicio ----------
create table public.ordenes (
  num text primary key check (num ~ '^[A-Z0-9][A-Z0-9-]{0,39}$'),
  cliente text not null check (length(trim(cliente)) > 1),
  ciudad_id int not null references public.ciudades(id),
  creada_por uuid references public.perfiles(id) default auth.uid(),
  responsable uuid not null references public.perfiles(id),
  created_at timestamptz not null default now()
);

-- El número inicial de la orden es único (4120-CAL-MMCS y 4120-MTO-MMCS no pueden coexistir)
create unique index ordenes_numero_unico on public.ordenes ((substring(num from '^[0-9]+')));

-- ---------- Reportes de gasto ----------
create table public.reportes (
  id bigint generated always as identity primary key,
  orden text not null references public.ordenes(num) on update cascade,
  tecnico uuid not null references public.perfiles(id) default auth.uid(),
  fecha_gasto date not null,
  enviado_at timestamptz not null default now(),
  concepto_id text not null references public.conceptos(id),
  subtipo text,
  descripcion text,
  noches int not null default 1 check (noches >= 1),
  monto integer not null check (monto > 0),
  factura_electronica boolean not null,
  soporte_path text not null,
  rut_path text,
  observaciones text,
  estado text not null default 'pendiente' check (estado in ('pendiente','aprobado','parcial','rechazado')),
  aprobado integer,
  motivo text,
  reenvios int not null default 0,
  extemporaneo boolean not null default false,
  revisado_por uuid references public.perfiles(id),
  revisado_at timestamptz,
  constraint rut_si_no_es_electronica check (factura_electronica or rut_path is not null)
);
create index on public.reportes (estado);
create index on public.reportes (tecnico);
create index on public.reportes (orden);
create index on public.reportes (fecha_gasto);

create table public.historial (
  id bigint generated always as identity primary key,
  reporte_id bigint not null references public.reportes(id) on delete cascade,
  at timestamptz not null default now(),
  usuario uuid default auth.uid(),
  texto text not null
);
create index on public.historial (reporte_id);

-- ---------- Dinero entregado ----------
create table public.consignaciones (
  id bigint generated always as identity primary key,
  orden text not null references public.ordenes(num) on update cascade,
  tecnico uuid references public.perfiles(id),
  fecha date not null,
  monto integer not null check (monto > 0),
  medio text not null default 'Transferencia',
  nota text,
  creado_por uuid default auth.uid(),
  created_at timestamptz not null default now()
);

create table public.traspasos (
  id bigint generated always as identity primary key,
  orden text not null references public.ordenes(num) on update cascade,
  de uuid not null references public.perfiles(id),
  a uuid not null references public.perfiles(id),
  fecha date not null,
  monto integer not null default 0 check (monto >= 0),
  nota text,
  creado_por uuid default auth.uid(),
  created_at timestamptz not null default now()
);

-- =====================================================================
--  Funciones de negocio
-- =====================================================================

-- Fecha de hoy en Colombia
create or replace function public.hoy_local() returns date
language sql stable set search_path = public as $$
  select (now() at time zone (select zona from config where id = 1))::date
$$;

-- Momento límite para reportar los gastos de una fecha (según el día de la semana)
create or replace function public.limite_reporte(p_fecha date) returns timestamptz
language sql stable set search_path = public as $$
  select (p_fecha + case extract(dow from p_fecha)
                      when 6 then c.lim_sab
                      when 0 then c.lim_dom
                      else c.lim_lv end) at time zone c.zona
  from config c where c.id = 1
$$;

-- Tope aplicable a un gasto (por noche en hotel)
create or replace function public.tope_de(p_concepto text, p_orden text, p_noches int) returns integer
language sql stable set search_path = public as $$
  select t.valor * case when c.por_noche then greatest(coalesce(p_noches,1),1) else 1 end
  from ordenes o
  join topes t on t.ciudad_id = o.ciudad_id and t.concepto_id = p_concepto
  join conceptos c on c.id = p_concepto
  where o.num = p_orden
$$;

-- Validación común de un gasto (concepto, descripción, tipo)
create or replace function public.validar_gasto(p_concepto text, p_subtipo text, p_descripcion text, p_fecha date) returns void
language plpgsql stable set search_path = public as $$
declare c conceptos;
begin
  select * into c from conceptos where id = p_concepto and activo;
  if not found then raise exception 'Concepto no válido'; end if;
  if c.requiere_descripcion and coalesce(trim(p_descripcion),'') = '' then
    raise exception 'Describe el gasto (%).', c.nombre; end if;
  if array_length(c.subtipos,1) > 0 and coalesce(p_subtipo,'') = '' then
    raise exception 'Selecciona el tipo de %.', lower(c.nombre); end if;
  if p_fecha > hoy_local() then raise exception 'La fecha del gasto no puede ser futura.'; end if;
end $$;

-- Antes de guardar un reporte nuevo: completa y valida
create or replace function public.antes_de_reporte() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_resp uuid; v_pol text;
begin
  if not es_activo() then raise exception 'Tu usuario no está activo.'; end if;
  new.tecnico := auth.uid();
  new.enviado_at := now();
  new.estado := 'pendiente'; new.aprobado := null; new.motivo := null;
  new.reenvios := 0; new.revisado_por := null; new.revisado_at := null;
  select responsable into v_resp from ordenes where num = new.orden;
  if v_resp is null then raise exception 'La orden % no existe.', new.orden; end if;
  if v_resp <> new.tecnico then
    raise exception 'No eres el responsable de reportar los gastos de la orden %.', new.orden; end if;
  if split_part(new.soporte_path,'/',1) <> new.tecnico::text
     or (new.rut_path is not null and split_part(new.rut_path,'/',1) <> new.tecnico::text) then
    raise exception 'Archivo de soporte no válido.'; end if;
  perform validar_gasto(new.concepto_id, new.subtipo, new.descripcion, new.fecha_gasto);
  new.extemporaneo := now() > limite_reporte(new.fecha_gasto);
  if new.extemporaneo then
    select politica into v_pol from config where id = 1;
    if v_pol = 'bloquear' and not exists (select 1 from habilitaciones where tecnico = new.tecnico and fecha = hoy_local()) then
      raise exception 'El plazo para reportar los gastos del % cerró a las %. Pide al administrador que te habilite.',
        to_char(new.fecha_gasto,'DD/MM/YYYY'), to_char(limite_reporte(new.fecha_gasto) at time zone 'America/Bogota','HH12:MI AM');
    end if;
  end if;
  return new;
end $$;
create trigger reporte_nuevo before insert on public.reportes
  for each row execute function public.antes_de_reporte();

create or replace function public.despues_de_reporte() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into historial (reporte_id, usuario, texto)
  values (new.id, new.tecnico, case when new.extemporaneo then 'Enviado (extemporáneo)' else 'Enviado' end);
  return new;
end $$;
create trigger reporte_historial after insert on public.reportes
  for each row execute function public.despues_de_reporte();

-- Técnico corrige y reenvía un reporte rechazado
create or replace function public.reenviar_reporte(
  p_id bigint, p_fecha date, p_concepto text, p_subtipo text, p_descripcion text, p_noches int,
  p_monto int, p_fe boolean, p_soporte text, p_rut text, p_obs text) returns void
language plpgsql security definer set search_path = public as $$
declare r reportes;
begin
  select * into r from reportes where id = p_id for update;
  if not found or r.tecnico <> auth.uid() then raise exception 'Reporte no encontrado.'; end if;
  if r.estado <> 'rechazado' then raise exception 'Solo se pueden corregir reportes rechazados.'; end if;
  if p_monto is null or p_monto <= 0 then raise exception 'Monto no válido.'; end if;
  if not p_fe and p_rut is null then raise exception 'Adjunta el RUT del proveedor.'; end if;
  if split_part(p_soporte,'/',1) <> auth.uid()::text or (p_rut is not null and split_part(p_rut,'/',1) <> auth.uid()::text) then
    raise exception 'Archivo de soporte no válido.'; end if;
  perform validar_gasto(p_concepto, p_subtipo, p_descripcion, p_fecha);
  update reportes set fecha_gasto = p_fecha, concepto_id = p_concepto, subtipo = nullif(p_subtipo,''),
    descripcion = nullif(trim(p_descripcion),''), noches = greatest(coalesce(p_noches,1),1), monto = p_monto,
    factura_electronica = p_fe, soporte_path = p_soporte, rut_path = case when p_fe then null else p_rut end,
    observaciones = nullif(trim(p_obs),''), estado = 'pendiente', aprobado = null, reenvios = reenvios + 1
  where id = p_id;
  insert into historial (reporte_id, texto) values (p_id, 'Corregido y reenviado');
end $$;

-- Administrador decide: aprobar | parcial | rechazar
create or replace function public.decidir_reporte(p_id bigint, p_accion text, p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
declare r reportes; v_tope int;
begin
  if not es_admin() then raise exception 'Solo el administrador puede revisar reportes.'; end if;
  select * into r from reportes where id = p_id for update;
  if not found then raise exception 'Reporte no encontrado.'; end if;
  if r.estado <> 'pendiente' then raise exception 'Este reporte ya fue revisado.'; end if;
  if p_accion = 'aprobar' then
    update reportes set estado = 'aprobado', aprobado = r.monto, motivo = null, revisado_por = auth.uid(), revisado_at = now() where id = p_id;
    insert into historial (reporte_id, texto) values (p_id, 'Aprobado');
  elsif p_accion = 'parcial' then
    v_tope := tope_de(r.concepto_id, r.orden, r.noches);
    if v_tope is null or v_tope >= r.monto then raise exception 'Este gasto no supera el tope; apruébalo completo.'; end if;
    update reportes set estado = 'parcial', aprobado = v_tope, motivo = null, revisado_por = auth.uid(), revisado_at = now() where id = p_id;
    insert into historial (reporte_id, texto) values (p_id, 'Aprobado hasta el tope: ' || v_tope);
  elsif p_accion = 'rechazar' then
    if coalesce(trim(p_motivo),'') = '' then raise exception 'Escribe el motivo del rechazo.'; end if;
    update reportes set estado = 'rechazado', aprobado = null, motivo = trim(p_motivo), revisado_por = auth.uid(), revisado_at = now() where id = p_id;
    insert into historial (reporte_id, texto) values (p_id, 'Rechazado: ' || trim(p_motivo));
  else
    raise exception 'Acción no válida.';
  end if;
end $$;

-- Las consignaciones van siempre al responsable actual de la orden
create or replace function public.antes_de_consignacion() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  select responsable into new.tecnico from ordenes where num = new.orden;
  if new.tecnico is null then raise exception 'La orden % no existe.', new.orden; end if;
  new.creado_por := auth.uid();
  return new;
end $$;
create trigger consignacion_nueva before insert on public.consignaciones
  for each row execute function public.antes_de_consignacion();

-- Cambio de responsable con traspaso de saldo
create or replace function public.cambiar_responsable(p_orden text, p_nuevo uuid, p_monto int, p_fecha date, p_nota text) returns void
language plpgsql security definer set search_path = public as $$
declare v_actual uuid;
begin
  if not es_admin() then raise exception 'Solo el administrador puede cambiar el responsable.'; end if;
  select responsable into v_actual from ordenes where num = p_orden for update;
  if v_actual is null then raise exception 'La orden no existe.'; end if;
  if v_actual = p_nuevo then raise exception 'El nuevo responsable debe ser distinto al actual.'; end if;
  if not exists (select 1 from perfiles where id = p_nuevo and activo) then raise exception 'El técnico no está activo.'; end if;
  insert into traspasos (orden, de, a, fecha, monto, nota, creado_por)
  values (p_orden, v_actual, p_nuevo, coalesce(p_fecha, hoy_local()), greatest(coalesce(p_monto,0),0), nullif(trim(p_nota),''), auth.uid());
  update ordenes set responsable = p_nuevo where num = p_orden;
end $$;

-- Anular un traspaso (si la orden sigue con quien lo recibió, vuelve al anterior)
create or replace function public.anular_traspaso(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare t traspasos;
begin
  if not es_admin() then raise exception 'Solo el administrador.'; end if;
  delete from traspasos where id = p_id returning * into t;
  if not found then raise exception 'Traspaso no encontrado.'; end if;
  update ordenes set responsable = t.de where num = t.orden and responsable = t.a;
end $$;

-- Saldos por orden y técnico
create or replace view public.saldos with (security_invoker = true) as
with pares as (
  select orden, tecnico from consignaciones
  union select orden, tecnico from reportes
  union select orden, de from traspasos
  union select orden, a from traspasos
  union select num, responsable from ordenes
)
select p.orden, p.tecnico,
  coalesce((select sum(monto) from consignaciones c where c.orden = p.orden and c.tecnico = p.tecnico),0)::int as consignado,
  coalesce((select sum(monto) from traspasos t where t.orden = p.orden and t.a = p.tecnico),0)::int as traspaso_recibido,
  coalesce((select sum(monto) from traspasos t where t.orden = p.orden and t.de = p.tecnico),0)::int as traspaso_entregado,
  coalesce((select sum(monto) from reportes r where r.orden = p.orden and r.tecnico = p.tecnico),0)::int as reportado,
  coalesce((select sum(aprobado) from reportes r where r.orden = p.orden and r.tecnico = p.tecnico),0)::int as aprobado,
  coalesce((select sum(monto) from reportes r where r.orden = p.orden and r.tecnico = p.tecnico and r.estado = 'pendiente'),0)::int as por_revisar,
  coalesce((select sum(monto) from reportes r where r.orden = p.orden and r.tecnico = p.tecnico and r.estado = 'rechazado'),0)::int as rechazado,
  (select o.responsable = p.tecnico from ordenes o where o.num = p.orden) as es_responsable
from pares p
where p.tecnico = auth.uid() or es_admin();

-- =====================================================================
--  Seguridad (Row Level Security)
-- =====================================================================
alter table public.perfiles enable row level security;
alter table public.ciudades enable row level security;
alter table public.conceptos enable row level security;
alter table public.topes enable row level security;
alter table public.config enable row level security;
alter table public.habilitaciones enable row level security;
alter table public.ordenes enable row level security;
alter table public.reportes enable row level security;
alter table public.historial enable row level security;
alter table public.consignaciones enable row level security;
alter table public.traspasos enable row level security;

create policy "ver perfiles" on public.perfiles for select to authenticated using (true);
create policy "admin edita perfiles" on public.perfiles for update to authenticated using (es_admin()) with check (es_admin());

create policy "ver ciudades" on public.ciudades for select to authenticated using (true);
create policy "admin ciudades" on public.ciudades for all to authenticated using (es_admin()) with check (es_admin());
create policy "ver conceptos" on public.conceptos for select to authenticated using (true);
create policy "admin conceptos" on public.conceptos for all to authenticated using (es_admin()) with check (es_admin());
create policy "ver topes" on public.topes for select to authenticated using (true);
create policy "admin topes" on public.topes for all to authenticated using (es_admin()) with check (es_admin());
create policy "ver config" on public.config for select to authenticated using (true);
create policy "admin config" on public.config for update to authenticated using (es_admin()) with check (es_admin());

create policy "ver habilitaciones" on public.habilitaciones for select to authenticated using (tecnico = auth.uid() or es_admin());
create policy "admin habilitaciones" on public.habilitaciones for all to authenticated using (es_admin()) with check (es_admin());

create policy "ver ordenes" on public.ordenes for select to authenticated using (es_activo());
create policy "crear orden" on public.ordenes for insert to authenticated
  with check (es_activo() and creada_por = auth.uid() and responsable = auth.uid());
create policy "admin ordenes" on public.ordenes for update to authenticated using (es_admin()) with check (es_admin());

create policy "ver reportes" on public.reportes for select to authenticated using (tecnico = auth.uid() or es_admin());
create policy "crear reporte" on public.reportes for insert to authenticated with check (es_activo());
create policy "admin borra reportes" on public.reportes for delete to authenticated using (es_admin());

create policy "ver historial" on public.historial for select to authenticated
  using (exists (select 1 from reportes r where r.id = reporte_id));

create policy "ver consignaciones" on public.consignaciones for select to authenticated using (tecnico = auth.uid() or es_admin());
create policy "admin consignaciones" on public.consignaciones for insert to authenticated with check (es_admin());
create policy "admin anula consignaciones" on public.consignaciones for delete to authenticated using (es_admin());

create policy "ver traspasos" on public.traspasos for select to authenticated using (de = auth.uid() or a = auth.uid() or es_admin());

-- Permisos explícitos para la API (no dependen de la configuración del proyecto)
grant usage on schema public to authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant usage, select on all sequences in schema public to authenticated;
grant execute on all functions in schema public to authenticated;
revoke all on all tables in schema public from anon;
revoke execute on all functions in schema public from anon;

-- ---------- Archivos (facturas y RUT) ----------
insert into storage.buckets (id, name, public) values ('soportes','soportes', false) on conflict (id) do nothing;
create policy "subir soportes propios" on storage.objects for insert to authenticated
  with check (bucket_id = 'soportes' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "ver soportes" on storage.objects for select to authenticated
  using (bucket_id = 'soportes' and ((storage.foldername(name))[1] = auth.uid()::text or public.es_admin()));

-- ---------- Tiempo real (avisos instantáneos en la app) ----------
alter publication supabase_realtime add table public.reportes, public.consignaciones, public.traspasos, public.ordenes;

-- =====================================================================
--  Datos iniciales (se pueden editar luego desde Ajustes)
-- =====================================================================
insert into public.config (id) values (1);
insert into public.ciudades (nombre, orden) values
  ('Bogotá',1),('Medellín',2),('Cali',3),('Barranquilla',4),('Otros municipios',99);
insert into public.conceptos (id, nombre, unidad, subtipos, requiere_descripcion, por_noche, orden) values
  ('desayuno','Desayuno','por comida','{}',false,false,1),
  ('almuerzo','Almuerzo','por comida','{}',false,false,2),
  ('cena','Cena','por comida','{}',false,false,3),
  ('hotel','Hotel','por noche','{}',false,true,4),
  ('transporte','Desplazamiento','por trayecto','{"Taxi","InDrive","Uber / DiDi","Bus intermunicipal","Peaje o parqueadero"}',false,false,5),
  ('repuestos','Compra de repuestos','por compra','{}',true,false,6),
  ('otro','Otro','por gasto','{}',true,false,99);
-- Topes de ejemplo: AJÚSTALOS en la app (Ajustes)
insert into public.topes (concepto_id, ciudad_id, valor)
select c.id, ci.id, v.valor
from (values
  ('desayuno','Bogotá',20000),('desayuno','Medellín',20000),('desayuno','Cali',18000),('desayuno','Barranquilla',18000),('desayuno','Otros municipios',15000),
  ('almuerzo','Bogotá',30000),('almuerzo','Medellín',28000),('almuerzo','Cali',25000),('almuerzo','Barranquilla',25000),('almuerzo','Otros municipios',22000),
  ('cena','Bogotá',28000),('cena','Medellín',26000),('cena','Cali',24000),('cena','Barranquilla',24000),('cena','Otros municipios',20000),
  ('hotel','Bogotá',180000),('hotel','Medellín',170000),('hotel','Cali',150000),('hotel','Barranquilla',160000),('hotel','Otros municipios',120000),
  ('transporte','Bogotá',40000),('transporte','Medellín',35000),('transporte','Cali',30000),('transporte','Barranquilla',30000),('transporte','Otros municipios',25000)
) as v(concepto, ciudad, valor)
join public.conceptos c on c.id = v.concepto
join public.ciudades ci on ci.nombre = v.ciudad;

-- =====================================================================
--  DESPUÉS de registrarte en la app, conviértete en administrador con:
--  update public.perfiles set rol = 'admin', activo = true where email = 'TU_CORREO@metromedicslab.com';
-- =====================================================================

-- =====================================================================
--  Versión 2: legalización de viáticos y archivo de órdenes
--  Se ejecuta una sola vez sobre una base que ya tiene schema.sql
-- =====================================================================

alter table public.ordenes add column if not exists archivada boolean not null default false;

create table if not exists public.legalizaciones (
  id bigint generated always as identity primary key,
  orden text not null references public.ordenes(num) on update cascade,
  tecnico uuid not null references public.perfiles(id),
  consignado integer not null default 0,
  traspaso_recibido integer not null default 0,
  traspaso_entregado integer not null default 0,
  reportado integer not null default 0,
  aprobado integer not null default 0,
  no_aprobado integer not null default 0,
  resultado integer not null default 0,          -- > 0: el técnico reintegra · < 0: la empresa le reembolsa
  n_reportes integer not null default 0,
  desde date, hasta date,
  fecha date not null,
  medio text,
  nota text,
  comprobante_path text,
  creado_por uuid references public.perfiles(id) default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists legalizaciones_orden on public.legalizaciones(orden);
create index if not exists legalizaciones_tecnico on public.legalizaciones(tecnico);

alter table public.reportes add column if not exists legalizacion_id bigint references public.legalizaciones(id);
alter table public.consignaciones add column if not exists legalizacion_id bigint references public.legalizaciones(id);
alter table public.traspasos add column if not exists legalizacion_de bigint references public.legalizaciones(id);
alter table public.traspasos add column if not exists legalizacion_a bigint references public.legalizaciones(id);

alter table public.legalizaciones enable row level security;
drop policy if exists "ver legalizaciones" on public.legalizaciones;
create policy "ver legalizaciones" on public.legalizaciones for select to authenticated using (tecnico = auth.uid() or es_admin());
grant select on public.legalizaciones to authenticated;

-- Lo legalizado ya no se puede anular
drop policy if exists "admin anula consignaciones" on public.consignaciones;
create policy "admin anula consignaciones" on public.consignaciones for delete to authenticated
  using (es_admin() and legalizacion_id is null);

-- Archivar / reactivar órdenes (solo administrador; ya cubierto por "admin ordenes")

-- ---------- Reglas que cambian ----------
create or replace function public.antes_de_reporte() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_resp uuid; v_pol text; v_arch boolean;
begin
  if not es_activo() then raise exception 'Tu usuario no está activo.'; end if;
  new.tecnico := auth.uid();
  new.enviado_at := now();
  new.estado := 'pendiente'; new.aprobado := null; new.motivo := null;
  new.reenvios := 0; new.revisado_por := null; new.revisado_at := null; new.legalizacion_id := null;
  select responsable, archivada into v_resp, v_arch from ordenes where num = new.orden;
  if v_resp is null then raise exception 'La orden % no existe.', new.orden; end if;
  if v_arch then raise exception 'La orden % está archivada; pide al administrador que la reactive.', new.orden; end if;
  if v_resp <> new.tecnico then
    raise exception 'No eres el responsable de reportar los gastos de la orden %.', new.orden; end if;
  if split_part(new.soporte_path,'/',1) <> new.tecnico::text
     or (new.rut_path is not null and split_part(new.rut_path,'/',1) <> new.tecnico::text) then
    raise exception 'Archivo de soporte no válido.'; end if;
  perform validar_gasto(new.concepto_id, new.subtipo, new.descripcion, new.fecha_gasto);
  new.extemporaneo := now() > limite_reporte(new.fecha_gasto);
  if new.extemporaneo then
    select politica into v_pol from config where id = 1;
    if v_pol = 'bloquear' and not exists (select 1 from habilitaciones where tecnico = new.tecnico and fecha = hoy_local()) then
      raise exception 'El plazo para reportar los gastos del % cerró a las %. Pide al administrador que te habilite.',
        to_char(new.fecha_gasto,'DD/MM/YYYY'), to_char(limite_reporte(new.fecha_gasto) at time zone 'America/Bogota','HH12:MI AM');
    end if;
  end if;
  return new;
end $$;

create or replace function public.reenviar_reporte(
  p_id bigint, p_fecha date, p_concepto text, p_subtipo text, p_descripcion text, p_noches int,
  p_monto int, p_fe boolean, p_soporte text, p_rut text, p_obs text) returns void
language plpgsql security definer set search_path = public as $$
declare r reportes;
begin
  select * into r from reportes where id = p_id for update;
  if not found or r.tecnico <> auth.uid() then raise exception 'Reporte no encontrado.'; end if;
  if r.legalizacion_id is not null then raise exception 'Este reporte ya fue legalizado como no aprobado; no se puede corregir.'; end if;
  if r.estado <> 'rechazado' then raise exception 'Solo se pueden corregir reportes rechazados.'; end if;
  if p_monto is null or p_monto <= 0 then raise exception 'Monto no válido.'; end if;
  if not p_fe and p_rut is null then raise exception 'Adjunta el RUT del proveedor.'; end if;
  if split_part(p_soporte,'/',1) <> auth.uid()::text or (p_rut is not null and split_part(p_rut,'/',1) <> auth.uid()::text) then
    raise exception 'Archivo de soporte no válido.'; end if;
  perform validar_gasto(p_concepto, p_subtipo, p_descripcion, p_fecha);
  update reportes set fecha_gasto = p_fecha, concepto_id = p_concepto, subtipo = nullif(p_subtipo,''),
    descripcion = nullif(trim(p_descripcion),''), noches = greatest(coalesce(p_noches,1),1), monto = p_monto,
    factura_electronica = p_fe, soporte_path = p_soporte, rut_path = case when p_fe then null else p_rut end,
    observaciones = nullif(trim(p_obs),''), estado = 'pendiente', aprobado = null, reenvios = reenvios + 1
  where id = p_id;
  insert into historial (reporte_id, texto) values (p_id, 'Corregido y reenviado');
end $$;

create or replace function public.antes_de_consignacion() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_arch boolean;
begin
  select responsable, archivada into new.tecnico, v_arch from ordenes where num = new.orden;
  if new.tecnico is null then raise exception 'La orden % no existe.', new.orden; end if;
  if v_arch then raise exception 'La orden % está archivada.', new.orden; end if;
  new.creado_por := auth.uid();
  new.legalizacion_id := null;
  return new;
end $$;

create or replace function public.anular_traspaso(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare t traspasos;
begin
  if not es_admin() then raise exception 'Solo el administrador.'; end if;
  select * into t from traspasos where id = p_id;
  if not found then raise exception 'Traspaso no encontrado.'; end if;
  if t.legalizacion_de is not null or t.legalizacion_a is not null then
    raise exception 'Este traspaso ya hace parte de una legalización; no se puede anular.'; end if;
  delete from traspasos where id = p_id;
  update ordenes set responsable = t.de where num = t.orden and responsable = t.a;
end $$;

-- Saldos: solo lo que aún no se ha legalizado (el ciclo abierto)
create or replace view public.saldos with (security_invoker = true) as
with pares as (
  select orden, tecnico from consignaciones where legalizacion_id is null
  union select orden, tecnico from reportes where legalizacion_id is null
  union select orden, de from traspasos where legalizacion_de is null
  union select orden, a from traspasos where legalizacion_a is null
  union select num, responsable from ordenes where not archivada
)
select p.orden, p.tecnico,
  coalesce((select sum(monto) from consignaciones c where c.orden = p.orden and c.tecnico = p.tecnico and c.legalizacion_id is null),0)::int as consignado,
  coalesce((select sum(monto) from traspasos t where t.orden = p.orden and t.a = p.tecnico and t.legalizacion_a is null),0)::int as traspaso_recibido,
  coalesce((select sum(monto) from traspasos t where t.orden = p.orden and t.de = p.tecnico and t.legalizacion_de is null),0)::int as traspaso_entregado,
  coalesce((select sum(monto) from reportes r where r.orden = p.orden and r.tecnico = p.tecnico and r.legalizacion_id is null),0)::int as reportado,
  coalesce((select sum(aprobado) from reportes r where r.orden = p.orden and r.tecnico = p.tecnico and r.legalizacion_id is null),0)::int as aprobado,
  coalesce((select sum(monto) from reportes r where r.orden = p.orden and r.tecnico = p.tecnico and r.legalizacion_id is null and r.estado = 'pendiente'),0)::int as por_revisar,
  coalesce((select sum(monto) from reportes r where r.orden = p.orden and r.tecnico = p.tecnico and r.legalizacion_id is null and r.estado = 'rechazado'),0)::int as rechazado,
  (select o.responsable = p.tecnico from ordenes o where o.num = p.orden) as es_responsable
from pares p
where p.tecnico = auth.uid() or es_admin();

-- ---------- Legalizar: cierra el ciclo de un técnico en una orden ----------
create or replace function public.legalizar(p_orden text, p_tecnico uuid, p_fecha date, p_medio text, p_nota text, p_comprobante text)
returns bigint
language plpgsql security definer set search_path = public as $$
declare v_c int; v_ti int; v_to int; v_rep int; v_apr int; v_n int; v_desde date; v_hasta date; v_id bigint;
begin
  if not es_admin() then raise exception 'Solo el administrador puede legalizar.'; end if;
  if exists (select 1 from reportes where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null and estado = 'pendiente') then
    raise exception 'Este técnico tiene reportes por revisar en la orden %; revísalos antes de legalizar.', p_orden; end if;
  select coalesce(sum(monto),0) into v_c from consignaciones where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null;
  select coalesce(sum(monto),0) into v_ti from traspasos where orden = p_orden and a = p_tecnico and legalizacion_a is null;
  select coalesce(sum(monto),0) into v_to from traspasos where orden = p_orden and de = p_tecnico and legalizacion_de is null;
  select coalesce(sum(monto),0), coalesce(sum(aprobado),0), count(*), min(fecha_gasto), max(fecha_gasto)
    into v_rep, v_apr, v_n, v_desde, v_hasta
    from reportes where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null;
  if v_n = 0
     and not exists (select 1 from consignaciones where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null)
     and not exists (select 1 from traspasos where orden = p_orden and ((a = p_tecnico and legalizacion_a is null) or (de = p_tecnico and legalizacion_de is null))) then
    raise exception 'No hay movimientos pendientes de legalizar.'; end if;
  insert into legalizaciones (orden, tecnico, consignado, traspaso_recibido, traspaso_entregado, reportado, aprobado, no_aprobado,
    resultado, n_reportes, desde, hasta, fecha, medio, nota, comprobante_path, creado_por)
  values (p_orden, p_tecnico, v_c, v_ti, v_to, v_rep, v_apr, v_rep - v_apr, (v_c + v_ti - v_to) - v_apr, v_n, v_desde, v_hasta,
    coalesce(p_fecha, hoy_local()), nullif(trim(p_medio),''), nullif(trim(p_nota),''), p_comprobante, auth.uid())
  returning id into v_id;
  insert into historial (reporte_id, texto)
    select id, case when estado = 'rechazado' then 'Legalizado como NO aprobado (rechazado sin corregir)' else 'Legalizado' end
    from reportes where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null;
  update reportes set legalizacion_id = v_id where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null;
  update consignaciones set legalizacion_id = v_id where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null;
  update traspasos set legalizacion_a = v_id where orden = p_orden and a = p_tecnico and legalizacion_a is null;
  update traspasos set legalizacion_de = v_id where orden = p_orden and de = p_tecnico and legalizacion_de is null;
  return v_id;
end $$;
revoke execute on function public.legalizar(text, uuid, date, text, text, text) from anon;
grant execute on function public.legalizar(text, uuid, date, text, text, text) to authenticated;

do $$ begin
  alter publication supabase_realtime add table public.legalizaciones;
exception when others then null; end $$;
-- =====================================================================
--  Migración 003: topes base por concepto + hotel a 90.000
-- =====================================================================
alter table public.conceptos add column if not exists tope_base integer check (tope_base is null or tope_base >= 0);

update public.conceptos set tope_base = v.valor
from (values ('desayuno',10000),('almuerzo',15000),('cena',15000),('transporte',25000),('hotel',90000)) as v(id, valor)
where conceptos.id = v.id;

-- Hotel a 90.000 en todas las ciudades actuales
insert into public.topes (concepto_id, ciudad_id, valor)
select 'hotel', c.id, 90000 from public.ciudades c
on conflict (concepto_id, ciudad_id) do update set valor = excluded.valor;

-- Crear ciudad con sus topes en un solo paso.
-- p_topes: {"desayuno": 10000, "hotel": null, ...}; si p_topes es null se copian los topes base.
create or replace function public.crear_ciudad(p_nombre text, p_topes jsonb default null)
returns int language plpgsql security definer set search_path = public as $$
declare v_id int;
begin
  if not es_admin() then raise exception 'Solo un administrador puede crear ciudades.'; end if;
  if coalesce(trim(p_nombre), '') = '' then raise exception 'Escribe el nombre de la ciudad.'; end if;
  insert into ciudades (nombre, orden) values (trim(p_nombre), 50) returning id into v_id;
  insert into topes (concepto_id, ciudad_id, valor)
  select k.id, v_id,
         case when p_topes is null then k.tope_base
              when p_topes ? k.id then nullif(p_topes->>k.id, '')::int
              else k.tope_base end
  from conceptos k;
  return v_id;
end $$;
revoke all on function public.crear_ciudad(text, jsonb) from public, anon;
grant execute on function public.crear_ciudad(text, jsonb) to authenticated;

-- Copiar los topes base a una ciudad existente
create or replace function public.aplicar_topes_base(p_ciudad int)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not es_admin() then raise exception 'Solo un administrador puede cambiar topes.'; end if;
  insert into topes (concepto_id, ciudad_id, valor)
  select k.id, p_ciudad, k.tope_base from conceptos k
  on conflict (concepto_id, ciudad_id) do update set valor = excluded.valor;
end $$;
revoke all on function public.aplicar_topes_base(int) from public, anon;
grant execute on function public.aplicar_topes_base(int) to authenticated;
-- =====================================================================
--  Migración 004: anexos configurables por concepto
--   rut_modo:   RUT cuando el soporte NO es factura electrónica (obligatorio | opcional | no)
--   anexo_*:    otro anexo con nombre libre (ej. "Tiquete de bus")  (obligatorio | opcional | no)
-- =====================================================================
alter table public.conceptos add column if not exists rut_modo text not null default 'obligatorio'
  check (rut_modo in ('obligatorio','opcional','no'));
alter table public.conceptos add column if not exists anexo_nombre text;
alter table public.conceptos add column if not exists anexo_modo text not null default 'no'
  check (anexo_modo in ('obligatorio','opcional','no'));
alter table public.reportes add column if not exists anexo_path text;

-- Desplazamiento: no pide RUT
update public.conceptos set rut_modo = 'no' where id = 'transporte';

alter table public.reportes drop constraint if exists rut_si_no_es_electronica;

create or replace function public.validar_soportes() returns trigger
language plpgsql security definer set search_path = public as $$
declare k conceptos;
begin
  select * into k from conceptos where id = new.concepto_id;
  -- RUT
  if new.factura_electronica or k.rut_modo = 'no' then new.rut_path := null;
  elsif k.rut_modo = 'obligatorio' and new.rut_path is null then
    raise exception 'Adjunta el RUT del proveedor (rut_requerido).';
  end if;
  -- Otro anexo
  if k.anexo_modo = 'no' then new.anexo_path := null;
  elsif k.anexo_modo = 'obligatorio' and new.anexo_path is null then
    raise exception 'Adjunta: % (anexo_requerido).', coalesce(k.anexo_nombre, 'anexo');
  end if;
  if new.anexo_path is not null and split_part(new.anexo_path,'/',1) <> new.tecnico::text then
    raise exception 'Archivo de soporte no válido.';
  end if;
  return new;
end $$;
drop trigger if exists validar_soportes on public.reportes;
create trigger validar_soportes before insert or update of factura_electronica, rut_path, anexo_path, concepto_id on public.reportes
  for each row execute function public.validar_soportes();

drop function if exists public.reenviar_reporte(bigint, date, text, text, text, int, int, boolean, text, text, text);
create or replace function public.reenviar_reporte(
  p_id bigint, p_fecha date, p_concepto text, p_subtipo text, p_descripcion text, p_noches int,
  p_monto int, p_fe boolean, p_soporte text, p_rut text, p_obs text, p_anexo text default null) returns void
language plpgsql security definer set search_path = public as $$
declare r reportes;
begin
  select * into r from reportes where id = p_id for update;
  if not found or r.tecnico <> auth.uid() then raise exception 'Reporte no encontrado.'; end if;
  if r.legalizacion_id is not null then raise exception 'Este reporte ya fue legalizado como no aprobado; no se puede corregir.'; end if;
  if r.estado <> 'rechazado' then raise exception 'Solo se pueden corregir reportes rechazados.'; end if;
  if p_monto is null or p_monto <= 0 then raise exception 'Monto no válido.'; end if;
  if split_part(p_soporte,'/',1) <> auth.uid()::text or (p_rut is not null and split_part(p_rut,'/',1) <> auth.uid()::text) then
    raise exception 'Archivo de soporte no válido.'; end if;
  perform validar_gasto(p_concepto, p_subtipo, p_descripcion, p_fecha);
  update reportes set fecha_gasto = p_fecha, concepto_id = p_concepto, subtipo = nullif(p_subtipo,''),
    descripcion = nullif(trim(p_descripcion),''), noches = greatest(coalesce(p_noches,1),1), monto = p_monto,
    factura_electronica = p_fe, soporte_path = p_soporte, rut_path = case when p_fe then null else p_rut end, anexo_path = p_anexo,
    observaciones = nullif(trim(p_obs),''), estado = 'pendiente', aprobado = null, reenvios = reenvios + 1
  where id = p_id;
  insert into historial (reporte_id, texto) values (p_id, 'Corregido y reenviado');
end $$;
revoke all on function public.reenviar_reporte(bigint, date, text, text, text, int, int, boolean, text, text, text, text) from public, anon;
grant execute on function public.reenviar_reporte(bigint, date, text, text, text, int, int, boolean, text, text, text, text) to authenticated;
-- =====================================================================
--  Migración 005: confirmación de retención en la fuente (ej. hotel)
-- =====================================================================
alter table public.conceptos add column if not exists pide_retencion boolean not null default false;
update public.conceptos set pide_retencion = true where id = 'hotel';
alter table public.conceptos add column if not exists retencion_pct numeric(5,2) check (retencion_pct is null or (retencion_pct > 0 and retencion_pct < 100));
alter table public.conceptos add column if not exists retencion_base integer check (retencion_base is null or retencion_base >= 0); -- monto desde el cual aplica

alter table public.reportes add column if not exists retencion boolean;          -- ¿se practicó la retención?
alter table public.reportes add column if not exists retencion_valor integer;    -- valor retenido
alter table public.reportes add column if not exists retencion_nota text;        -- por qué no se practicó

create or replace function public.validar_retencion() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not coalesce((select pide_retencion from conceptos where id = new.concepto_id), false) then
    new.retencion := null; new.retencion_valor := null; new.retencion_nota := null; return new;
  end if;
  if new.retencion is null then raise exception 'Indica si se practicó la retención (retencion_requerida).'; end if;
  if new.retencion then
    new.retencion_nota := nullif(trim(new.retencion_nota), '');
    if coalesce(new.retencion_valor, 0) <= 0 then raise exception 'Escribe el valor retenido (retencion_valor).'; end if;
  else
    new.retencion_valor := null;
    if coalesce(trim(new.retencion_nota), '') = '' then raise exception 'Explica por qué no se practicó la retención (retencion_nota).'; end if;
  end if;
  return new;
end $$;
drop trigger if exists validar_retencion on public.reportes;
create trigger validar_retencion before insert or update of retencion, retencion_valor, retencion_nota, concepto_id on public.reportes
  for each row execute function public.validar_retencion();

drop function if exists public.reenviar_reporte(bigint, date, text, text, text, int, int, boolean, text, text, text, text);
create or replace function public.reenviar_reporte(
  p_id bigint, p_fecha date, p_concepto text, p_subtipo text, p_descripcion text, p_noches int,
  p_monto int, p_fe boolean, p_soporte text, p_rut text, p_obs text, p_anexo text default null,
  p_ret boolean default null, p_ret_valor int default null, p_ret_nota text default null) returns void
language plpgsql security definer set search_path = public as $$
declare r reportes;
begin
  select * into r from reportes where id = p_id for update;
  if not found or r.tecnico <> auth.uid() then raise exception 'Reporte no encontrado.'; end if;
  if r.legalizacion_id is not null then raise exception 'Este reporte ya fue legalizado como no aprobado; no se puede corregir.'; end if;
  if r.estado <> 'rechazado' then raise exception 'Solo se pueden corregir reportes rechazados.'; end if;
  if p_monto is null or p_monto <= 0 then raise exception 'Monto no válido.'; end if;
  if split_part(p_soporte,'/',1) <> auth.uid()::text or (p_rut is not null and split_part(p_rut,'/',1) <> auth.uid()::text) then
    raise exception 'Archivo de soporte no válido.'; end if;
  perform validar_gasto(p_concepto, p_subtipo, p_descripcion, p_fecha);
  update reportes set fecha_gasto = p_fecha, concepto_id = p_concepto, subtipo = nullif(p_subtipo,''),
    descripcion = nullif(trim(p_descripcion),''), noches = greatest(coalesce(p_noches,1),1), monto = p_monto,
    factura_electronica = p_fe, soporte_path = p_soporte, rut_path = case when p_fe then null else p_rut end, anexo_path = p_anexo,
    retencion = p_ret, retencion_valor = p_ret_valor, retencion_nota = p_ret_nota,
    observaciones = nullif(trim(p_obs),''), estado = 'pendiente', aprobado = null, reenvios = reenvios + 1
  where id = p_id;
  insert into historial (reporte_id, texto) values (p_id, 'Corregido y reenviado');
end $$;
revoke all on function public.reenviar_reporte(bigint, date, text, text, text, int, int, boolean, text, text, text, text, boolean, int, text) from public, anon;
grant execute on function public.reenviar_reporte(bigint, date, text, text, text, int, int, boolean, text, text, text, text, boolean, int, text) to authenticated;

-- ---------- Documentos pendientes por cargar (RUT / anexo que el vendedor envía después) ----------
alter table public.reportes add column if not exists rut_pendiente boolean not null default false;
alter table public.reportes add column if not exists anexo_pendiente boolean not null default false;

create or replace function public.validar_soportes() returns trigger
language plpgsql security definer set search_path = public as $$
declare k conceptos;
begin
  select * into k from conceptos where id = new.concepto_id;
  -- RUT
  if new.factura_electronica or k.rut_modo = 'no' then new.rut_path := null; new.rut_pendiente := false;
  elsif new.rut_path is not null then new.rut_pendiente := false;
  elsif k.rut_modo = 'obligatorio' and not new.rut_pendiente then
    raise exception 'Adjunta el RUT del proveedor o márcalo como pendiente (rut_requerido).';
  elsif k.rut_modo = 'opcional' then new.rut_pendiente := false;
  end if;
  -- Otro anexo
  if k.anexo_modo = 'no' then new.anexo_path := null; new.anexo_pendiente := false;
  elsif new.anexo_path is not null then new.anexo_pendiente := false;
  elsif k.anexo_modo = 'obligatorio' and not new.anexo_pendiente then
    raise exception 'Adjunta: % (anexo_requerido).', coalesce(k.anexo_nombre, 'anexo');
  elsif k.anexo_modo = 'opcional' then new.anexo_pendiente := false;
  end if;
  if new.anexo_path is not null and split_part(new.anexo_path,'/',1) <> new.tecnico::text then
    raise exception 'Archivo de soporte no válido.';
  end if;
  return new;
end $$;
drop trigger if exists validar_soportes on public.reportes;
create trigger validar_soportes before insert or update of factura_electronica, rut_path, anexo_path, rut_pendiente, anexo_pendiente, concepto_id on public.reportes
  for each row execute function public.validar_soportes();

-- El técnico carga después el documento pendiente (en cualquier estado, mientras no esté legalizado)
create or replace function public.cargar_documento(p_id bigint, p_tipo text, p_path text) returns void
language plpgsql security definer set search_path = public as $$
declare r reportes;
begin
  select * into r from reportes where id = p_id for update;
  if not found or r.tecnico <> auth.uid() then raise exception 'Reporte no encontrado.'; end if;
  if r.legalizacion_id is not null then raise exception 'Este reporte ya fue legalizado; no se pueden cargar documentos.'; end if;
  if p_path is null or split_part(p_path,'/',1) <> auth.uid()::text then raise exception 'Archivo de soporte no válido.'; end if;
  if p_tipo = 'rut' then
    update reportes set rut_path = p_path, rut_pendiente = false where id = p_id;
    insert into historial (reporte_id, texto) values (p_id, 'RUT cargado');
  elsif p_tipo = 'anexo' then
    update reportes set anexo_path = p_path, anexo_pendiente = false where id = p_id;
    insert into historial (reporte_id, texto) values (p_id, 'Anexo cargado');
  else raise exception 'Tipo de documento no válido.'; end if;
end $$;
revoke all on function public.cargar_documento(bigint, text, text) from public, anon;
grant execute on function public.cargar_documento(bigint, text, text) to authenticated;

drop function if exists public.reenviar_reporte(bigint, date, text, text, text, int, int, boolean, text, text, text, text, boolean, int, text);
create or replace function public.reenviar_reporte(
  p_id bigint, p_fecha date, p_concepto text, p_subtipo text, p_descripcion text, p_noches int,
  p_monto int, p_fe boolean, p_soporte text, p_rut text, p_obs text, p_anexo text default null,
  p_ret boolean default null, p_ret_valor int default null, p_ret_nota text default null,
  p_rut_pend boolean default false, p_anexo_pend boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare r reportes;
begin
  select * into r from reportes where id = p_id for update;
  if not found or r.tecnico <> auth.uid() then raise exception 'Reporte no encontrado.'; end if;
  if r.legalizacion_id is not null then raise exception 'Este reporte ya fue legalizado como no aprobado; no se puede corregir.'; end if;
  if r.estado <> 'rechazado' then raise exception 'Solo se pueden corregir reportes rechazados.'; end if;
  if p_monto is null or p_monto <= 0 then raise exception 'Monto no válido.'; end if;
  if split_part(p_soporte,'/',1) <> auth.uid()::text or (p_rut is not null and split_part(p_rut,'/',1) <> auth.uid()::text) then
    raise exception 'Archivo de soporte no válido.'; end if;
  perform validar_gasto(p_concepto, p_subtipo, p_descripcion, p_fecha);
  update reportes set fecha_gasto = p_fecha, concepto_id = p_concepto, subtipo = nullif(p_subtipo,''),
    descripcion = nullif(trim(p_descripcion),''), noches = greatest(coalesce(p_noches,1),1), monto = p_monto,
    factura_electronica = p_fe, soporte_path = p_soporte, rut_path = case when p_fe then null else p_rut end, anexo_path = p_anexo,
    rut_pendiente = coalesce(p_rut_pend, false), anexo_pendiente = coalesce(p_anexo_pend, false),
    retencion = p_ret, retencion_valor = p_ret_valor, retencion_nota = p_ret_nota,
    observaciones = nullif(trim(p_obs),''), estado = 'pendiente', aprobado = null, reenvios = reenvios + 1
  where id = p_id;
  insert into historial (reporte_id, texto) values (p_id, 'Corregido y reenviado');
end $$;
revoke all on function public.reenviar_reporte(bigint, date, text, text, text, int, int, boolean, text, text, text, text, boolean, int, text, boolean, boolean) from public, anon;
grant execute on function public.reenviar_reporte(bigint, date, text, text, text, int, int, boolean, text, text, text, text, boolean, int, text, boolean, boolean) to authenticated;

-- Legalizar: lo que tenga documentos pendientes cuenta como NO aprobado y queda rechazado
create or replace function public.legalizar(p_orden text, p_tecnico uuid, p_fecha date, p_medio text, p_nota text, p_comprobante text)
returns bigint
language plpgsql security definer set search_path = public as $$
declare v_c int; v_ti int; v_to int; v_rep int; v_apr int; v_n int; v_desde date; v_hasta date; v_id bigint;
begin
  if not es_admin() then raise exception 'Solo el administrador puede legalizar.'; end if;
  if exists (select 1 from reportes where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null and estado = 'pendiente') then
    raise exception 'Este técnico tiene reportes por revisar en la orden %; revísalos antes de legalizar.', p_orden; end if;
  select coalesce(sum(monto),0) into v_c from consignaciones where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null;
  select coalesce(sum(monto),0) into v_ti from traspasos where orden = p_orden and a = p_tecnico and legalizacion_a is null;
  select coalesce(sum(monto),0) into v_to from traspasos where orden = p_orden and de = p_tecnico and legalizacion_de is null;
  select coalesce(sum(monto),0), coalesce(sum(aprobado) filter (where not rut_pendiente and not anexo_pendiente),0), count(*), min(fecha_gasto), max(fecha_gasto)
    into v_rep, v_apr, v_n, v_desde, v_hasta
    from reportes where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null;
  if v_n = 0
     and not exists (select 1 from consignaciones where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null)
     and not exists (select 1 from traspasos where orden = p_orden and ((a = p_tecnico and legalizacion_a is null) or (de = p_tecnico and legalizacion_de is null))) then
    raise exception 'No hay movimientos pendientes de legalizar.'; end if;
  insert into legalizaciones (orden, tecnico, consignado, traspaso_recibido, traspaso_entregado, reportado, aprobado, no_aprobado,
    resultado, n_reportes, desde, hasta, fecha, medio, nota, comprobante_path, creado_por)
  values (p_orden, p_tecnico, v_c, v_ti, v_to, v_rep, v_apr, v_rep - v_apr, (v_c + v_ti - v_to) - v_apr, v_n, v_desde, v_hasta,
    coalesce(p_fecha, hoy_local()), nullif(trim(p_medio),''), nullif(trim(p_nota),''), p_comprobante, auth.uid())
  returning id into v_id;
  insert into historial (reporte_id, texto)
    select id, case when estado = 'rechazado' then 'Legalizado como NO aprobado (rechazado sin corregir)'
                    when rut_pendiente or anexo_pendiente then 'Legalizado como NO aprobado (documento pendiente sin cargar)'
                    else 'Legalizado' end
    from reportes where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null;
  update reportes set estado = 'rechazado', aprobado = null,
         motivo = 'No se cargó ' || case when rut_pendiente then 'el RUT' else 'el anexo' end || ' antes de legalizar'
   where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null and (rut_pendiente or anexo_pendiente) and estado <> 'rechazado';
  update reportes set legalizacion_id = v_id where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null;
  update consignaciones set legalizacion_id = v_id where orden = p_orden and tecnico = p_tecnico and legalizacion_id is null;
  update traspasos set legalizacion_a = v_id where orden = p_orden and a = p_tecnico and legalizacion_a is null;
  update traspasos set legalizacion_de = v_id where orden = p_orden and de = p_tecnico and legalizacion_de is null;
  return v_id;
end $$;
revoke execute on function public.legalizar(text, uuid, date, text, text, text) from anon;
grant execute on function public.legalizar(text, uuid, date, text, text, text) to authenticated;
-- =====================================================================
--  Migración 006: el administrador corrige la fecha del gasto
-- =====================================================================
create or replace function public.corregir_fecha_gasto(p_id bigint, p_fecha date) returns void
language plpgsql security definer set search_path = public as $$
declare r reportes;
begin
  if not es_admin() then raise exception 'Solo el administrador puede corregir la fecha.'; end if;
  select * into r from reportes where id = p_id for update;
  if not found then raise exception 'Reporte no encontrado.'; end if;
  if r.legalizacion_id is not null then raise exception 'Este reporte ya fue legalizado; no se puede modificar.'; end if;
  if p_fecha is null or p_fecha > hoy_local() then raise exception 'La fecha del gasto no puede ser futura.'; end if;
  if p_fecha = r.fecha_gasto then return; end if;
  update reportes set fecha_gasto = p_fecha, extemporaneo = enviado_at > limite_reporte(p_fecha) where id = p_id;
  insert into historial (reporte_id, texto)
    values (p_id, 'Fecha del gasto corregida por el administrador: ' || to_char(r.fecha_gasto,'DD/MM/YYYY') || ' → ' || to_char(p_fecha,'DD/MM/YYYY'));
end $$;
revoke all on function public.corregir_fecha_gasto(bigint, date) from public, anon;
grant execute on function public.corregir_fecha_gasto(bigint, date) to authenticated;
-- =====================================================================
--  Migración 007: módulo Evidencias de calibración
--   inventarios: un Excel por orden (el original queda en storage)
--   equipos:     una fila por equipo del Excel (o agregado en campo) con sus 2 fotos
-- =====================================================================
create table if not exists public.inventarios (
  orden text primary key references public.ordenes(num) on update cascade,
  archivo_path text not null,
  nombre_archivo text,
  hoja text not null,
  fila_encabezado int not null check (fila_encabezado >= 1),
  col_codigos int[] not null default '{}',       -- columnas de código interno (placa, activo fijo…)
  col_serie int check (col_serie >= 1),
  col_desc int[] not null default '{}',
  ultima_col int not null check (ultima_col >= 1),
  encabezados text[] not null default '{}',
  cargado_por uuid not null references public.perfiles(id) default auth.uid(),
  cargado_at timestamptz not null default now(),
  check (cardinality(col_codigos) > 0 or col_serie is not null)
);

create table if not exists public.equipos (
  id bigint generated always as identity primary key,
  orden text not null references public.inventarios(orden) on update cascade on delete cascade,
  fila int,                                   -- fila del Excel; null = agregado en campo
  codigo text, serie text, descripcion text,
  codigos text[] not null default '{}',       -- todos los códigos internos del equipo
  datos text[] not null default '{}',         -- valores de la fila (mismo orden que encabezados)
  agregado_por uuid references public.perfiles(id),
  agregado_at timestamptz,
  foto_equipo text, foto_sticker text, nota text,
  evidencia_por uuid references public.perfiles(id),
  evidencia_at timestamptz,
  check (coalesce(trim(codigo),'') <> '' or coalesce(trim(serie),'') <> '' or fila is not null)
);
create index if not exists equipos_orden on public.equipos(orden);
create index if not exists equipos_serie on public.equipos(orden, upper(serie));

alter table public.inventarios enable row level security;
alter table public.equipos enable row level security;
drop policy if exists "ver inventarios" on public.inventarios;
create policy "ver inventarios" on public.inventarios for select to authenticated using (public.es_activo());
drop policy if exists "ver equipos" on public.equipos;
create policy "ver equipos" on public.equipos for select to authenticated using (public.es_activo());
grant select on public.inventarios, public.equipos to authenticated;

-- Cargar el inventario (responsable de la orden o administrador; una sola vez)
create or replace function public.cargar_inventario(
  p_orden text, p_archivo text, p_nombre text, p_hoja text, p_fila int,
  p_col_codigos int[], p_col_serie int, p_col_desc int[], p_ultima int, p_encabezados text[], p_equipos jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare o ordenes; v_n int;
begin
  if not es_activo() then raise exception 'Tu usuario no está activo.'; end if;
  select * into o from ordenes where num = p_orden;
  if not found then raise exception 'La orden % no existe.', p_orden; end if;
  if o.archivada then raise exception 'La orden % está archivada.', p_orden; end if;
  if o.responsable <> auth.uid() and not es_admin() then
    raise exception 'Solo el responsable de la orden o un administrador puede cargar el inventario.'; end if;
  if exists (select 1 from inventarios where orden = p_orden) then
    raise exception 'La orden % ya tiene inventario cargado.', p_orden; end if;
  if split_part(p_archivo,'/',1) <> auth.uid()::text then raise exception 'Archivo no válido.'; end if;
  if jsonb_array_length(coalesce(p_equipos,'[]')) = 0 then raise exception 'El inventario no tiene equipos.'; end if;
  insert into inventarios (orden, archivo_path, nombre_archivo, hoja, fila_encabezado, col_codigos, col_serie, col_desc, ultima_col, encabezados)
  values (p_orden, p_archivo, p_nombre, p_hoja, p_fila, coalesce(p_col_codigos,'{}'), p_col_serie, coalesce(p_col_desc,'{}'), p_ultima, coalesce(p_encabezados,'{}'));
  insert into equipos (orden, fila, codigo, serie, descripcion, codigos, datos)
  select p_orden, (e->>'fila')::int, nullif(trim(e->>'codigo'),''), nullif(trim(e->>'serie'),''), nullif(trim(e->>'descripcion'),''),
         coalesce(array(select jsonb_array_elements_text(e->'codigos')), '{}'),
         coalesce(array(select jsonb_array_elements_text(e->'datos')), '{}')
  from jsonb_array_elements(p_equipos) e;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- Borrar el inventario (solo admin y solo si aún no tiene evidencias)
create or replace function public.borrar_inventario(p_orden text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not es_admin() then raise exception 'Solo un administrador puede borrar el inventario.'; end if;
  if exists (select 1 from equipos where orden = p_orden and (foto_equipo is not null or foto_sticker is not null)) then
    raise exception 'El inventario ya tiene evidencias cargadas; no se puede borrar.'; end if;
  delete from inventarios where orden = p_orden;
end $$;

-- Agregar en campo un equipo que no está en el inventario
create or replace function public.agregar_equipo(p_orden text, p_codigo text, p_serie text, p_descripcion text)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not es_activo() then raise exception 'Tu usuario no está activo.'; end if;
  if not exists (select 1 from inventarios where orden = p_orden) then raise exception 'La orden no tiene inventario.'; end if;
  if coalesce(trim(p_codigo),'') = '' and coalesce(trim(p_serie),'') = '' then
    raise exception 'Escribe el código interno o el número de serie.'; end if;
  if coalesce(trim(p_descripcion),'') = '' then raise exception 'Describe el equipo (nombre, marca, modelo).'; end if;
  if exists (select 1 from equipos where orden = p_orden and
     ((nullif(trim(p_codigo),'') is not null and upper(trim(p_codigo)) in (select upper(trim(x)) from unnest(codigos) x)) or
      (nullif(trim(p_serie),'') is not null and upper(trim(serie)) = upper(trim(p_serie))))) then
    raise exception 'Ese equipo ya está en el inventario.'; end if;
  insert into equipos (orden, codigo, serie, descripcion, codigos, agregado_por, agregado_at)
  values (p_orden, nullif(trim(p_codigo),''), nullif(trim(p_serie),''), trim(p_descripcion),
          case when nullif(trim(p_codigo),'') is null then '{}' else array[trim(p_codigo)] end, auth.uid(), now())
  returning id into v_id;
  return v_id;
end $$;

-- Cargar (o reemplazar) la evidencia de un equipo
create or replace function public.cargar_evidencia(p_id bigint, p_foto_equipo text, p_foto_sticker text, p_nota text)
returns void language plpgsql security definer set search_path = public as $$
declare e equipos;
begin
  if not es_activo() then raise exception 'Tu usuario no está activo.'; end if;
  select * into e from equipos where id = p_id for update;
  if not found then raise exception 'Equipo no encontrado.'; end if;
  if exists (select 1 from ordenes where num = e.orden and archivada) then raise exception 'La orden está archivada.'; end if;
  if p_foto_equipo is null or p_foto_sticker is null then raise exception 'Faltan fotos: se necesita la del equipo y la del sticker.'; end if;
  -- cada foto debe ser nueva (carpeta propia) o la misma que ya tenía el equipo
  if (split_part(p_foto_equipo,'/',1) <> auth.uid()::text and p_foto_equipo is distinct from e.foto_equipo)
     or (split_part(p_foto_sticker,'/',1) <> auth.uid()::text and p_foto_sticker is distinct from e.foto_sticker) then
    raise exception 'Archivo no válido.'; end if;
  update equipos set foto_equipo = p_foto_equipo, foto_sticker = p_foto_sticker, nota = nullif(trim(p_nota),''),
         evidencia_por = auth.uid(), evidencia_at = now()
   where id = p_id;
end $$;

revoke all on function public.cargar_inventario(text, text, text, text, int, int[], int, int[], int, text[], jsonb) from public, anon;
revoke all on function public.borrar_inventario(text) from public, anon;
revoke all on function public.agregar_equipo(text, text, text, text) from public, anon;
revoke all on function public.cargar_evidencia(bigint, text, text, text) from public, anon;
grant execute on function public.cargar_inventario(text, text, text, text, int, int[], int, int[], int, text[], jsonb) to authenticated;
grant execute on function public.borrar_inventario(text) to authenticated;
grant execute on function public.agregar_equipo(text, text, text, text) to authenticated;
grant execute on function public.cargar_evidencia(bigint, text, text, text) to authenticated;

-- Fotos de evidencia e inventarios: visibles para todo usuario activo ({uid}/evi/... y {uid}/inv/...)
drop policy if exists "ver evidencias" on storage.objects;
create policy "ver evidencias" on storage.objects for select to authenticated
  using (bucket_id = 'soportes' and (storage.foldername(name))[2] in ('evi','inv') and public.es_activo());

do $$ begin
  alter publication supabase_realtime add table public.equipos;
exception when others then null; end $$;

-- Avance por orden
create or replace view public.avance_inventarios with (security_invoker = true) as
select i.orden, count(e.id)::int as total,
       (count(e.id) filter (where e.foto_equipo is not null and e.foto_sticker is not null))::int as con_evidencia,
       (count(e.id) filter (where e.fila is null))::int as agregados,
       max(e.evidencia_at) as ultima
from public.inventarios i left join public.equipos e on e.orden = i.orden
group by i.orden;
grant select on public.avance_inventarios to authenticated;
-- =====================================================================
--  Migración 008: servicios propios del módulo Evidencias (independientes de las órdenes de viáticos)
-- =====================================================================
create table if not exists public.servicios (
  num text primary key check (num ~ '^[A-Z0-9][A-Z0-9-]{0,39}$'),
  cliente text not null check (length(trim(cliente)) > 1),
  ciudad_id int not null references public.ciudades(id),
  responsable uuid not null references public.perfiles(id) default auth.uid(),
  created_at timestamptz not null default now(),
  archivado boolean not null default false
);
create unique index if not exists servicios_numero_unico on public.servicios ((substring(num from '^[0-9]+')));
alter table public.servicios enable row level security;
drop policy if exists "ver servicios" on public.servicios;
create policy "ver servicios" on public.servicios for select to authenticated using (public.es_activo());
drop policy if exists "admin edita servicios" on public.servicios;
create policy "admin edita servicios" on public.servicios for update to authenticated using (public.es_admin()) with check (public.es_admin());
grant select, update on public.servicios to authenticated;

-- Servicios para los inventarios que ya existan (tomados de la orden)
insert into public.servicios (num, cliente, ciudad_id, responsable, created_at)
select o.num, o.cliente, o.ciudad_id, o.responsable, o.created_at from public.ordenes o
where o.num in (select orden from public.inventarios)
on conflict (num) do nothing;

alter table public.inventarios drop constraint if exists inventarios_orden_fkey;
alter table public.inventarios add constraint inventarios_orden_fkey foreign key (orden) references public.servicios(num) on update cascade;

create or replace function public.crear_servicio(p_num text, p_cliente text, p_ciudad int) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not es_activo() then raise exception 'Tu usuario no está activo.'; end if;
  if exists (select 1 from servicios where num = p_num) then raise exception 'El servicio % ya existe; búscalo en la lista.', p_num; end if;
  insert into servicios (num, cliente, ciudad_id, responsable) values (p_num, trim(p_cliente), p_ciudad, auth.uid());
  return p_num;
end $$;
revoke all on function public.crear_servicio(text, text, int) from public, anon;
grant execute on function public.crear_servicio(text, text, int) to authenticated;

-- Las reglas de inventario y evidencias ahora miran el servicio
create or replace function public.cargar_inventario(
  p_orden text, p_archivo text, p_nombre text, p_hoja text, p_fila int,
  p_col_codigos int[], p_col_serie int, p_col_desc int[], p_ultima int, p_encabezados text[], p_equipos jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare s servicios; v_n int;
begin
  if not es_activo() then raise exception 'Tu usuario no está activo.'; end if;
  select * into s from servicios where num = p_orden;
  if not found then raise exception 'El servicio % no existe.', p_orden; end if;
  if s.archivado then raise exception 'El servicio % está archivado.', p_orden; end if;
  if s.responsable <> auth.uid() and not es_admin() then
    raise exception 'Solo quien creó el servicio o un administrador puede cargar el inventario.'; end if;
  if exists (select 1 from inventarios where orden = p_orden) then
    raise exception 'El servicio % ya tiene inventario cargado.', p_orden; end if;
  if split_part(p_archivo,'/',1) <> auth.uid()::text then raise exception 'Archivo no válido.'; end if;
  if jsonb_array_length(coalesce(p_equipos,'[]')) = 0 then raise exception 'El inventario no tiene equipos.'; end if;
  insert into inventarios (orden, archivo_path, nombre_archivo, hoja, fila_encabezado, col_codigos, col_serie, col_desc, ultima_col, encabezados)
  values (p_orden, p_archivo, p_nombre, p_hoja, p_fila, coalesce(p_col_codigos,'{}'), p_col_serie, coalesce(p_col_desc,'{}'), p_ultima, coalesce(p_encabezados,'{}'));
  insert into equipos (orden, fila, codigo, serie, descripcion, codigos, datos)
  select p_orden, (e->>'fila')::int, nullif(trim(e->>'codigo'),''), nullif(trim(e->>'serie'),''), nullif(trim(e->>'descripcion'),''),
         coalesce(array(select jsonb_array_elements_text(e->'codigos')), '{}'),
         coalesce(array(select jsonb_array_elements_text(e->'datos')), '{}')
  from jsonb_array_elements(p_equipos) e;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create or replace function public.agregar_equipo(p_orden text, p_codigo text, p_serie text, p_descripcion text)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not es_activo() then raise exception 'Tu usuario no está activo.'; end if;
  if not exists (select 1 from inventarios where orden = p_orden) then raise exception 'El servicio no tiene inventario.'; end if;
  if exists (select 1 from servicios where num = p_orden and archivado) then raise exception 'El servicio está archivado.'; end if;
  if coalesce(trim(p_codigo),'') = '' and coalesce(trim(p_serie),'') = '' then
    raise exception 'Escribe el código interno o el número de serie.'; end if;
  if coalesce(trim(p_descripcion),'') = '' then raise exception 'Describe el equipo (nombre, marca, modelo).'; end if;
  if exists (select 1 from equipos where orden = p_orden and
     ((nullif(trim(p_codigo),'') is not null and upper(trim(p_codigo)) in (select upper(trim(x)) from unnest(codigos) x)) or
      (nullif(trim(p_serie),'') is not null and upper(trim(serie)) = upper(trim(p_serie))))) then
    raise exception 'Ese equipo ya está en el inventario.'; end if;
  insert into equipos (orden, codigo, serie, descripcion, codigos, agregado_por, agregado_at)
  values (p_orden, nullif(trim(p_codigo),''), nullif(trim(p_serie),''), trim(p_descripcion),
          case when nullif(trim(p_codigo),'') is null then '{}' else array[trim(p_codigo)] end, auth.uid(), now())
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.cargar_evidencia(p_id bigint, p_foto_equipo text, p_foto_sticker text, p_nota text)
returns void language plpgsql security definer set search_path = public as $$
declare e equipos;
begin
  if not es_activo() then raise exception 'Tu usuario no está activo.'; end if;
  select * into e from equipos where id = p_id for update;
  if not found then raise exception 'Equipo no encontrado.'; end if;
  if exists (select 1 from servicios where num = e.orden and archivado) then raise exception 'El servicio está archivado.'; end if;
  if p_foto_equipo is null or p_foto_sticker is null then raise exception 'Faltan fotos: se necesita la del equipo y la del sticker.'; end if;
  if (split_part(p_foto_equipo,'/',1) <> auth.uid()::text and p_foto_equipo is distinct from e.foto_equipo)
     or (split_part(p_foto_sticker,'/',1) <> auth.uid()::text and p_foto_sticker is distinct from e.foto_sticker) then
    raise exception 'Archivo no válido.'; end if;
  update equipos set foto_equipo = p_foto_equipo, foto_sticker = p_foto_sticker, nota = nullif(trim(p_nota),''),
         evidencia_por = auth.uid(), evidencia_at = now()
   where id = p_id;
end $$;

do $$ begin
  alter publication supabase_realtime add table public.servicios;
exception when others then null; end $$;

-- =====================================================================
--  Migración 009: Portal Metromedics
--   accesos por módulo · fechas de hospedaje · caja menor · cuentas de cobro · facturación
-- =====================================================================

-- ---------- Accesos por módulo ----------
-- perfiles.rol = 'admin'  → administrador general (ve todo y asigna accesos)
-- accesos(modulo, nivel)  → 'via' viáticos · 'evi' evidencias · 'fac' facturación ; 'usuario' | 'admin'
create table if not exists public.accesos (
  usuario uuid not null references public.perfiles(id) on delete cascade,
  modulo text not null check (modulo in ('via','evi','fac')),
  nivel text not null check (nivel in ('usuario','admin')),
  primary key (usuario, modulo)
);

create or replace function public.es_superadmin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from perfiles where id = auth.uid() and rol = 'admin' and activo)
$$;
create or replace function public.tiene_acceso(p_mod text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from perfiles p where p.id = auth.uid() and p.activo
    and (p.rol = 'admin' or exists (select 1 from accesos a where a.usuario = p.id and a.modulo = p_mod)))
$$;
create or replace function public.es_admin_mod(p_mod text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from perfiles p where p.id = auth.uid() and p.activo
    and (p.rol = 'admin' or exists (select 1 from accesos a where a.usuario = p.id and a.modulo = p_mod and a.nivel = 'admin')))
$$;
-- es_admin() ahora significa "administrador de viáticos" (todas las reglas de viáticos lo usan)
create or replace function public.es_admin() returns boolean
language sql stable security definer set search_path = public as $$ select public.es_admin_mod('via') $$;
grant execute on function public.es_superadmin(), public.tiene_acceso(text), public.es_admin_mod(text) to authenticated;

alter table public.accesos enable row level security;
drop policy if exists "ver accesos" on public.accesos;
create policy "ver accesos" on public.accesos for select to authenticated using (usuario = auth.uid() or es_superadmin());
drop policy if exists "superadmin accesos" on public.accesos;
create policy "superadmin accesos" on public.accesos for all to authenticated using (es_superadmin()) with check (es_superadmin());
grant select, insert, update, delete on public.accesos to authenticated;

-- Solo el administrador general activa usuarios y cambia roles
drop policy if exists "admin edita perfiles" on public.perfiles;
create policy "admin edita perfiles" on public.perfiles for update to authenticated using (es_superadmin()) with check (es_superadmin());

-- Quienes ya usaban la app conservan Viáticos y Evidencias como usuarios
insert into public.accesos (usuario, modulo, nivel)
select p.id, m.m, 'usuario' from public.perfiles p cross join (values ('via'),('evi')) m(m)
where p.rol <> 'admin'
on conflict do nothing;

drop policy if exists "crear reporte" on public.reportes;
create policy "crear reporte" on public.reportes for insert to authenticated with check (tiene_acceso('via'));

-- Evidencias: permisos propios del módulo
drop policy if exists "ver inventarios" on public.inventarios;
create policy "ver inventarios" on public.inventarios for select to authenticated using (tiene_acceso('evi'));
drop policy if exists "ver equipos" on public.equipos;
create policy "ver equipos" on public.equipos for select to authenticated using (tiene_acceso('evi'));
drop policy if exists "ver servicios" on public.servicios;
create policy "ver servicios" on public.servicios for select to authenticated using (tiene_acceso('evi'));
drop policy if exists "admin edita servicios" on public.servicios;
create policy "admin edita servicios" on public.servicios for update to authenticated using (es_admin_mod('evi')) with check (es_admin_mod('evi'));
drop policy if exists "ver evidencias" on storage.objects;
create policy "ver evidencias" on storage.objects for select to authenticated
  using (bucket_id = 'soportes' and (storage.foldername(name))[2] in ('evi','inv') and public.tiene_acceso('evi'));

create or replace function public.crear_servicio(p_num text, p_cliente text, p_ciudad int) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not tiene_acceso('evi') then raise exception 'No tienes acceso al módulo de evidencias.'; end if;
  if exists (select 1 from servicios where num = p_num) then raise exception 'El servicio % ya existe; búscalo en la lista.', p_num; end if;
  insert into servicios (num, cliente, ciudad_id, responsable) values (p_num, trim(p_cliente), p_ciudad, auth.uid());
  return p_num;
end $$;

create or replace function public.cargar_inventario(
  p_orden text, p_archivo text, p_nombre text, p_hoja text, p_fila int,
  p_col_codigos int[], p_col_serie int, p_col_desc int[], p_ultima int, p_encabezados text[], p_equipos jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare s servicios; v_n int;
begin
  if not tiene_acceso('evi') then raise exception 'No tienes acceso al módulo de evidencias.'; end if;
  select * into s from servicios where num = p_orden;
  if not found then raise exception 'El servicio % no existe.', p_orden; end if;
  if s.archivado then raise exception 'El servicio % está archivado.', p_orden; end if;
  if s.responsable <> auth.uid() and not es_admin_mod('evi') then
    raise exception 'Solo quien creó el servicio o un administrador puede cargar el inventario.'; end if;
  if exists (select 1 from inventarios where orden = p_orden) then
    raise exception 'El servicio % ya tiene inventario cargado.', p_orden; end if;
  if split_part(p_archivo,'/',1) <> auth.uid()::text then raise exception 'Archivo no válido.'; end if;
  if jsonb_array_length(coalesce(p_equipos,'[]')) = 0 then raise exception 'El inventario no tiene equipos.'; end if;
  insert into inventarios (orden, archivo_path, nombre_archivo, hoja, fila_encabezado, col_codigos, col_serie, col_desc, ultima_col, encabezados)
  values (p_orden, p_archivo, p_nombre, p_hoja, p_fila, coalesce(p_col_codigos,'{}'), p_col_serie, coalesce(p_col_desc,'{}'), p_ultima, coalesce(p_encabezados,'{}'));
  insert into equipos (orden, fila, codigo, serie, descripcion, codigos, datos)
  select p_orden, (e->>'fila')::int, nullif(trim(e->>'codigo'),''), nullif(trim(e->>'serie'),''), nullif(trim(e->>'descripcion'),''),
         coalesce(array(select jsonb_array_elements_text(e->'codigos')), '{}'),
         coalesce(array(select jsonb_array_elements_text(e->'datos')), '{}')
  from jsonb_array_elements(p_equipos) e;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create or replace function public.agregar_equipo(p_orden text, p_codigo text, p_serie text, p_descripcion text)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not tiene_acceso('evi') then raise exception 'No tienes acceso al módulo de evidencias.'; end if;
  if not exists (select 1 from inventarios where orden = p_orden) then raise exception 'El servicio no tiene inventario.'; end if;
  if exists (select 1 from servicios where num = p_orden and archivado) then raise exception 'El servicio está archivado.'; end if;
  if coalesce(trim(p_codigo),'') = '' and coalesce(trim(p_serie),'') = '' then
    raise exception 'Escribe el código interno o el número de serie.'; end if;
  if coalesce(trim(p_descripcion),'') = '' then raise exception 'Describe el equipo (nombre, marca, modelo).'; end if;
  if exists (select 1 from equipos where orden = p_orden and
     ((nullif(trim(p_codigo),'') is not null and upper(trim(p_codigo)) in (select upper(trim(x)) from unnest(codigos) x)) or
      (nullif(trim(p_serie),'') is not null and upper(trim(serie)) = upper(trim(p_serie))))) then
    raise exception 'Ese equipo ya está en el inventario.'; end if;
  insert into equipos (orden, codigo, serie, descripcion, codigos, agregado_por, agregado_at)
  values (p_orden, nullif(trim(p_codigo),''), nullif(trim(p_serie),''), trim(p_descripcion),
          case when nullif(trim(p_codigo),'') is null then '{}' else array[trim(p_codigo)] end, auth.uid(), now())
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.cargar_evidencia(p_id bigint, p_foto_equipo text, p_foto_sticker text, p_nota text)
returns void language plpgsql security definer set search_path = public as $$
declare e equipos;
begin
  if not tiene_acceso('evi') then raise exception 'No tienes acceso al módulo de evidencias.'; end if;
  select * into e from equipos where id = p_id for update;
  if not found then raise exception 'Equipo no encontrado.'; end if;
  if exists (select 1 from servicios where num = e.orden and archivado) then raise exception 'El servicio está archivado.'; end if;
  if p_foto_equipo is null or p_foto_sticker is null then raise exception 'Faltan fotos: se necesita la del equipo y la del sticker.'; end if;
  if (split_part(p_foto_equipo,'/',1) <> auth.uid()::text and p_foto_equipo is distinct from e.foto_equipo)
     or (split_part(p_foto_sticker,'/',1) <> auth.uid()::text and p_foto_sticker is distinct from e.foto_sticker) then
    raise exception 'Archivo no válido.'; end if;
  update equipos set foto_equipo = p_foto_equipo, foto_sticker = p_foto_sticker, nota = nullif(trim(p_nota),''),
         evidencia_por = auth.uid(), evidencia_at = now()
   where id = p_id;
end $$;

create or replace function public.borrar_inventario(p_orden text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not es_admin_mod('evi') then raise exception 'Solo un administrador puede borrar el inventario.'; end if;
  if exists (select 1 from equipos where orden = p_orden and (foto_equipo is not null or foto_sticker is not null)) then
    raise exception 'El inventario ya tiene evidencias cargadas; no se puede borrar.'; end if;
  delete from inventarios where orden = p_orden;
end $$;


-- ---------- Fechas de hospedaje (conceptos por noche, ej. hotel) ----------
alter table public.reportes add column if not exists hospedaje_desde date;
alter table public.reportes add column if not exists hospedaje_hasta date;

create or replace function public.validar_hospedaje() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce((select por_noche from conceptos where id = new.concepto_id), false) then
    if new.hospedaje_desde is null or new.hospedaje_hasta is null then
      raise exception 'Indica la fecha de llegada y de salida del hospedaje (hospedaje_fechas).'; end if;
    if new.hospedaje_hasta <= new.hospedaje_desde then
      raise exception 'La fecha de salida debe ser posterior a la de llegada (hospedaje_fechas).'; end if;
    if new.hospedaje_hasta - new.hospedaje_desde > 60 then
      raise exception 'El hospedaje no puede superar 60 noches en un solo reporte (hospedaje_fechas).'; end if;
    new.noches := new.hospedaje_hasta - new.hospedaje_desde;
  else
    new.hospedaje_desde := null; new.hospedaje_hasta := null;
  end if;
  return new;
end $$;
drop trigger if exists validar_hospedaje on public.reportes;
create trigger validar_hospedaje before insert or update of hospedaje_desde, hospedaje_hasta, concepto_id on public.reportes
  for each row execute function public.validar_hospedaje();

drop function if exists public.reenviar_reporte(bigint, date, text, text, text, int, int, boolean, text, text, text, text, boolean, int, text, boolean, boolean);
create or replace function public.reenviar_reporte(
  p_id bigint, p_fecha date, p_concepto text, p_subtipo text, p_descripcion text, p_noches int,
  p_monto int, p_fe boolean, p_soporte text, p_rut text, p_obs text, p_anexo text default null,
  p_ret boolean default null, p_ret_valor int default null, p_ret_nota text default null,
  p_rut_pend boolean default false, p_anexo_pend boolean default false,
  p_hosp_desde date default null, p_hosp_hasta date default null) returns void
language plpgsql security definer set search_path = public as $$
declare r reportes;
begin
  select * into r from reportes where id = p_id for update;
  if not found or r.tecnico <> auth.uid() then raise exception 'Reporte no encontrado.'; end if;
  if r.legalizacion_id is not null then raise exception 'Este reporte ya fue legalizado como no aprobado; no se puede corregir.'; end if;
  if r.estado <> 'rechazado' then raise exception 'Solo se pueden corregir reportes rechazados.'; end if;
  if p_monto is null or p_monto <= 0 then raise exception 'Monto no válido.'; end if;
  if split_part(p_soporte,'/',1) <> auth.uid()::text or (p_rut is not null and split_part(p_rut,'/',1) <> auth.uid()::text) then
    raise exception 'Archivo de soporte no válido.'; end if;
  perform validar_gasto(p_concepto, p_subtipo, p_descripcion, p_fecha);
  update reportes set fecha_gasto = p_fecha, concepto_id = p_concepto, subtipo = nullif(p_subtipo,''),
    descripcion = nullif(trim(p_descripcion),''), noches = greatest(coalesce(p_noches,1),1), monto = p_monto,
    factura_electronica = p_fe, soporte_path = p_soporte, rut_path = case when p_fe then null else p_rut end, anexo_path = p_anexo,
    rut_pendiente = coalesce(p_rut_pend, false), anexo_pendiente = coalesce(p_anexo_pend, false),
    hospedaje_desde = p_hosp_desde, hospedaje_hasta = p_hosp_hasta,
    retencion = p_ret, retencion_valor = p_ret_valor, retencion_nota = p_ret_nota,
    observaciones = nullif(trim(p_obs),''), estado = 'pendiente', aprobado = null, reenvios = reenvios + 1
  where id = p_id;
  insert into historial (reporte_id, texto) values (p_id, 'Corregido y reenviado');
end $$;
revoke all on function public.reenviar_reporte(bigint, date, text, text, text, int, int, boolean, text, text, text, text, boolean, int, text, boolean, boolean, date, date) from public, anon;
grant execute on function public.reenviar_reporte(bigint, date, text, text, text, int, int, boolean, text, text, text, text, boolean, int, text, boolean, boolean, date, date) to authenticated;

-- ---------- Conceptos: dónde se usan ----------
alter table public.conceptos add column if not exists en_viaticos boolean not null default true;
alter table public.conceptos add column if not exists en_caja boolean not null default true;

-- ---------- Caja menor ----------
create table if not exists public.caja_menor (
  id bigint generated always as identity primary key,
  fecha date not null default public.hoy_local(),
  concepto_id text not null references public.conceptos(id),
  descripcion text,
  monto integer not null check (monto > 0),
  entregado_a text not null check (length(trim(entregado_a)) > 1),
  soporte_path text,
  creado_por uuid not null references public.perfiles(id) default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists caja_menor_fecha on public.caja_menor(fecha);
alter table public.caja_menor enable row level security;
drop policy if exists "admin caja menor" on public.caja_menor;
create policy "admin caja menor" on public.caja_menor for all to authenticated using (es_admin()) with check (es_admin());
grant select, insert, update, delete on public.caja_menor to authenticated;

-- ---------- Cuentas de cobro ----------
create table if not exists public.cuentas_cobro (
  id bigint generated always as identity primary key,
  fecha date not null default public.hoy_local(),
  beneficiario text not null check (length(trim(beneficiario)) > 1),
  documento text,
  concepto text not null check (length(trim(concepto)) > 1),
  descripcion text,
  valor integer not null check (valor > 0),
  soporte_path text,
  creado_por uuid not null references public.perfiles(id) default auth.uid(),
  created_at timestamptz not null default now(),
  siigo_numero text,
  generada_por uuid references public.perfiles(id),
  generada_at timestamptz,
  anulada boolean not null default false
);
create index if not exists cuentas_cobro_pend on public.cuentas_cobro(generada_at);
alter table public.cuentas_cobro enable row level security;
drop policy if exists "ver cuentas de cobro" on public.cuentas_cobro;
create policy "ver cuentas de cobro" on public.cuentas_cobro for select to authenticated using (es_admin() or tiene_acceso('fac'));
drop policy if exists "admin crea cuentas de cobro" on public.cuentas_cobro;
create policy "admin crea cuentas de cobro" on public.cuentas_cobro for insert to authenticated
  with check (es_admin() and siigo_numero is null and generada_at is null);
drop policy if exists "admin edita cuentas de cobro" on public.cuentas_cobro;
create policy "admin edita cuentas de cobro" on public.cuentas_cobro for update to authenticated
  using (es_admin() and generada_at is null) with check (es_admin() and generada_at is null);
drop policy if exists "admin borra cuentas de cobro" on public.cuentas_cobro;
create policy "admin borra cuentas de cobro" on public.cuentas_cobro for delete to authenticated using (es_admin() and generada_at is null);
grant select, insert, update, delete on public.cuentas_cobro to authenticated;

-- ---------- Facturación ----------
alter table public.reportes add column if not exists doc_soporte_num text;
alter table public.reportes add column if not exists doc_soporte_at timestamptz;
alter table public.reportes add column if not exists doc_soporte_por uuid references public.perfiles(id);

drop policy if exists "facturacion ve reportes" on public.reportes;
create policy "facturacion ve reportes" on public.reportes for select to authenticated using (tiene_acceso('fac'));
drop policy if exists "facturacion ve soportes" on storage.objects;
create policy "facturacion ve soportes" on storage.objects for select to authenticated
  using (bucket_id = 'soportes' and public.tiene_acceso('fac'));

-- Registrar el documento soporte (número de comprobante Siigo) de un gasto aprobado
create or replace function public.registrar_doc_soporte(p_id bigint, p_numero text) returns void
language plpgsql security definer set search_path = public as $$
declare r reportes;
begin
  if not tiene_acceso('fac') then raise exception 'No tienes acceso al módulo de facturación.'; end if;
  if coalesce(trim(p_numero),'') = '' then raise exception 'Escribe el número del comprobante de Siigo.'; end if;
  select * into r from reportes where id = p_id for update;
  if not found then raise exception 'Reporte no encontrado.'; end if;
  if r.estado not in ('aprobado','parcial') then raise exception 'Solo se registran gastos aprobados.'; end if;
  update reportes set doc_soporte_num = trim(p_numero), doc_soporte_at = now(), doc_soporte_por = auth.uid() where id = p_id;
  insert into historial (reporte_id, texto) values (p_id,
    case when r.doc_soporte_num is null then 'Documento soporte registrado en Siigo: ' || trim(p_numero)
         else 'Documento soporte corregido: ' || r.doc_soporte_num || ' → ' || trim(p_numero) end);
end $$;

-- Marcar una cuenta de cobro como generada (número de comprobante Siigo)
create or replace function public.generar_cuenta_cobro(p_id bigint, p_numero text) returns void
language plpgsql security definer set search_path = public as $$
declare c cuentas_cobro;
begin
  if not tiene_acceso('fac') then raise exception 'No tienes acceso al módulo de facturación.'; end if;
  if coalesce(trim(p_numero),'') = '' then raise exception 'Escribe el número del comprobante de Siigo.'; end if;
  select * into c from cuentas_cobro where id = p_id for update;
  if not found then raise exception 'Cuenta de cobro no encontrada.'; end if;
  if c.anulada then raise exception 'La cuenta de cobro está anulada.'; end if;
  update cuentas_cobro set siigo_numero = trim(p_numero), generada_por = auth.uid(),
         generada_at = coalesce(generada_at, now()) where id = p_id;
end $$;

-- Un gasto con documento soporte ya no se puede rechazar ni devolver a revisión
create or replace function public.proteger_doc_soporte() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.doc_soporte_num is not null and new.estado in ('rechazado','pendiente') and old.estado in ('aprobado','parcial') then
    raise exception 'Este gasto ya tiene documento soporte en Siigo (%); no se puede rechazar.', old.doc_soporte_num;
  end if;
  return new;
end $$;
drop trigger if exists proteger_doc_soporte on public.reportes;
create trigger proteger_doc_soporte before update of estado on public.reportes
  for each row execute function public.proteger_doc_soporte();

revoke all on function public.registrar_doc_soporte(bigint, text) from public, anon;
revoke all on function public.generar_cuenta_cobro(bigint, text) from public, anon;
grant execute on function public.registrar_doc_soporte(bigint, text) to authenticated;
grant execute on function public.generar_cuenta_cobro(bigint, text) to authenticated;

do $$ begin
  alter publication supabase_realtime add table public.caja_menor;
exception when others then null; end $$;
do $$ begin
  alter publication supabase_realtime add table public.cuentas_cobro;
exception when others then null; end $$;
do $$ begin
  alter publication supabase_realtime add table public.accesos;
exception when others then null; end $$;
-- =====================================================================
--  Migración 010: Caja menor como módulo propio, con entradas y saldo
--   accesos 'caj': usuario registra gastos y ve el saldo · admin registra entradas, conceptos y corrige
-- =====================================================================
alter table public.accesos drop constraint if exists accesos_modulo_check;
alter table public.accesos add constraint accesos_modulo_check check (modulo in ('via','evi','fac','caj'));

-- Quien ya administra viáticos (y no es administrador general) conserva la caja menor como administrador
insert into public.accesos (usuario, modulo, nivel)
select usuario, 'caj', 'admin' from public.accesos where modulo = 'via' and nivel = 'admin'
on conflict do nothing;

-- Entradas de dinero a la caja
create table if not exists public.caja_entradas (
  id bigint generated always as identity primary key,
  fecha date not null default public.hoy_local(),
  monto integer not null check (monto > 0),
  origen text not null check (length(trim(origen)) > 1),
  nota text,
  soporte_path text,
  creado_por uuid not null references public.perfiles(id) default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists caja_entradas_fecha on public.caja_entradas(fecha);
alter table public.caja_entradas enable row level security;
drop policy if exists "ver entradas caja" on public.caja_entradas;
create policy "ver entradas caja" on public.caja_entradas for select to authenticated using (tiene_acceso('caj'));
drop policy if exists "admin entradas caja" on public.caja_entradas;
create policy "admin entradas caja" on public.caja_entradas for insert to authenticated with check (es_admin_mod('caj'));
drop policy if exists "admin borra entradas caja" on public.caja_entradas;
create policy "admin borra entradas caja" on public.caja_entradas for delete to authenticated using (es_admin_mod('caj'));
grant select, insert, delete on public.caja_entradas to authenticated;

-- Gastos: cualquiera con acceso registra y ve; borra el administrador o el mismo usuario el mismo día
drop policy if exists "admin caja menor" on public.caja_menor;
drop policy if exists "ver caja menor" on public.caja_menor;
create policy "ver caja menor" on public.caja_menor for select to authenticated using (tiene_acceso('caj'));
drop policy if exists "registrar caja menor" on public.caja_menor;
create policy "registrar caja menor" on public.caja_menor for insert to authenticated
  with check (tiene_acceso('caj') and creado_por = auth.uid());
drop policy if exists "borrar caja menor" on public.caja_menor;
create policy "borrar caja menor" on public.caja_menor for delete to authenticated
  using (es_admin_mod('caj') or (creado_por = auth.uid() and (created_at at time zone 'America/Bogota')::date = hoy_local()));
drop policy if exists "admin edita caja menor" on public.caja_menor;
create policy "admin edita caja menor" on public.caja_menor for update to authenticated using (es_admin_mod('caj')) with check (es_admin_mod('caj'));

-- El administrador de caja crea conceptos propios de caja menor
drop policy if exists "caja crea conceptos" on public.conceptos;
create policy "caja crea conceptos" on public.conceptos for insert to authenticated
  with check (es_admin_mod('caj') and not en_viaticos and en_caja);

-- Saldo mínimo para alertar
alter table public.config add column if not exists caja_minimo integer not null default 0 check (caja_minimo >= 0);
create or replace function public.fijar_minimo_caja(p_valor int) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not es_admin_mod('caj') then raise exception 'Solo el administrador de caja menor puede cambiar el saldo mínimo.'; end if;
  update config set caja_minimo = greatest(coalesce(p_valor, 0), 0) where id = 1;
end $$;
revoke all on function public.fijar_minimo_caja(int) from public, anon;
grant execute on function public.fijar_minimo_caja(int) to authenticated;

-- Soportes de caja visibles para quienes tienen el módulo (carpeta {uid}/caj/...)
drop policy if exists "ver soportes caja" on storage.objects;
create policy "ver soportes caja" on storage.objects for select to authenticated
  using (bucket_id = 'soportes' and (storage.foldername(name))[2] = 'caj' and public.tiene_acceso('caj'));

do $$ begin
  alter publication supabase_realtime add table public.caja_entradas;
exception when others then null; end $$;
