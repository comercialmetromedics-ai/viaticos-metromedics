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
