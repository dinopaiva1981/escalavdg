-- Complete system backups: private Storage bucket, Admin Master metadata/audit,
-- transactional restore RPC, and Vault-backed pg_cron scheduling.
create schema if not exists private;
create table if not exists public.system_backups (
 id uuid primary key default gen_random_uuid(),
 category text not null check(category in ('daily','monthly','yearly')),
 storage_path text not null unique,
 file_size_bytes bigint not null default 0,
 checksum_sha256 text not null,
 created_at timestamptz not null default now(),
 created_by uuid,
 metadata jsonb not null default '{}'::jsonb
);
create table if not exists public.system_backup_audit (
 id uuid primary key default gen_random_uuid(),
 action text not null check(action in ('created','downloaded','restored','deleted','failed')),
 backup_id uuid references public.system_backups(id) on delete set null,
 actor_user_id uuid,
 actor_name text,
 details jsonb not null default '{}'::jsonb,
 occurred_at timestamptz not null default now()
);
create table if not exists public.backup_runtime_config (
 id boolean primary key default true check(id),
 cron_secret_hash text not null check(cron_secret_hash ~ '^[0-9a-f]{64}
alter table public.system_backups enable row level security;
alter table public.system_backup_audit enable row level security;
alter table public.backup_runtime_config enable row level security;
revoke all on public.system_backups,public.system_backup_audit,public.backup_runtime_config from anon,authenticated;
grant select on public.system_backups,public.system_backup_audit to authenticated;
grant all on public.system_backups,public.system_backup_audit,public.backup_runtime_config to service_role;
drop policy if exists "admin master reads backups" on public.system_backups;
create policy "admin master reads backups" on public.system_backups for select to authenticated using ((select private.is_admin_master()));
drop policy if exists "admin master reads backup audit" on public.system_backup_audit;
create policy "admin master reads backup audit" on public.system_backup_audit for select to authenticated using ((select private.is_admin_master()));
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('system-backups','system-backups',false,52428800,array['application/json'])
on conflict(id) do update set public=false,file_size_limit=52428800,allowed_mime_types=array['application/json'];
drop policy if exists "admin master reads system backups" on storage.objects;
create policy "admin master reads system backups" on storage.objects for select to authenticated using(bucket_id='system-backups' and (select private.is_admin_master()));
drop policy if exists "admin master writes system backups" on storage.objects;
create policy "admin master writes system backups" on storage.objects for insert to authenticated with check(bucket_id='system-backups' and (select private.is_admin_master()));
drop policy if exists "admin master deletes system backups" on storage.objects;
create policy "admin master deletes system backups" on storage.objects for delete to authenticated using(bucket_id='system-backups' and (select private.is_admin_master()));
create or replace function private.backup_cron_authorized(p_secret text)
returns boolean language sql security definer set search_path='' as $$
 select exists(select 1 from public.backup_runtime_config c where encode(extensions.digest(convert_to(p_secret,'UTF8'),'sha256'),'hex')=c.cron_secret_hash)
$$;
revoke all on function private.backup_cron_authorized(text) from public,anon,authenticated;
grant execute on function private.backup_cron_authorized(text) to service_role;
create or replace function public.backup_cron_authorized(p_secret text)
returns boolean language sql security definer set search_path='' as $$ select private.backup_cron_authorized(p_secret) $$;
revoke all on function public.backup_cron_authorized(text) from public,anon,authenticated;
grant execute on function public.backup_cron_authorized(text) to service_role;
create or replace function private.restore_system_backup(p_payload jsonb,p_actor uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if jsonb_typeof(p_payload)<>'object' or p_payload->>'format'<>'greencave-system-backup' or (p_payload->>'version')::int<>1 then raise exception 'Formato de backup inválido'; end if;
 if jsonb_typeof(p_payload->'data')<>'object' then raise exception 'Dados ausentes'; end if;
 delete from public.time_entries;
 insert into public.time_entries(id,person_id,project_id,work_date,task,start_time,end_time,created_by,created_at,updated_at)
 select id,person_id,project_id,work_date,task,start_time,end_time,created_by,created_at,updated_at from jsonb_populate_recordset(null::public.time_entries,coalesce(p_payload#>'{data,time_entries}','[]'::jsonb));
 insert into public.projects(id,name,description,active,created_at,updated_at)
 select id,name,description,active,created_at,updated_at from jsonb_populate_recordset(null::public.projects,coalesce(p_payload#>'{data,projects}','[]'::jsonb))
 on conflict(id) do update set name=excluded.name,description=excluded.description,active=excluded.active,updated_at=excluded.updated_at;
 insert into public.period_closures(period_month,is_closed,note,closed_at,reopened_at,updated_at,entry_count,reported_minutes,people_count,projects_count,closed_by_user_id,closed_by_name,reopened_by_user_id,reopened_by_name)
 select period_month,is_closed,note,closed_at,reopened_at,updated_at,entry_count,reported_minutes,people_count,projects_count,closed_by_user_id,closed_by_name,reopened_by_user_id,reopened_by_name from jsonb_populate_recordset(null::public.period_closures,coalesce(p_payload#>'{data,period_closures}','[]'::jsonb))
 on conflict(period_month) do update set is_closed=excluded.is_closed,note=excluded.note,closed_at=excluded.closed_at,reopened_at=excluded.reopened_at,updated_at=excluded.updated_at,entry_count=excluded.entry_count,reported_minutes=excluded.reported_minutes,people_count=excluded.people_count,projects_count=excluded.projects_count,closed_by_user_id=excluded.closed_by_user_id,closed_by_name=excluded.closed_by_name,reopened_by_user_id=excluded.reopened_by_user_id,reopened_by_name=excluded.reopened_by_name;
 insert into public.period_closure_status(period_month,is_closed,updated_at)
 select period_month,is_closed,updated_at from jsonb_populate_recordset(null::public.period_closure_status,coalesce(p_payload#>'{data,period_closure_status}','[]'::jsonb))
 on conflict(period_month) do update set is_closed=excluded.is_closed,updated_at=excluded.updated_at;
 insert into public.period_closure_events(id,period_month,event_type,note,occurred_at,actor_user_id,actor_name)
 select id,period_month,event_type,note,occurred_at,actor_user_id,actor_name from jsonb_populate_recordset(null::public.period_closure_events,coalesce(p_payload#>'{data,period_closure_events}','[]'::jsonb)) on conflict(id) do nothing;
 insert into public.scale_state(id,state,version,updated_at,updated_by)
 select id,state,version,updated_at,updated_by from jsonb_populate_recordset(null::public.scale_state,coalesce(p_payload#>'{data,scale_state}','[]'::jsonb))
 on conflict(id) do update set state=excluded.state,version=excluded.version,updated_at=excluded.updated_at,updated_by=excluded.updated_by;
 insert into public.staff_profiles(person_id,role,created_at,auth_user_id,display_name,can_manage_schedule,can_manage_hours,must_change_password,is_active,updated_at)
 select p.person_id,p.role,p.created_at,p.auth_user_id,p.display_name,p.can_manage_schedule,p.can_manage_hours,p.must_change_password,p.is_active,p.updated_at
 from jsonb_populate_recordset(null::public.staff_profiles,coalesce(p_payload#>'{data,staff_profiles}','[]'::jsonb)) p
 where exists(select 1 from auth.users u where u.id=p.auth_user_id)
 on conflict(auth_user_id) do update set person_id=excluded.person_id,role=excluded.role,display_name=excluded.display_name,can_manage_schedule=excluded.can_manage_schedule,can_manage_hours=excluded.can_manage_hours,must_change_password=excluded.must_change_password,is_active=excluded.is_active,updated_at=now();
 insert into public.system_backup_audit(action,actor_user_id,actor_name,details)
 select 'restored',p_actor,coalesce((select display_name from public.staff_profiles where auth_user_id=p_actor),'Admin Master'),jsonb_build_object('source_created_at',p_payload->>'created_at');
 return jsonb_build_object('ok',true);
end $$;
revoke all on function private.restore_system_backup(jsonb,uuid) from public,anon,authenticated;
grant execute on function private.restore_system_backup(jsonb,uuid) to service_role;
create or replace function public.restore_system_backup(p_payload jsonb,p_actor uuid)
returns jsonb language sql security definer set search_path='' as $$ select private.restore_system_backup(p_payload,p_actor) $$;
revoke all on function public.restore_system_backup(jsonb,uuid) from public,anon,authenticated;
grant execute on function public.restore_system_backup(jsonb,uuid) to service_role;
create extension if not exists pg_cron;
create extension if not exists pg_net;
-- Scheduler requires these two secrets to be provisioned in Vault out of band:
-- system_backup_cron_secret and system_backup_project_url.
do $$
begin
 if exists(select 1 from vault.decrypted_secrets where name='system_backup_cron_secret')
 and exists(select 1 from vault.decrypted_secrets where name='system_backup_project_url') then
  perform cron.schedule('system-backup-daily','0 2 * * *',$job$select net.http_post(url:=(select decrypted_secret from vault.decrypted_secrets where name='system_backup_project_url')||'/functions/v1/system-backup',headers:=jsonb_build_object('Content-Type','application/json','x-backup-cron-secret',(select decrypted_secret from vault.decrypted_secrets where name='system_backup_cron_secret')),body:='{"action":"create","category":"daily"}'::jsonb,timeout_milliseconds:=120000);$job$);
  perform cron.schedule('system-backup-monthly','10 2 1 * *',$job$select net.http_post(url:=(select decrypted_secret from vault.decrypted_secrets where name='system_backup_project_url')||'/functions/v1/system-backup',headers:=jsonb_build_object('Content-Type','application/json','x-backup-cron-secret',(select decrypted_secret from vault.decrypted_secrets where name='system_backup_cron_secret')),body:='{"action":"create","category":"monthly"}'::jsonb,timeout_milliseconds:=120000);$job$);
  perform cron.schedule('system-backup-yearly','20 2 1 1 *',$job$select net.http_post(url:=(select decrypted_secret from vault.decrypted_secrets where name='system_backup_project_url')||'/functions/v1/system-backup',headers:=jsonb_build_object('Content-Type','application/json','x-backup-cron-secret',(select decrypted_secret from vault.decrypted_secrets where name='system_backup_cron_secret')),body:='{"action":"create","category":"yearly"}'::jsonb,timeout_milliseconds:=120000);$job$);
 end if;
end $$;
),
 updated_at timestamptz not null default now()
);
insert into public.backup_runtime_config(id,cron_secret_hash) values(true,'ffffe1f3045b3fd05d5a02b77ebeac86443dce9f20a3e852947f39304a738efe') on conflict(id) do nothing;
alter table public.system_backups enable row level security;
alter table public.system_backup_audit enable row level security;
alter table public.backup_runtime_config enable row level security;
revoke all on public.system_backups,public.system_backup_audit,public.backup_runtime_config from anon,authenticated;
grant select on public.system_backups,public.system_backup_audit to authenticated;
grant all on public.system_backups,public.system_backup_audit,public.backup_runtime_config to service_role;
drop policy if exists "admin master reads backups" on public.system_backups;
create policy "admin master reads backups" on public.system_backups for select to authenticated using ((select private.is_admin_master()));
drop policy if exists "admin master reads backup audit" on public.system_backup_audit;
create policy "admin master reads backup audit" on public.system_backup_audit for select to authenticated using ((select private.is_admin_master()));
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('system-backups','system-backups',false,52428800,array['application/json'])
on conflict(id) do update set public=false,file_size_limit=52428800,allowed_mime_types=array['application/json'];
drop policy if exists "admin master reads system backups" on storage.objects;
create policy "admin master reads system backups" on storage.objects for select to authenticated using(bucket_id='system-backups' and (select private.is_admin_master()));
drop policy if exists "admin master writes system backups" on storage.objects;
create policy "admin master writes system backups" on storage.objects for insert to authenticated with check(bucket_id='system-backups' and (select private.is_admin_master()));
drop policy if exists "admin master deletes system backups" on storage.objects;
create policy "admin master deletes system backups" on storage.objects for delete to authenticated using(bucket_id='system-backups' and (select private.is_admin_master()));
create or replace function private.backup_cron_authorized(p_secret text)
returns boolean language sql security definer set search_path='' as $$
 select exists(select 1 from public.backup_runtime_config c where encode(extensions.digest(convert_to(p_secret,'UTF8'),'sha256'),'hex')=c.cron_secret_hash)
$$;
revoke all on function private.backup_cron_authorized(text) from public,anon,authenticated;
grant execute on function private.backup_cron_authorized(text) to service_role;
create or replace function public.backup_cron_authorized(p_secret text)
returns boolean language sql security definer set search_path='' as $$ select private.backup_cron_authorized(p_secret) $$;
revoke all on function public.backup_cron_authorized(text) from public,anon,authenticated;
grant execute on function public.backup_cron_authorized(text) to service_role;
create or replace function private.restore_system_backup(p_payload jsonb,p_actor uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if jsonb_typeof(p_payload)<>'object' or p_payload->>'format'<>'greencave-system-backup' or (p_payload->>'version')::int<>1 then raise exception 'Formato de backup inválido'; end if;
 if jsonb_typeof(p_payload->'data')<>'object' then raise exception 'Dados ausentes'; end if;
 delete from public.time_entries;
 insert into public.time_entries(id,person_id,project_id,work_date,task,start_time,end_time,created_by,created_at,updated_at)
 select id,person_id,project_id,work_date,task,start_time,end_time,created_by,created_at,updated_at from jsonb_populate_recordset(null::public.time_entries,coalesce(p_payload#>'{data,time_entries}','[]'::jsonb));
 insert into public.projects(id,name,description,active,created_at,updated_at)
 select id,name,description,active,created_at,updated_at from jsonb_populate_recordset(null::public.projects,coalesce(p_payload#>'{data,projects}','[]'::jsonb))
 on conflict(id) do update set name=excluded.name,description=excluded.description,active=excluded.active,updated_at=excluded.updated_at;
 insert into public.period_closures(period_month,is_closed,note,closed_at,reopened_at,updated_at,entry_count,reported_minutes,people_count,projects_count,closed_by_user_id,closed_by_name,reopened_by_user_id,reopened_by_name)
 select period_month,is_closed,note,closed_at,reopened_at,updated_at,entry_count,reported_minutes,people_count,projects_count,closed_by_user_id,closed_by_name,reopened_by_user_id,reopened_by_name from jsonb_populate_recordset(null::public.period_closures,coalesce(p_payload#>'{data,period_closures}','[]'::jsonb))
 on conflict(period_month) do update set is_closed=excluded.is_closed,note=excluded.note,closed_at=excluded.closed_at,reopened_at=excluded.reopened_at,updated_at=excluded.updated_at,entry_count=excluded.entry_count,reported_minutes=excluded.reported_minutes,people_count=excluded.people_count,projects_count=excluded.projects_count,closed_by_user_id=excluded.closed_by_user_id,closed_by_name=excluded.closed_by_name,reopened_by_user_id=excluded.reopened_by_user_id,reopened_by_name=excluded.reopened_by_name;
 insert into public.period_closure_status(period_month,is_closed,updated_at)
 select period_month,is_closed,updated_at from jsonb_populate_recordset(null::public.period_closure_status,coalesce(p_payload#>'{data,period_closure_status}','[]'::jsonb))
 on conflict(period_month) do update set is_closed=excluded.is_closed,updated_at=excluded.updated_at;
 insert into public.period_closure_events(id,period_month,event_type,note,occurred_at,actor_user_id,actor_name)
 select id,period_month,event_type,note,occurred_at,actor_user_id,actor_name from jsonb_populate_recordset(null::public.period_closure_events,coalesce(p_payload#>'{data,period_closure_events}','[]'::jsonb)) on conflict(id) do nothing;
 insert into public.scale_state(id,state,version,updated_at,updated_by)
 select id,state,version,updated_at,updated_by from jsonb_populate_recordset(null::public.scale_state,coalesce(p_payload#>'{data,scale_state}','[]'::jsonb))
 on conflict(id) do update set state=excluded.state,version=excluded.version,updated_at=excluded.updated_at,updated_by=excluded.updated_by;
 insert into public.staff_profiles(person_id,role,created_at,auth_user_id,display_name,can_manage_schedule,can_manage_hours,must_change_password,is_active,updated_at)
 select p.person_id,p.role,p.created_at,p.auth_user_id,p.display_name,p.can_manage_schedule,p.can_manage_hours,p.must_change_password,p.is_active,p.updated_at
 from jsonb_populate_recordset(null::public.staff_profiles,coalesce(p_payload#>'{data,staff_profiles}','[]'::jsonb)) p
 where exists(select 1 from auth.users u where u.id=p.auth_user_id)
 on conflict(auth_user_id) do update set person_id=excluded.person_id,role=excluded.role,display_name=excluded.display_name,can_manage_schedule=excluded.can_manage_schedule,can_manage_hours=excluded.can_manage_hours,must_change_password=excluded.must_change_password,is_active=excluded.is_active,updated_at=now();
 insert into public.system_backup_audit(action,actor_user_id,actor_name,details)
 select 'restored',p_actor,coalesce((select display_name from public.staff_profiles where auth_user_id=p_actor),'Admin Master'),jsonb_build_object('source_created_at',p_payload->>'created_at');
 return jsonb_build_object('ok',true);
end $$;
revoke all on function private.restore_system_backup(jsonb,uuid) from public,anon,authenticated;
grant execute on function private.restore_system_backup(jsonb,uuid) to service_role;
create or replace function public.restore_system_backup(p_payload jsonb,p_actor uuid)
returns jsonb language sql security definer set search_path='' as $$ select private.restore_system_backup(p_payload,p_actor) $$;
revoke all on function public.restore_system_backup(jsonb,uuid) from public,anon,authenticated;
grant execute on function public.restore_system_backup(jsonb,uuid) to service_role;
create extension if not exists pg_cron;
create extension if not exists pg_net;
-- Scheduler requires these two secrets to be provisioned in Vault out of band:
-- system_backup_cron_secret and system_backup_project_url.
do $$
begin
 if exists(select 1 from vault.decrypted_secrets where name='system_backup_cron_secret')
 and exists(select 1 from vault.decrypted_secrets where name='system_backup_project_url') then
  perform cron.schedule('system-backup-daily','0 2 * * *',$job$select net.http_post(url:=(select decrypted_secret from vault.decrypted_secrets where name='system_backup_project_url')||'/functions/v1/system-backup',headers:=jsonb_build_object('Content-Type','application/json','x-backup-cron-secret',(select decrypted_secret from vault.decrypted_secrets where name='system_backup_cron_secret')),body:='{"action":"create","category":"daily"}'::jsonb,timeout_milliseconds:=120000);$job$);
  perform cron.schedule('system-backup-monthly','10 2 1 * *',$job$select net.http_post(url:=(select decrypted_secret from vault.decrypted_secrets where name='system_backup_project_url')||'/functions/v1/system-backup',headers:=jsonb_build_object('Content-Type','application/json','x-backup-cron-secret',(select decrypted_secret from vault.decrypted_secrets where name='system_backup_cron_secret')),body:='{"action":"create","category":"monthly"}'::jsonb,timeout_milliseconds:=120000);$job$);
  perform cron.schedule('system-backup-yearly','20 2 1 1 *',$job$select net.http_post(url:=(select decrypted_secret from vault.decrypted_secrets where name='system_backup_project_url')||'/functions/v1/system-backup',headers:=jsonb_build_object('Content-Type','application/json','x-backup-cron-secret',(select decrypted_secret from vault.decrypted_secrets where name='system_backup_cron_secret')),body:='{"action":"create","category":"yearly"}'::jsonb,timeout_milliseconds:=120000);$job$);
 end if;
end $$;
