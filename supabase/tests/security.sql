\set ON_ERROR_STOP on

-- Test identities: Master, Schedule manager, Hours manager, two collaborators,
-- and a collaborator forced to change a temporary password.
insert into auth.users(id,email) values
 ('00000000-0000-4000-8000-000000000001','master@login.test'),
 ('00000000-0000-4000-8000-000000000002','schedule@login.test'),
 ('00000000-0000-4000-8000-000000000003','hours@login.test'),
 ('00000000-0000-4000-8000-000000000004','person-a@login.test'),
 ('00000000-0000-4000-8000-000000000005','person-b@login.test'),
 ('00000000-0000-4000-8000-000000000006','temp@login.test');

insert into public.staff_profiles(
 auth_user_id,display_name,person_id,role,can_manage_schedule,can_manage_hours,must_change_password,is_active
) values
 ('00000000-0000-4000-8000-000000000001','Admin Master',null,'admin_master',true,true,false,true),
 ('00000000-0000-4000-8000-000000000002','Gestor de Escala',null,'manager',true,false,false,true),
 ('00000000-0000-4000-8000-000000000003','Gestor de Horas',null,'manager',false,true,false,true),
 ('00000000-0000-4000-8000-000000000004','Pessoa A','person-a','collaborator',false,false,false,true),
 ('00000000-0000-4000-8000-000000000005','Pessoa B','person-b','collaborator',false,false,false,true),
 ('00000000-0000-4000-8000-000000000006','Conta temporária','person-temp','collaborator',false,false,true,true);

insert into public.projects(id,name,description,active) values
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Projeto Ativo','Projeto para teste',true),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Projeto Inativo','Projeto desativado',false);

-- Two work entries in a previous, already-ended month.
do $$
declare pm date := (date_trunc('month',current_date)-interval '1 month')::date;
begin
 insert into public.time_entries(id,person_id,project_id,work_date,task,start_time,end_time,created_by) values
 ('44444444-4444-4444-8444-444444444444','person-a','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',pm+5,'Atividade A','09:00','10:00','00000000-0000-4000-8000-000000000004'),
 ('55555555-5555-4555-8555-555555555555','person-b','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',pm+6,'Atividade B','10:00','11:00','00000000-0000-4000-8000-000000000005');
end
$$;

-- Collaborator A: can see only their own profile and time records.
begin;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000004","role":"authenticated"}',true);
do $$
declare n integer; affected integer;
begin
 select count(*) into n from public.staff_profiles;
 if n<>1 then raise exception 'RLS: collaborator should see only own staff profile; got %',n; end if;
 select count(*) into n from public.time_entries;
 if n<>1 then raise exception 'RLS: collaborator should see only own time records; got %',n; end if;
 select entry_count into n from public.hours_period_stats((date_trunc('month',current_date)-interval '1 month')::date);
 if n<>1 then raise exception 'RLS: collaborator summary should contain only own entry; got %',n; end if;
 select count(*) into n from public.period_closures;
 if n<>0 then raise exception 'Privacy: collaborator can read manager closure snapshots'; end if;
 select count(*) into n from public.period_closure_events;
 if n<>0 then raise exception 'Privacy: collaborator can read manager audit events'; end if;
 select count(*) into n from public.scale_state;
 if n<>1 then raise exception 'Collaborator should be able to read the shared team scale'; end if;
 update public.scale_state set state=state||'{"attempt":"unauthorized"}'::jsonb,version=version+1,updated_by=auth.uid() where id='main';
 get diagnostics affected=row_count;
 if affected<>0 then raise exception 'Security: collaborator modified the shared schedule'; end if;
 begin
  insert into public.time_entries(person_id,project_id,work_date,task)
  values('person-b','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',(date_trunc('month',current_date)-interval '1 month')::date+8,'Impersonation');
  raise exception 'Security: collaborator inserted a time record for another person';
 exception when insufficient_privilege then null;
 end;
 begin
  update public.staff_profiles set role='admin_master',can_manage_schedule=true,can_manage_hours=true
  where auth_user_id=auth.uid();
  raise exception 'Security: collaborator changed their own role';
 exception when insufficient_privilege then null;
 end;
 begin
  select count(*) into n from public.staff_login_aliases;
  raise exception 'Privacy: collaborator read login alias registry';
 exception when insufficient_privilege then null;
 end;
 begin
  perform public.resolve_staff_login('person-a');
  raise exception 'Security: authenticated user invoked service-only login resolver';
 exception when insufficient_privilege then null;
 end;
end
$$;

-- A collaborator may write only their own entry, and author metadata is immutable.
insert into public.time_entries(person_id,project_id,work_date,task,start_time,end_time)
values('person-a','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
       (date_trunc('month',current_date)-interval '1 month')::date+5,
       'Atividade A2','11:00','12:00');

do $$
begin
 begin
  update public.time_entries set created_by='00000000-0000-4000-8000-000000000005'
  where id='44444444-4444-4444-8444-444444444444';
  raise exception 'Security: original time-entry author was changed';
 exception when insufficient_privilege then null;
 end;
 begin
  insert into public.time_entries(person_id,project_id,work_date,task,start_time,end_time)
  values('person-a','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
         (date_trunc('month',current_date)-interval '1 month')::date+5,
         'Sobreposição','09:30','10:30');
  raise exception 'Integrity: overlapping interval was accepted';
 exception when exclusion_violation then null;
 end;
 begin
  insert into public.time_entries(person_id,project_id,work_date,task)
  values('person-a','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
         (date_trunc('month',current_date)-interval '1 month')::date+9,'Projeto inativo');
  raise exception 'Integrity: inactive project was accepted';
 exception when check_violation then null;
 end;
end
$$;
commit;

-- Schedule manager: can update the shared scale, but cannot administer projects
-- or read the team's time records.
begin;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000002","role":"authenticated"}',true);
do $$
declare n integer; affected integer;
begin
 if not private.can_manage_schedule() then raise exception 'Schedule manager capability was not recognized'; end if;
 if private.can_manage_hours() then raise exception 'Schedule manager unexpectedly has Hours permission'; end if;
 select count(*) into n from public.staff_profiles;
 if n<>1 then raise exception 'RLS: schedule manager can enumerate staff profiles'; end if;
 select count(*) into n from public.time_entries;
 if n<>0 then raise exception 'RLS: schedule manager can see Hours records'; end if;
 update public.scale_state set state=jsonb_set(state,'{cfg}',coalesce(state->'cfg','{}'::jsonb)||'{"manager_test":true}'::jsonb),
  version=version+1,updated_at=now(),updated_by=auth.uid() where id='main';
 get diagnostics affected=row_count;
 if affected<>1 then raise exception 'Schedule manager could not update shared scale'; end if;
 update public.projects set description='not allowed' where id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
 get diagnostics affected=row_count;
 if affected<>0 then raise exception 'Security: schedule manager modified project catalog'; end if;
end
$$;
commit;

-- Hours manager: can manage the project catalog, team records and period closures,
-- but cannot modify schedule data.
begin;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000003","role":"authenticated"}',true);
do $$
declare n integer; affected integer;
begin
 if private.can_manage_schedule() then raise exception 'Hours manager unexpectedly has Schedule permission'; end if;
 if not private.can_manage_hours() then raise exception 'Hours manager capability was not recognized'; end if;
 select count(*) into n from public.time_entries;
 if n<>3 then raise exception 'Hours manager should see all 3 time records; got %',n; end if;
 update public.scale_state set version=version+1,updated_at=now(),updated_by=auth.uid() where id='main';
 get diagnostics affected=row_count;
 if affected<>0 then raise exception 'Security: Hours manager modified shared scale'; end if;
 insert into public.projects(name,description,active) values('Projeto do Gestor','Teste de catálogo',true);
 select count(*) into n from public.projects where name='Projeto do Gestor';
 if n<>1 then raise exception 'Hours manager could not add a project'; end if;
 begin
  insert into public.period_closures(period_month,is_closed,note)
  values(date_trunc('month',current_date)::date,true,'Tentativa de fechamento antecipado');
  raise exception 'Integrity: current month was closed';
 exception when check_violation then null;
 end;
end
$$;

insert into public.period_closures(period_month,is_closed,note)
values((date_trunc('month',current_date)-interval '1 month')::date,true,'Fechamento de teste');

do $$
declare n integer; actor uuid; actor_name text;
begin
 select entry_count,closed_by_user_id,closed_by_name into n,actor,actor_name
 from public.period_closures where period_month=(date_trunc('month',current_date)-interval '1 month')::date;
 if n<>3 then raise exception 'Snapshot should contain 3 entries; got %',n; end if;
 if actor<>'00000000-0000-4000-8000-000000000003'::uuid or actor_name<>'Gestor de Horas' then
  raise exception 'Closure audit did not capture the authenticated actor';
 end if;
 select count(*) into n from public.period_closure_events
 where period_month=(date_trunc('month',current_date)-interval '1 month')::date and event_type='closed';
 if n<>1 then raise exception 'Close audit event missing'; end if;
 select count(*) into n from public.period_closure_status
 where period_month=(date_trunc('month',current_date)-interval '1 month')::date and is_closed=true;
 if n<>1 then raise exception 'Realtime closure status was not synchronized'; end if;
 update public.period_closures set entry_count=999,note='Tentativa de adulteração'
 where period_month=(date_trunc('month',current_date)-interval '1 month')::date;
 select entry_count into n from public.period_closures where period_month=(date_trunc('month',current_date)-interval '1 month')::date;
 if n<>3 then raise exception 'Frozen closure snapshot was modified'; end if;
 begin
  insert into public.time_entries(person_id,project_id,work_date,task)
  values('person-a','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
         (date_trunc('month',current_date)-interval '1 month')::date+12,'After close');
  raise exception 'Security: a time entry was inserted into a closed month';
 exception when sqlstate '55000' then null;
 end;
end
$$;
commit;

-- Collaborator can read the open/closed flag but cannot see the closure record.
begin;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000004","role":"authenticated"}',true);
do $$
declare n integer;
begin
 if not public.hours_period_is_closed((date_trunc('month',current_date)-interval '1 month')::date) then
  raise exception 'Collaborator did not receive closure status';
 end if;
 select count(*) into n from public.period_closure_status
 where period_month=(date_trunc('month',current_date)-interval '1 month')::date and is_closed;
 if n<>1 then raise exception 'Collaborator cannot read closure status'; end if;
 select count(*) into n from public.period_closures;
 if n<>0 then raise exception 'Collaborator can see manager closure snapshot'; end if;
 select entry_count into n from public.hours_period_stats((date_trunc('month',current_date)-interval '1 month')::date);
 if n<>2 then raise exception 'Collaborator should see 2 of their own entries, got %',n; end if;
end
$$;
commit;

-- A temporary-password account can authenticate to change its password, but
-- receives no application data access until it acknowledges the change.
begin;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000006","role":"authenticated"}',true);
do $$
declare n integer;
begin
 select count(*) into n from public.staff_profiles;
 if n<>1 then raise exception 'Temporary user must be able to read own profile for password-change flow'; end if;
 if private.is_active_staff() or private.can_manage_schedule() or private.can_manage_hours() then
  raise exception 'Temporary-password account received active permissions';
 end if;
 select count(*) into n from public.projects;
 if n<>0 then raise exception 'Temporary-password account can read projects'; end if;
 select count(*) into n from public.scale_state;
 if n<>0 then raise exception 'Temporary-password account can read shared schedule'; end if;
 select count(*) into n from public.time_entries;
 if n<>0 then raise exception 'Temporary-password account can read time entries'; end if;
end
$$;
commit;

-- Admin Master has both capability flags, but cannot elevate itself through
-- direct table writes. Account provisioning lives in the server-side Admin API.
begin;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000001","role":"authenticated"}',true);
do $$
declare n integer; affected integer;
begin
 if not private.is_admin_master() or not private.can_manage_schedule() or not private.can_manage_hours() then
  raise exception 'Admin Master does not have the expected full capabilities';
 end if;
 select count(*) into n from public.staff_profiles;
 if n<>1 then raise exception 'Admin Master browser session can enumerate all profiles'; end if;
 update public.scale_state set version=version+1,updated_at=now(),updated_by=auth.uid() where id='main';
 get diagnostics affected=row_count;
 if affected<>1 then raise exception 'Admin Master cannot manage schedule'; end if;
 begin
  update public.staff_profiles set role='collaborator',can_manage_schedule=false,can_manage_hours=false
  where auth_user_id=auth.uid();
  raise exception 'Security: Admin Master altered its own privilege record directly';
 exception when insufficient_privilege then null;
 end;
end
$$;
commit;

select 'Granular roles, Admin Master, schedule and hours RLS tests passed' as result;
