create table public.schedule_audit (
 id bigint generated always as identity primary key, at_time timestamptz not null default now(),
 actor_id uuid, actor_name text not null, revision bigint, details jsonb not null
);
alter table public.schedule_audit enable row level security;
revoke all on public.schedule_audit from public,anon,authenticated;
grant select on public.schedule_audit to authenticated;
create policy master_read on public.schedule_audit for select to authenticated using ((select private.is_admin_master()));
create table public.staff_recovery_keys (user_id uuid primary key references auth.users(id) on delete cascade, digest text unique not null, issued timestamptz not null default now());
alter table public.staff_recovery_keys enable row level security;
revoke all on public.staff_recovery_keys from public,anon,authenticated;
grant select,insert,update,delete on public.staff_recovery_keys to service_role;
create function private.clear_staff_recovery() returns trigger language plpgsql security definer set search_path='' as $$
begin delete from public.staff_recovery_keys where user_id=new.id; return new;end $$;
revoke all on function private.clear_staff_recovery() from public,anon,authenticated;
create trigger clear_staff_recovery after update of encrypted_password on auth.users for each row when (new.encrypted_password is distinct from old.encrypted_password) execute function private.clear_staff_recovery();
lock table public.scale_state in share row exclusive mode;
insert into public.schedule_audit(at_time,actor_name,details)
select (e->>'t')::timestamptz,coalesce(e->>'by','Gestão'),jsonb_build_object('legacy',e) from public.scale_state cross join lateral jsonb_array_elements(state#>'{cfg,log}') e where id='main';
update public.scale_state set state=state#-'{cfg,log}',version=version+1 where id='main' and state#>'{cfg,log}' is not null;
create function private.audit_scale_change() returns trigger language plpgsql security definer set search_path='' as $$
declare a jsonb; b jsonb; diff jsonb; who text;
begin
 new.state:=new.state#-'{cfg,log}';
 if new.state is not distinct from old.state then return new;end if;
 select display_name into who from public.staff_profiles where auth_user_id=auth.uid();
 a:=old.state; b:=new.state;
 with vals as (
 select side,'Pessoa · '||(p->>'id')||' · '||f.key k,f.value v from (values(0,a),(1,b)) z(side,s) cross join lateral jsonb_array_elements(s->'people') p cross join lateral jsonb_each(p) f
 union all select side,'Escala · '||f.key,f.value from (values(0,a),(1,b)) z(side,s) cross join lateral jsonb_each(s->'ov') f
 union all select side, f.key,f.value from (values(0,a),(1,b)) z(side,s) cross join lateral jsonb_each(s-array['people','ov','kt','priv','shiftbaseline','comp']) f
 union all select side,'Compensação · '||g.key||' · '||f.key,f.value from (values(0,a),(1,b)) z(side,s) cross join lateral jsonb_each(s->'comp') g cross join lateral jsonb_each(case when jsonb_typeof(g.value)='object' then g.value else jsonb_build_object('valor',g.value) end) f
 union all select side,'Ordem', (select jsonb_agg(p->>'id' order by n) from jsonb_array_elements(s->'people') with ordinality as u(p,n)) from (values(0,a),(1,b)) z(side,s)
 ), x as (select * from vals where side=0),y as (select * from vals where side=1)
 select jsonb_object_agg(k,jsonb_build_array(x.v,y.v)) into diff from x full join y using(k) where x.v is distinct from y.v;
 insert into public.schedule_audit(actor_id,actor_name,revision,details) values(auth.uid(),coalesce(who,'Sistema'),new.version,coalesce(diff,'{"Metadados":[null,"Atualização"]}'::jsonb));return new;
end $$;
revoke all on function private.audit_scale_change() from public,anon,authenticated;
create trigger audit_scale_change before update of state on public.scale_state for each row execute function private.audit_scale_change();
