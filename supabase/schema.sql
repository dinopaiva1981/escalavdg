-- Escala 5x2 · Horas e demandas
-- Execute no SQL Editor do Supabase antes de configurar o app.
-- RLS é a barreira de segurança; a chave anon pode ser pública, service_role nunca deve ir ao navegador.

create extension if not exists pgcrypto;
create extension if not exists btree_gist;

create table if not exists public.staff_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  person_id text not null unique,
  role text not null default 'collaborator'
    check (role in ('manager','collaborator')),
  created_at timestamptz not null default now()
);

create or replace function public.current_staff_role()
returns text
language sql stable security definer
set search_path = public
as $$
  select role from public.staff_profiles
  where user_id = auth.uid()
  limit 1
$$;

create or replace function public.current_staff_person_id()
returns text
language sql stable security definer
set search_path = public
as $$
  select person_id from public.staff_profiles
  where user_id = auth.uid()
  limit 1
$$;

create or replace function public.is_hours_manager()
returns boolean
language sql stable security definer
set search_path = public
as $$
  select coalesce(public.current_staff_role() = 'manager', false)
$$;

revoke all on function public.current_staff_role() from public;
revoke all on function public.current_staff_person_id() from public;
revoke all on function public.is_hours_manager() from public;
grant execute on function public.current_staff_role() to authenticated;
grant execute on function public.current_staff_person_id() to authenticated;
grant execute on function public.is_hours_manager() to authenticated;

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

create or replace function public.set_hours_updated_at()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  new.updated_at = now();
  return new;
end
$$;

drop trigger if exists projects_set_updated_at on public.projects;
create trigger projects_set_updated_at
before update on public.projects
for each row execute function public.set_hours_updated_at();

drop trigger if exists time_entries_set_updated_at on public.time_entries;
create trigger time_entries_set_updated_at
before update on public.time_entries
for each row execute function public.set_hours_updated_at();

-- Impede intervalos sobrepostos para a mesma pessoa no mesmo dia.
create or replace function public.prevent_time_entry_overlap()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if new.start_time is not null and exists (
    select 1
    from public.time_entries e
    where e.person_id = new.person_id
      and e.work_date = new.work_date
      and e.id <> coalesce(new.id, '00000000-0000-0000-0000-000000000000'::uuid)
      and e.start_time is not null
      and e.start_time < new.end_time
      and e.end_time > new.start_time
  ) then
    raise exception 'Este intervalo sobrepõe outro apontamento da mesma pessoa neste dia.'
      using errcode = '23P01';
  end if;
  return new;
end
$$;

drop trigger if exists time_entries_no_overlap on public.time_entries;
create trigger time_entries_no_overlap
before insert or update on public.time_entries
for each row execute function public.prevent_time_entry_overlap();

alter table public.staff_profiles enable row level security;
alter table public.projects enable row level security;
alter table public.time_entries enable row level security;

grant select on public.staff_profiles to authenticated;
grant select, insert, update, delete on public.projects to authenticated;
grant select, insert, update, delete on public.time_entries to authenticated;

drop policy if exists "staff can read own profile; managers read all" on public.staff_profiles;
create policy "staff can read own profile; managers read all"
on public.staff_profiles for select to authenticated
using (user_id = auth.uid() or public.is_hours_manager());

-- Projetos são visíveis a membros autenticados; somente gestores gerenciam catálogo.
drop policy if exists "team can read projects" on public.projects;
create policy "team can read projects"
on public.projects for select to authenticated
using (public.current_staff_role() in ('manager','collaborator'));

drop policy if exists "managers insert projects" on public.projects;
create policy "managers insert projects"
on public.projects for insert to authenticated
with check (public.is_hours_manager());

drop policy if exists "managers update projects" on public.projects;
create policy "managers update projects"
on public.projects for update to authenticated
using (public.is_hours_manager())
with check (public.is_hours_manager());

drop policy if exists "managers delete projects" on public.projects;
create policy "managers delete projects"
on public.projects for delete to authenticated
using (public.is_hours_manager());

-- Gestores consultam a equipe. Colaboradores só leem e alteram seus próprios registros.
drop policy if exists "read own entries or all as manager" on public.time_entries;
create policy "read own entries or all as manager"
on public.time_entries for select to authenticated
using (
  public.is_hours_manager() or
  (public.current_staff_role() = 'collaborator'
    and person_id = public.current_staff_person_id())
);

drop policy if exists "insert own entries or manager entries" on public.time_entries;
create policy "insert own entries or manager entries"
on public.time_entries for insert to authenticated
with check (
  (public.current_staff_role() = 'manager') or
  (public.current_staff_role() = 'collaborator'
    and person_id = public.current_staff_person_id()
    and created_by = auth.uid())
);

drop policy if exists "update own entries or manager entries" on public.time_entries;
create policy "update own entries or manager entries"
on public.time_entries for update to authenticated
using (
  public.is_hours_manager() or
  (public.current_staff_role() = 'collaborator'
    and person_id = public.current_staff_person_id())
)
with check (
  public.is_hours_manager() or
  (public.current_staff_role() = 'collaborator'
    and person_id = public.current_staff_person_id())
);

drop policy if exists "delete own entries or manager entries" on public.time_entries;
create policy "delete own entries or manager entries"
on public.time_entries for delete to authenticated
using (
  public.is_hours_manager() or
  (public.current_staff_role() = 'collaborator'
    and person_id = public.current_staff_person_id())
);

-- O vínculo de usuário com colaborador é criado pelo gestor no SQL Editor,
-- nunca por formulário público. Exemplo:
-- insert into public.staff_profiles (user_id, person_id, role)
-- select id, 'ID_DA_PESSOA_NO_APP', 'collaborator'
-- from auth.users where email = 'colaborador@empresa.com';
--
-- Para o gestor, use role='manager'. O person_id deve ser o id estável
-- correspondente ao cadastro em Pessoas.
