-- Escala 5x2 · Horas e demandas
-- Execute no SQL Editor do Supabase antes de configurar o app.
-- Nunca coloque a chave service_role no navegador.

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create extension if not exists btree_gist with schema extensions;

-- Supabase projects may already have btree_gist installed in public.
do $move$
begin
  if exists (
    select 1
    from pg_extension e
    join pg_namespace n on n.oid = e.extnamespace
    where e.extname = 'btree_gist'
      and n.nspname <> 'extensions'
  ) then
    alter extension btree_gist set schema extensions;
  end if;
end
$move$;

-- Internal authorization and trigger functions stay outside exposed API schemas.
create schema if not exists private;
revoke all on schema private from public;
revoke all on schema private from anon;
grant usage on schema private to authenticated;

-- O email é o identificador da conta Auth. O person_id é o ID estável
-- do cadastro da pessoa na escala (S.people[].id).
create table if not exists public.staff_profiles (
  email text primary key check (email = lower(trim(email))),
  person_id text,
  role text not null default 'collaborator'
    check (role in ('manager','collaborator')),
  created_at timestamptz not null default now()
);
create unique index if not exists staff_profiles_person_unique
  on public.staff_profiles(person_id) where person_id is not null;

create or replace function private.current_staff_email()
returns text language sql stable security definer
set search_path = ''
as $fn$
  select lower(coalesce((select auth.jwt()->>'email'),''))
  where (select auth.uid()) is not null
$fn$;

create or replace function private.current_staff_role()
returns text language sql stable security definer
set search_path = ''
as $fn$
  select role from public.staff_profiles
  where (select auth.uid()) is not null
    and email = lower(coalesce((select auth.jwt()->>'email'),''))
  limit 1
$fn$;

create or replace function private.current_staff_person_id()
returns text language sql stable security definer
set search_path = ''
as $fn$
  select person_id from public.staff_profiles
  where (select auth.uid()) is not null
    and email = lower(coalesce((select auth.jwt()->>'email'),''))
  limit 1
$fn$;

create or replace function private.is_hours_manager()
returns boolean language sql stable security definer
set search_path = ''
as $fn$
  select coalesce((select auth.uid()) is not null and private.current_staff_role() = 'manager', false)
$fn$;

revoke all on function private.current_staff_email() from public;
revoke all on function private.current_staff_role() from public;
revoke all on function private.current_staff_person_id() from public;
revoke all on function private.is_hours_manager() from public;
grant execute on function private.current_staff_email() to authenticated;
grant execute on function private.current_staff_role() to authenticated;
grant execute on function private.current_staff_person_id() to authenticated;
grant execute on function private.is_hours_manager() to authenticated;

create table if not exists public.projects (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(trim(name)) between 2 and 100),
  description text not null default '' check (char_length(description) <= 500),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists projects_name_ci_unique
  on public.projects (lower(trim(name)));

create table if not exists public.time_entries (
  id uuid primary key default gen_random_uuid(),
  person_id text not null,
  project_id uuid not null references public.projects(id) on delete restrict,
  work_date date not null,
  task text not null check (char_length(trim(task)) between 2 and 180),
  start_time time,
  end_time time,
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint time_entries_time_pair check (
    (start_time is null and end_time is null) or
    (start_time is not null and end_time is not null and end_time > start_time)
  )
);
create index if not exists time_entries_date_person_idx
  on public.time_entries (work_date desc, person_id);
create index if not exists time_entries_project_idx
  on public.time_entries (project_id);
create index if not exists time_entries_created_by_idx
  on public.time_entries (created_by);

-- Restrição GiST: evita sobreposição inclusive em gravações concorrentes.
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'time_entries_no_overlap'
      and conrelid = 'public.time_entries'::regclass
  ) then
    alter table public.time_entries
      add constraint time_entries_no_overlap
      exclude using gist (
        person_id extensions.gist_text_ops with =,
        work_date extensions.gist_date_ops with =,
        tsrange(
          (work_date + start_time)::timestamp,
          (work_date + end_time)::timestamp,
          '[)'
        ) with &&
      )
      where (start_time is not null);
  end if;
end
$$;

create or replace function public.set_hours_updated_at()
returns trigger language plpgsql
set search_path = public
as $fn$
begin
  new.updated_at = now();
  return new;
end
$fn$;
drop trigger if exists projects_set_updated_at on public.projects;
create trigger projects_set_updated_at
before update on public.projects
for each row execute function public.set_hours_updated_at();
drop trigger if exists time_entries_set_updated_at on public.time_entries;
create trigger time_entries_set_updated_at
before update on public.time_entries
for each row execute function public.set_hours_updated_at();

alter table public.staff_profiles enable row level security;
alter table public.projects enable row level security;
alter table public.time_entries enable row level security;

grant select, insert, update, delete on public.staff_profiles to authenticated;
grant select, insert, update, delete on public.projects to authenticated;
grant select, insert, update, delete on public.time_entries to authenticated;

-- Cada pessoa só pode consultar seu vínculo. Gestores administram os vínculos.
drop policy if exists "staff can read own profile; managers read all" on public.staff_profiles;
create policy "staff can read own profile; managers read all"
on public.staff_profiles for select to authenticated
using (email = (select private.current_staff_email()) or (select private.is_hours_manager()));

drop policy if exists "managers insert profiles" on public.staff_profiles;
create policy "managers insert profiles"
on public.staff_profiles for insert to authenticated
with check ((select private.is_hours_manager()));

drop policy if exists "managers update profiles" on public.staff_profiles;
create policy "managers update profiles"
on public.staff_profiles for update to authenticated
using ((select private.is_hours_manager()))
with check ((select private.is_hours_manager()));

drop policy if exists "managers delete profiles" on public.staff_profiles;
create policy "managers delete profiles"
on public.staff_profiles for delete to authenticated
using ((select private.is_hours_manager()));

-- O catálogo é visível a membros vinculados. Somente gestores o mantêm.
drop policy if exists "team can read projects" on public.projects;
create policy "team can read projects"
on public.projects for select to authenticated
using ((select private.current_staff_role()) in ('manager','collaborator'));

drop policy if exists "managers insert projects" on public.projects;
create policy "managers insert projects"
on public.projects for insert to authenticated
with check ((select private.is_hours_manager()));

drop policy if exists "managers update projects" on public.projects;
create policy "managers update projects"
on public.projects for update to authenticated
using ((select private.is_hours_manager()))
with check ((select private.is_hours_manager()));

drop policy if exists "managers delete projects" on public.projects;
create policy "managers delete projects"
on public.projects for delete to authenticated
using ((select private.is_hours_manager()));


-- Auditoria e validação de projeto no servidor.
-- O autor original não pode ser alterado por chamadas diretas à API.
-- Projeto inativo não recebe novos apontamentos nem pode ser escolhido numa edição.
create or replace function public.protect_time_entry_metadata()
returns trigger
language plpgsql
set search_path = public
as $fn$
begin
  if tg_op = 'UPDATE' then
    if new.created_by is distinct from old.created_by then
      raise exception 'O autor original do apontamento não pode ser alterado.'
        using errcode = '42501';
    end if;

    if new.project_id is distinct from old.project_id then
      if not exists (
        select 1 from public.projects p
        where p.id = new.project_id and p.active = true
      ) then
        raise exception 'O projeto está inativo ou não existe.'
          using errcode = '23514';
      end if;
    end if;
  elsif tg_op = 'INSERT' then
    if not exists (
      select 1 from public.projects p
      where p.id = new.project_id and p.active = true
    ) then
      raise exception 'O projeto está inativo ou não existe.'
        using errcode = '23514';
    end if;
  end if;

  return new;
end
$fn$;

drop trigger if exists time_entries_protect_metadata on public.time_entries;
create trigger time_entries_protect_metadata
before insert or update on public.time_entries
for each row execute function public.protect_time_entry_metadata();

-- Gestores consultam a equipe; colaboradores consultam apenas seus apontamentos.
drop policy if exists "read own entries or all as manager" on public.time_entries;
create policy "read own entries or all as manager"
on public.time_entries for select to authenticated
using (
  (select private.is_hours_manager()) or
  ((select private.current_staff_role()) = 'collaborator'
    and person_id = (select private.current_staff_person_id()))
);

drop policy if exists "insert own entries or manager entries" on public.time_entries;
create policy "insert own entries or manager entries"
on public.time_entries for insert to authenticated
with check (
  (select private.is_hours_manager()) or
  ((select private.current_staff_role()) = 'collaborator'
    and person_id = (select private.current_staff_person_id())
    and created_by = (select auth.uid())
    and exists (
      select 1 from public.projects p
      where p.id = project_id and p.active = true
    ))
);

drop policy if exists "update own entries or manager entries" on public.time_entries;
create policy "update own entries or manager entries"
on public.time_entries for update to authenticated
using (
  (select private.is_hours_manager()) or
  ((select private.current_staff_role()) = 'collaborator'
    and person_id = (select private.current_staff_person_id()))
)
with check (
  (select private.is_hours_manager()) or
  ((select private.current_staff_role()) = 'collaborator'
    and person_id = (select private.current_staff_person_id()))
);

drop policy if exists "delete own entries or manager entries" on public.time_entries;
create policy "delete own entries or manager entries"
on public.time_entries for delete to authenticated
using (
  (select private.is_hours_manager()) or
  ((select private.current_staff_role()) = 'collaborator'
    and person_id = (select private.current_staff_person_id()))
);

-- Primeiro acesso: a pessoa cria a conta Auth pelo próprio app.
-- Depois o gestor vincula o e-mail ao ID de Pessoas:
-- insert into public.staff_profiles(email,person_id,role)
-- values ('gestor@empresa.com', null, 'manager')
-- on conflict (email) do update set role='manager', person_id=null;
--
-- insert into public.staff_profiles(email,person_id,role)
-- values ('colaborador@empresa.com', 'ID_DA_PESSOA_NO_APP', 'collaborator')
-- on conflict (email) do update
-- set person_id=excluded.person_id, role='collaborator';


-- ============================================================
-- Fechamento mensal de horas e demandas
-- ============================================================

create table if not exists public.period_closures (
  period_month date primary key
    check (period_month = date_trunc('month', period_month)::date),
  is_closed boolean not null default false,
  note text not null default '' check (char_length(note) <= 500),
  closed_by_email text,
  closed_at timestamptz,
  reopened_by_email text,
  reopened_at timestamptz,
  updated_at timestamptz not null default now()
);

-- Snapshot do conteúdo no instante do fechamento. ADD COLUMN permite atualizar
-- instalações que já tenham criado a tabela antes desta versão.
alter table public.period_closures
  add column if not exists entry_count integer not null default 0,
  add column if not exists reported_minutes integer not null default 0,
  add column if not exists people_count integer not null default 0,
  add column if not exists projects_count integer not null default 0;

create table if not exists public.period_closure_events (
  id uuid primary key default gen_random_uuid(),
  period_month date not null
    references public.period_closures(period_month) on delete restrict,
  event_type text not null check (event_type in ('closed','reopened')),
  actor_email text not null,
  note text not null default '',
  occurred_at timestamptz not null default now()
);

create index if not exists period_closure_events_month_idx
  on public.period_closure_events(period_month, occurred_at desc);

alter table public.period_closures enable row level security;
alter table public.period_closure_events enable row level security;

grant select, insert, update on public.period_closures to authenticated;
grant select on public.period_closure_events to authenticated;

drop policy if exists "team can read period closures" on public.period_closures;
drop policy if exists "managers read period closures" on public.period_closures;
create policy "managers read period closures"
on public.period_closures for select to authenticated
using ((select private.is_hours_manager()));

drop policy if exists "managers create period closures" on public.period_closures;
create policy "managers create period closures"
on public.period_closures for insert to authenticated
with check ((select private.is_hours_manager()));

drop policy if exists "managers update period closures" on public.period_closures;
create policy "managers update period closures"
on public.period_closures for update to authenticated
using ((select private.is_hours_manager()))
with check ((select private.is_hours_manager()));

drop policy if exists "managers read closure audit" on public.period_closure_events;
create policy "managers read closure audit"
on public.period_closure_events for select to authenticated
using ((select private.is_hours_manager()));

-- Serializa lançamentos e fechamento para impedir corrida entre uma gravação
-- e o fechamento da mesma competência.
create or replace function private.lock_hours_month(p_month date)
returns void
language plpgsql
security definer
set search_path = ''
as $fn$
begin
  perform pg_advisory_xact_lock(
    hashtextextended('hours-month:' || to_char(date_trunc('month', p_month), 'YYYY-MM'), 0)
  );
end
$fn$;

revoke all on function private.lock_hours_month(date) from public;

create or replace function private.prepare_period_closure()
returns trigger
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  actor text := lower(coalesce(auth.jwt()->>'email',''));
  should_snapshot boolean := false;
begin
  if not private.is_hours_manager() then
    raise exception 'Somente o gestor de horas pode fechar ou reabrir uma competência.'
      using errcode = '42501';
  end if;

  perform private.lock_hours_month(new.period_month);

  if new.is_closed
     and date_trunc('month', new.period_month)::date >=
         date_trunc('month', (now() at time zone 'America/Sao_Paulo')::date)::date then
    raise exception 'Só é possível fechar competências já encerradas.'
      using errcode = '23514';
  end if;

  if tg_op = 'UPDATE' then
    if old.period_month is distinct from new.period_month then
      raise exception 'A competência de um fechamento não pode ser alterada.'
        using errcode = '23514';
    end if;

    if old.is_closed = true and new.is_closed = false then
      if char_length(trim(coalesce(new.note,''))) < 8 then
        raise exception 'Informe uma justificativa de pelo menos 8 caracteres para reabrir a competência.'
          using errcode = '23514';
      end if;
      new.reopened_by_email := actor;
      new.reopened_at := now();
      -- Preserva o último snapshot fechado para consulta e auditoria.
      new.closed_by_email := old.closed_by_email;
      new.closed_at := old.closed_at;
      new.entry_count := old.entry_count;
      new.reported_minutes := old.reported_minutes;
      new.people_count := old.people_count;
      new.projects_count := old.projects_count;
    elsif old.is_closed = false and new.is_closed = true then
      new.closed_by_email := actor;
      new.closed_at := now();
      new.reopened_by_email := null;
      new.reopened_at := null;
      should_snapshot := true;
    else
      -- Uma edição sem mudança de estado não pode reescrever a auditoria,
      -- o motivo, nem os números congelados no último fechamento.
      new.closed_by_email := old.closed_by_email;
      new.closed_at := old.closed_at;
      new.reopened_by_email := old.reopened_by_email;
      new.reopened_at := old.reopened_at;
      new.note := old.note;
      new.entry_count := old.entry_count;
      new.reported_minutes := old.reported_minutes;
      new.people_count := old.people_count;
      new.projects_count := old.projects_count;
    end if;
  else
    if new.is_closed then
      new.closed_by_email := actor;
      new.closed_at := now();
      new.reopened_by_email := null;
      new.reopened_at := null;
      should_snapshot := true;
    end if;
  end if;

  if should_snapshot then
    select
      count(*)::integer,
      coalesce(sum(
        case when e.start_time is not null and e.end_time is not null
          then extract(epoch from (e.end_time - e.start_time)) / 60
          else 0 end
      ),0)::integer,
      count(distinct e.person_id)::integer,
      count(distinct e.project_id)::integer
    into new.entry_count, new.reported_minutes, new.people_count, new.projects_count
    from public.time_entries e
    where e.work_date >= new.period_month
      and e.work_date < (new.period_month + interval '1 month')::date;
  end if;

  new.updated_at := now();
  return new;
end
$fn$;

drop trigger if exists period_closures_prepare on public.period_closures;
create trigger period_closures_prepare
before insert or update on public.period_closures
for each row execute function private.prepare_period_closure();

create or replace function private.audit_period_closure()
returns trigger
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  actor text := lower(coalesce(auth.jwt()->>'email',''));
  action text;
begin
  if tg_op = 'INSERT' then
    if new.is_closed then
      action := 'closed';
    else
      return new;
    end if;
  elsif tg_op = 'UPDATE' then
    if old.is_closed is distinct from new.is_closed then
      action := case when new.is_closed then 'closed' else 'reopened' end;
    else
      return new;
    end if;
  else
    return new;
  end if;

  insert into public.period_closure_events(period_month, event_type, actor_email, note)
  values (new.period_month, action, actor, coalesce(new.note,''));

  return new;
end
$fn$;

drop trigger if exists period_closures_audit on public.period_closures;
create trigger period_closures_audit
after insert or update on public.period_closures
for each row execute function private.audit_period_closure();

-- A trava vale para colaboradores e gestores. Para editar um mês fechado,
-- o gestor precisa reabrir a competência explicitamente.
create or replace function private.guard_closed_hours_period()
returns trigger
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  months date[] := array[]::date[];
  month_item date;
begin
  if tg_op = 'DELETE' then
    months := array_append(months, date_trunc('month', old.work_date)::date);
  elsif tg_op = 'UPDATE' then
    months := array_append(months, date_trunc('month', old.work_date)::date);
    months := array_append(months, date_trunc('month', new.work_date)::date);
  elsif tg_op = 'INSERT' then
    months := array_append(months, date_trunc('month', new.work_date)::date);
  end if;

  select coalesce(array_agg(distinct m order by m), array[]::date[])
    into months
  from unnest(months) as m;

  foreach month_item in array months loop
    perform private.lock_hours_month(month_item);
    if exists (
      select 1
      from public.period_closures c
      where c.period_month = month_item
        and c.is_closed = true
    ) then
      raise exception 'A competência % está fechada. Solicite ao gestor a reabertura antes de alterar apontamentos.',
        to_char(month_item, 'MM/YYYY')
        using errcode = '55000';
    end if;
  end loop;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end
$fn$;

drop trigger if exists time_entries_guard_closed_period on public.time_entries;
create trigger time_entries_guard_closed_period
before insert or update or delete on public.time_entries
for each row execute function private.guard_closed_hours_period();


-- Estatísticas da competência com respeito às políticas RLS:
-- cada colaborador vê apenas os próprios totais; gestor vê a equipe.
-- Colaboradores recebem apenas o estado da competência, sem acesso ao
-- snapshot gerencial (totais da equipe, autoria e metadados do fechamento).

create or replace function public.hours_period_stats(p_month date)
returns table (
  entry_count bigint,
  reported_minutes bigint,
  people_count bigint,
  projects_count bigint
)
language sql
stable
security invoker
set search_path = public
as $fn$
  select
    count(*)::bigint,
    coalesce(sum(
      case when e.start_time is not null and e.end_time is not null
        then extract(epoch from (e.end_time - e.start_time)) / 60
        else 0 end
    ), 0)::bigint,
    count(distinct e.person_id)::bigint,
    count(distinct e.project_id)::bigint
  from public.time_entries e
  where e.work_date >= date_trunc('month', p_month)::date
    and e.work_date < (date_trunc('month', p_month) + interval '1 month')::date
$fn$;

revoke all on function public.hours_period_stats(date) from public;
grant execute on function public.hours_period_stats(date) to authenticated;


-- ============================================================
-- Supabase Realtime publication + safe closure status channel
-- ============================================================

-- Collaborators may read only the open/closed flag, not the manager-only
-- closure row, frozen team totals, audit actor or administrative note.
create table if not exists public.period_closure_status (
  period_month date primary key
    check (period_month = date_trunc('month', period_month)::date),
  is_closed boolean not null default false,
  updated_at timestamptz not null default now()
);

alter table public.period_closure_status enable row level security;
grant select on public.period_closure_status to authenticated;

drop policy if exists "team read period closure status" on public.period_closure_status;
create policy "team read period closure status"
on public.period_closure_status for select to authenticated
using ((select private.current_staff_role()) in ('manager','collaborator'));

create or replace function public.hours_period_is_closed(p_month date)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $fn$
  select coalesce((
    select c.is_closed
    from public.period_closure_status c
    where c.period_month = date_trunc('month', p_month)::date
  ), false)
$fn$;

revoke all on function public.hours_period_is_closed(date) from public;
grant execute on function public.hours_period_is_closed(date) to authenticated;

create or replace function private.sync_period_closure_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $fn$
begin
  if tg_op = 'DELETE' then
    delete from public.period_closure_status
    where period_month = old.period_month;
    return old;
  end if;

  insert into public.period_closure_status(period_month,is_closed,updated_at)
  values (new.period_month,new.is_closed,now())
  on conflict (period_month) do update
    set is_closed = excluded.is_closed,
        updated_at = excluded.updated_at;
  return new;
end
$fn$;

drop trigger if exists period_closures_sync_status on public.period_closures;
create trigger period_closures_sync_status
after insert or update or delete on public.period_closures
for each row execute function private.sync_period_closure_status();

-- Backfill status rows if this schema is applied to a database that already
-- has monthly closure records.
insert into public.period_closure_status(period_month,is_closed,updated_at)
select period_month,is_closed,now()
from public.period_closures
on conflict (period_month) do update
  set is_closed = excluded.is_closed,
      updated_at = excluded.updated_at;

-- Supabase Realtime listens only to the tables needed by the live UI.
-- The block is a no-op on plain PostgreSQL test databases without this
-- Supabase-managed publication.
do $$
declare
  table_name text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach table_name in array array['time_entries','projects','period_closure_status'] loop
      if not exists (
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime'
          and schemaname = 'public'
          and tablename = table_name
      ) then
        execute format('alter publication supabase_realtime add table public.%I',table_name);
      end if;
    end loop;
  end if;
end
$$;


-- Do not expose trigger-only functions as RPC endpoints.
revoke all on function public.set_hours_updated_at() from public;
revoke all on function public.protect_time_entry_metadata() from public;
revoke all on function private.prepare_period_closure() from public;
revoke all on function private.audit_period_closure() from public;
revoke all on function private.guard_closed_hours_period() from public;
revoke all on function private.sync_period_closure_status() from public;

-- ============================================================
-- Access model v2: UUID identities, Admin Master and delegated permissions
-- ============================================================

-- The older e-mail based profile table is intentionally converted in place.
-- There were no production profiles at the time of this migration.
drop policy if exists "staff can read own profile; managers read all" on public.staff_profiles;
drop policy if exists "managers insert profiles" on public.staff_profiles;
drop policy if exists "managers update profiles" on public.staff_profiles;
drop policy if exists "managers delete profiles" on public.staff_profiles;
drop policy if exists "team can read projects" on public.projects;
drop policy if exists "managers insert projects" on public.projects;
drop policy if exists "managers update projects" on public.projects;
drop policy if exists "managers delete projects" on public.projects;
drop policy if exists "read own entries or all as manager" on public.time_entries;
drop policy if exists "insert own entries or manager entries" on public.time_entries;
drop policy if exists "update own entries or manager entries" on public.time_entries;
drop policy if exists "delete own entries or manager entries" on public.time_entries;
drop policy if exists "managers read period closures" on public.period_closures;
drop policy if exists "managers create period closures" on public.period_closures;
drop policy if exists "managers update period closures" on public.period_closures;
drop policy if exists "managers read closure audit" on public.period_closure_events;
drop policy if exists "team read period closure status" on public.period_closure_status;

drop function if exists private.current_staff_email();
drop function if exists private.current_staff_role();
drop function if exists private.current_staff_person_id();
drop function if exists private.is_hours_manager();
drop function if exists private.is_active_staff();
drop function if exists private.can_manage_schedule();
drop function if exists private.can_manage_hours();
drop function if exists private.is_admin_master();

alter table public.staff_profiles drop constraint if exists staff_profiles_pkey;
alter table public.staff_profiles drop constraint if exists staff_profiles_role_check;
alter table public.staff_profiles drop column if exists email;
alter table public.staff_profiles
  add column if not exists auth_user_id uuid,
  add column if not exists display_name text,
  add column if not exists can_manage_schedule boolean not null default false,
  add column if not exists can_manage_hours boolean not null default false,
  add column if not exists must_change_password boolean not null default false,
  add column if not exists is_active boolean not null default true,
  add column if not exists updated_at timestamptz not null default now();

alter table public.staff_profiles
  alter column auth_user_id set not null,
  alter column display_name set not null,
  alter column role set default 'collaborator',
  add constraint staff_profiles_pkey primary key (auth_user_id),
  add constraint staff_profiles_auth_user_fk foreign key (auth_user_id)
    references auth.users(id) on delete cascade,
  add constraint staff_profiles_role_check
    check (role in ('admin_master','manager','collaborator')),
  add constraint staff_profiles_capability_check
    check (
      (role = 'admin_master' and can_manage_schedule and can_manage_hours and person_id is null)
      or (role = 'manager' and (can_manage_schedule or can_manage_hours))
      or (role = 'collaborator' and not can_manage_schedule and not can_manage_hours)
    );

drop index if exists public.staff_profiles_person_unique;
create unique index staff_profiles_person_unique
  on public.staff_profiles(person_id) where person_id is not null;
create unique index if not exists staff_profiles_single_master
  on public.staff_profiles(role) where role = 'admin_master';

alter table public.staff_profiles enable row level security;
revoke all on public.staff_profiles from public, anon, authenticated;
grant select on public.staff_profiles to authenticated;
drop policy if exists "staff read own profile" on public.staff_profiles;
create policy "staff read own profile"
on public.staff_profiles for select to authenticated
using ((select auth.uid()) = auth_user_id and is_active = true);

-- All account provisioning, role assignment, revocation and password resets
-- are handled only by the protected staff-admin Edge Function.

create or replace function private.is_active_staff()
returns boolean language sql stable security definer
set search_path = ''
as $fn$
  select exists (
    select 1 from public.staff_profiles p
    where p.auth_user_id = (select auth.uid())
      and p.is_active = true
      and p.must_change_password = false
  )
$fn$;

create or replace function private.current_staff_role()
returns text language sql stable security definer
set search_path = ''
as $fn$
  select p.role
  from public.staff_profiles p
  where p.auth_user_id = (select auth.uid())
    and p.is_active = true
    and p.must_change_password = false
  limit 1
$fn$;

create or replace function private.current_staff_person_id()
returns text language sql stable security definer
set search_path = ''
as $fn$
  select p.person_id
  from public.staff_profiles p
  where p.auth_user_id = (select auth.uid())
    and p.is_active = true
    and p.must_change_password = false
  limit 1
$fn$;

create or replace function private.can_manage_schedule()
returns boolean language sql stable security definer
set search_path = ''
as $fn$
  select coalesce((
    select p.is_active and not p.must_change_password
      and (p.role = 'admin_master' or p.can_manage_schedule)
    from public.staff_profiles p
    where p.auth_user_id = (select auth.uid())
  ), false)
$fn$;

create or replace function private.can_manage_hours()
returns boolean language sql stable security definer
set search_path = ''
as $fn$
  select coalesce((
    select p.is_active and not p.must_change_password
      and (p.role = 'admin_master' or p.can_manage_hours)
    from public.staff_profiles p
    where p.auth_user_id = (select auth.uid())
  ), false)
$fn$;

create or replace function private.is_admin_master()
returns boolean language sql stable security definer
set search_path = ''
as $fn$
  select exists (
    select 1 from public.staff_profiles p
    where p.auth_user_id = (select auth.uid())
      and p.role = 'admin_master'
      and p.is_active = true
      and p.must_change_password = false
  )
$fn$;

create or replace function private.is_hours_manager()
returns boolean language sql stable security definer
set search_path = ''
as $fn$
  select private.can_manage_hours()
$fn$;

revoke all on function private.is_active_staff() from public, anon;
revoke all on function private.current_staff_role() from public, anon;
revoke all on function private.current_staff_person_id() from public, anon;
revoke all on function private.can_manage_schedule() from public, anon;
revoke all on function private.can_manage_hours() from public, anon;
revoke all on function private.is_admin_master() from public, anon;
revoke all on function private.is_hours_manager() from public, anon;
grant usage on schema private to authenticated;
grant execute on function private.is_active_staff() to authenticated;
grant execute on function private.current_staff_role() to authenticated;
grant execute on function private.current_staff_person_id() to authenticated;
grant execute on function private.can_manage_schedule() to authenticated;
grant execute on function private.can_manage_hours() to authenticated;
grant execute on function private.is_admin_master() to authenticated;
grant execute on function private.is_hours_manager() to authenticated;

-- Usernames are represented internally by opaque, non-mailbox Auth aliases.
-- Only the service-side Edge Functions can read these mappings.
create table if not exists public.staff_login_aliases (
  code_hash text primary key check (code_hash ~ '^[0-9a-f]{64}$'),
  auth_user_id uuid not null unique references auth.users(id) on delete cascade,
  synthetic_email text not null unique,
  created_at timestamptz not null default now()
);
alter table public.staff_login_aliases enable row level security;
revoke all on public.staff_login_aliases from public, anon, authenticated;
grant all on public.staff_login_aliases to service_role;

-- Initial Admin Master bootstrap is provisioned separately with a one-time
-- high-entropy token. Never store that raw token in source control.
create table if not exists public.admin_bootstrap (
  id uuid primary key default gen_random_uuid(),
  token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  expires_at timestamptz not null,
  claimed_at timestamptz,
  created_at timestamptz not null default now()
);
alter table public.admin_bootstrap enable row level security;
revoke all on public.admin_bootstrap from public, anon, authenticated;
grant all on public.admin_bootstrap to service_role;

create or replace function public.resolve_staff_login(p_login_code text)
returns text
language sql stable security definer
set search_path = ''
as $fn$
  select a.synthetic_email
  from public.staff_login_aliases a
  join public.staff_profiles p on p.auth_user_id = a.auth_user_id
  where a.code_hash = encode(
    extensions.digest(convert_to(lower(trim(coalesce(p_login_code,''))), 'UTF8'), 'sha256'),
    'hex'
  )
    and p.is_active = true
  limit 1
$fn$;
revoke all on function public.resolve_staff_login(text) from public, anon, authenticated;
grant execute on function public.resolve_staff_login(text) to service_role;

create or replace function public.claim_admin_bootstrap(p_token_hash text)
returns boolean
language plpgsql security definer
set search_path = ''
as $fn$
declare affected integer := 0;
begin
  update public.admin_bootstrap
    set claimed_at = now()
  where token_hash = p_token_hash
    and claimed_at is null
    and expires_at > now()
    and not exists (
      select 1 from public.staff_profiles p
      where p.role = 'admin_master'
    );
  get diagnostics affected = row_count;
  return affected = 1;
end
$fn$;
revoke all on function public.claim_admin_bootstrap(text) from public, anon, authenticated;
grant execute on function public.claim_admin_bootstrap(text) to service_role;

-- Granular project and time-entry policies.
create policy "active staff can read projects"
on public.projects for select to authenticated
using ((select private.is_active_staff()));

create policy "hours managers create projects"
on public.projects for insert to authenticated
with check ((select private.can_manage_hours()));

create policy "hours managers update projects"
on public.projects for update to authenticated
using ((select private.can_manage_hours()))
with check ((select private.can_manage_hours()));

create policy "hours managers delete projects"
on public.projects for delete to authenticated
using ((select private.can_manage_hours()));

create policy "read own entries or all with hours permission"
on public.time_entries for select to authenticated
using (
  (select private.can_manage_hours()) or
  ((select private.is_active_staff())
    and person_id = (select private.current_staff_person_id()))
);

create policy "insert own entries or manager entries"
on public.time_entries for insert to authenticated
with check (
  (select private.can_manage_hours()) or
  ((select private.is_active_staff())
    and person_id = (select private.current_staff_person_id())
    and created_by = (select auth.uid())
    and exists (
      select 1 from public.projects p
      where p.id = project_id and p.active = true
    ))
);

create policy "update own entries or manager entries"
on public.time_entries for update to authenticated
using (
  (select private.can_manage_hours()) or
  ((select private.is_active_staff())
    and person_id = (select private.current_staff_person_id()))
)
with check (
  (select private.can_manage_hours()) or
  ((select private.is_active_staff())
    and person_id = (select private.current_staff_person_id()))
);

create policy "delete own entries or manager entries"
on public.time_entries for delete to authenticated
using (
  (select private.can_manage_hours()) or
  ((select private.is_active_staff())
    and person_id = (select private.current_staff_person_id()))
);

create policy "hours managers read period closures"
on public.period_closures for select to authenticated
using ((select private.can_manage_hours()));

create policy "hours managers create period closures"
on public.period_closures for insert to authenticated
with check ((select private.can_manage_hours()));

create policy "hours managers update period closures"
on public.period_closures for update to authenticated
using ((select private.can_manage_hours()))
with check ((select private.can_manage_hours()));

create policy "hours managers read closure audit"
on public.period_closure_events for select to authenticated
using ((select private.can_manage_hours()));

drop policy if exists "team read period closure status" on public.period_closure_status;
create policy "active staff read period closure status"
on public.period_closure_status for select to authenticated
using ((select private.is_active_staff()));

-- Preserve an immutable author on every time record, including manager-created
-- entries. A manager can enter work on behalf of someone else, but the actor
-- remains the authenticated manager.
create or replace function public.protect_time_entry_metadata()
returns trigger language plpgsql
set search_path = public
as $fn$
begin
  if tg_op = 'UPDATE' then
    if new.created_by is distinct from old.created_by then
      raise exception 'O autor original do apontamento não pode ser alterado.'
        using errcode = '42501';
    end if;
    if new.project_id is distinct from old.project_id then
      if not exists (
        select 1 from public.projects p
        where p.id = new.project_id and p.active = true
      ) then
        raise exception 'O projeto está inativo ou não existe.'
          using errcode = '23514';
      end if;
    end if;
  elsif tg_op = 'INSERT' then
    if auth.uid() is not null and new.created_by is distinct from auth.uid() then
      raise exception 'O autor do apontamento deve ser o usuário autenticado.'
        using errcode = '42501';
    end if;
    if not exists (
      select 1 from public.projects p
      where p.id = new.project_id and p.active = true
    ) then
      raise exception 'O projeto está inativo ou não existe.'
        using errcode = '23514';
    end if;
  end if;
  return new;
end
$fn$;

-- Convert closure audit data to UUID + the actor's display name.
alter table public.period_closures
  add column if not exists closed_by_user_id uuid,
  add column if not exists closed_by_name text,
  add column if not exists reopened_by_user_id uuid,
  add column if not exists reopened_by_name text;

alter table public.period_closure_events
  add column if not exists actor_user_id uuid,
  add column if not exists actor_name text;

create or replace function private.prepare_period_closure()
returns trigger
language plpgsql security definer
set search_path = ''
as $fn$
declare
  actor uuid := auth.uid();
  actor_name text := coalesce((
    select p.display_name from public.staff_profiles p
    where p.auth_user_id = auth.uid() and p.is_active = true and p.must_change_password = false
  ), 'Usuário');
  should_snapshot boolean := false;
begin
  if not private.can_manage_hours() then
    raise exception 'Somente o gestor de horas pode fechar ou reabrir uma competência.'
      using errcode = '42501';
  end if;
  perform private.lock_hours_month(new.period_month);
  if new.is_closed
     and date_trunc('month', new.period_month)::date >=
         date_trunc('month', (now() at time zone 'America/Sao_Paulo')::date)::date then
    raise exception 'Só é possível fechar competências já encerradas.'
      using errcode = '23514';
  end if;

  if tg_op = 'UPDATE' then
    if old.period_month is distinct from new.period_month then
      raise exception 'A competência de um fechamento não pode ser alterada.'
        using errcode = '23514';
    end if;
    if old.is_closed and not new.is_closed then
      if char_length(trim(coalesce(new.note,''))) < 8 then
        raise exception 'Informe uma justificativa de pelo menos 8 caracteres para reabrir a competência.'
          using errcode = '23514';
      end if;
      new.reopened_by_user_id := actor;
      new.reopened_by_name := actor_name;
      new.reopened_at := now();
      new.closed_by_user_id := old.closed_by_user_id;
      new.closed_by_name := old.closed_by_name;
      new.closed_at := old.closed_at;
      new.entry_count := old.entry_count;
      new.reported_minutes := old.reported_minutes;
      new.people_count := old.people_count;
      new.projects_count := old.projects_count;
    elsif not old.is_closed and new.is_closed then
      new.closed_by_user_id := actor;
      new.closed_by_name := actor_name;
      new.closed_at := now();
      new.reopened_by_user_id := null;
      new.reopened_by_name := null;
      new.reopened_at := null;
      should_snapshot := true;
    else
      new.closed_by_user_id := old.closed_by_user_id;
      new.closed_by_name := old.closed_by_name;
      new.closed_at := old.closed_at;
      new.reopened_by_user_id := old.reopened_by_user_id;
      new.reopened_by_name := old.reopened_by_name;
      new.reopened_at := old.reopened_at;
      new.note := old.note;
      new.entry_count := old.entry_count;
      new.reported_minutes := old.reported_minutes;
      new.people_count := old.people_count;
      new.projects_count := old.projects_count;
    end if;
  elsif new.is_closed then
    new.closed_by_user_id := actor;
    new.closed_by_name := actor_name;
    new.closed_at := now();
    new.reopened_by_user_id := null;
    new.reopened_by_name := null;
    new.reopened_at := null;
    should_snapshot := true;
  end if;

  if should_snapshot then
    select
      count(*)::integer,
      coalesce(sum(case when e.start_time is not null and e.end_time is not null
        then extract(epoch from (e.end_time - e.start_time)) / 60 else 0 end),0)::integer,
      count(distinct e.person_id)::integer,
      count(distinct e.project_id)::integer
    into new.entry_count, new.reported_minutes, new.people_count, new.projects_count
    from public.time_entries e
    where e.work_date >= new.period_month
      and e.work_date < (new.period_month + interval '1 month')::date;
  end if;
  new.updated_at := now();
  return new;
end
$fn$;

create or replace function private.audit_period_closure()
returns trigger
language plpgsql security definer
set search_path = ''
as $fn$
declare
  actor uuid := auth.uid();
  actor_name text := coalesce((
    select p.display_name from public.staff_profiles p
    where p.auth_user_id = auth.uid() and p.is_active = true and p.must_change_password = false
  ), 'Usuário');
  action text;
begin
  if tg_op = 'INSERT' then
    if new.is_closed then action := 'closed'; else return new; end if;
  elsif tg_op = 'UPDATE' then
    if old.is_closed is distinct from new.is_closed then
      action := case when new.is_closed then 'closed' else 'reopened' end;
    else return new;
    end if;
  else return new;
  end if;
  insert into public.period_closure_events(period_month,event_type,actor_user_id,actor_name,note)
  values (new.period_month,action,actor,actor_name,coalesce(new.note,''));
  return new;
end
$fn$;

drop trigger if exists period_closures_prepare on public.period_closures;
create trigger period_closures_prepare
before insert or update on public.period_closures
for each row execute function private.prepare_period_closure();

drop trigger if exists period_closures_audit on public.period_closures;
create trigger period_closures_audit
after insert or update on public.period_closures
for each row execute function private.audit_period_closure();

alter table public.period_closures
  drop column if exists closed_by_email,
  drop column if exists reopened_by_email;
alter table public.period_closure_events
  drop column if exists actor_email,
  alter column actor_user_id set not null,
  alter column actor_name set not null;

alter table public.period_closures
  add constraint period_closures_closed_by_fk foreign key (closed_by_user_id) references auth.users(id) on delete set null,
  add constraint period_closures_reopened_by_fk foreign key (reopened_by_user_id) references auth.users(id) on delete set null;
alter table public.period_closure_events
  add constraint period_closure_events_actor_fk foreign key (actor_user_id) references auth.users(id) on delete restrict;

-- Shared schedule JSON is readable by authenticated staff, but only
-- schedule managers can publish a new version. The trigger checks actor and
-- version even when requests bypass the user interface.
create table if not exists public.scale_state (
  id text primary key check (id = 'main'),
  state jsonb not null,
  version bigint not null default 1 check (version > 0),
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id)
);
alter table public.scale_state enable row level security;
revoke all on public.scale_state from public, anon, authenticated;
grant select, update on public.scale_state to authenticated;
grant all on public.scale_state to service_role;

create policy "active staff read shared scale"
on public.scale_state for select to authenticated
using ((select private.is_active_staff()));
create policy "schedule managers update shared scale"
on public.scale_state for update to authenticated
using ((select private.can_manage_schedule()))
with check ((select private.can_manage_schedule()));

create or replace function private.protect_scale_state_update()
returns trigger language plpgsql
set search_path = ''
as $fn$
begin
  if new.id is distinct from old.id then
    raise exception 'A chave do estado da escala não pode ser alterada.' using errcode = '42501';
  end if;
  if new.updated_by is distinct from auth.uid() then
    raise exception 'O autor da alteração deve ser o usuário autenticado.' using errcode = '42501';
  end if;
  if new.version <> old.version + 1 then
    raise exception 'Versão inválida do estado da escala.' using errcode = '40001';
  end if;
  return new;
end
$fn$;
revoke all on function private.protect_scale_state_update() from public;
drop trigger if exists scale_state_protect_update on public.scale_state;
create trigger scale_state_protect_update
before update on public.scale_state
for each row execute function private.protect_scale_state_update();

insert into public.scale_state(id,state,version,updated_at,updated_by)
values ('main', jsonb_build_object(
  'people','[]'::jsonb,'ov','{}'::jsonb,'cfg','{}'::jsonb,
  'comp',jsonb_build_object('v',1,'links','{}'::jsonb),'seedV',3,'kt','{}'::jsonb
),1,now(),null)
on conflict (id) do nothing;

-- Add shared scale data to Realtime when the managed publication is available.
do $publication$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (
       select 1 from pg_publication_tables
       where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'scale_state'
     ) then
    alter publication supabase_realtime add table public.scale_state;
  end if;
end
$publication$;

revoke all on function public.resolve_staff_login(text) from public, anon, authenticated;
revoke all on function public.claim_admin_bootstrap(text) from public, anon, authenticated;

create or replace function public.release_admin_bootstrap(p_token_hash text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  affected integer := 0;
begin
  update public.admin_bootstrap
    set claimed_at = null
  where token_hash = p_token_hash
    and claimed_at is not null
    and not exists (
      select 1 from public.staff_profiles p
      where p.role = 'admin_master'
    );
  get diagnostics affected = row_count;
  return affected = 1;
end
$fn$;
revoke all on function public.release_admin_bootstrap(text) from public, anon, authenticated;
grant execute on function public.release_admin_bootstrap(text) to service_role;
revoke all on function public.protect_time_entry_metadata() from public;
revoke all on function private.prepare_period_closure() from public;
revoke all on function private.audit_period_closure() from public;
revoke all on function private.protect_scale_state_update() from public;
