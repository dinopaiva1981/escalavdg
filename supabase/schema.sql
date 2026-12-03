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
