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
