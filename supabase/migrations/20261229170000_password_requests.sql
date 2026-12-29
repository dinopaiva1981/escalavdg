-- Escala 5×2 · pedidos de nova senha ("Esqueci minha senha")
-- Rode uma vez no SQL Editor do Supabase. Pode rodar de novo sem problema.
-- Só a função staff-reset (service role) lê e grava aqui: nenhuma política é criada de propósito.
create table if not exists public.password_requests (
  id           uuid primary key default gen_random_uuid(),
  login_code   text not null,
  auth_user_id uuid references auth.users(id) on delete cascade,
  secret_hash  text not null,
  number       text not null,
  options      text[] not null,
  ip_hash      text,
  status       text not null default 'pending' check (status in ('pending','approved','denied','cancelled','done')),
  created_at   timestamptz not null default now(),
  expires_at   timestamptz not null,
  decided_at   timestamptz,
  decided_by   uuid,
  used_at      timestamptz
);
create index if not exists password_requests_open on public.password_requests (status, expires_at);
create index if not exists password_requests_code on public.password_requests (login_code, created_at);
create index if not exists password_requests_ip   on public.password_requests (ip_hash, created_at);
alter table public.password_requests enable row level security;
revoke all on public.password_requests from public, anon, authenticated;
grant all on public.password_requests to service_role;

-- Invalida também pedidos antigos ao trocar a senha por qualquer caminho.
create or replace function private.clear_staff_recovery() returns trigger language plpgsql security definer set search_path='' as $$
begin
 delete from public.staff_recovery_keys where user_id=new.id;
 update public.password_requests set status='cancelled' where auth_user_id=new.id and status in ('pending','approved');
 return new;
end $$;
create unique index if not exists password_requests_approved on public.password_requests(auth_user_id) where status='approved';
