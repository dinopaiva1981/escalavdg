\set ON_ERROR_STOP on

-- Seed two collaborators, a separate manager, and active/inactive projects.
insert into auth.users(id,email) values
 ('11111111-1111-4111-8111-111111111111','hours-manager@example.test'),
 ('22222222-2222-4222-8222-222222222222','person-a@example.test'),
 ('33333333-3333-4333-8333-333333333333','person-b@example.test');

insert into public.staff_profiles(email,person_id,role) values
 ('hours-manager@example.test',null,'manager'),
 ('person-a@example.test','person-a','collaborator'),
 ('person-b@example.test','person-b','collaborator');

insert into public.projects(id,name,description,active) values
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Projeto Ativo','Projeto para teste',true),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Projeto Inativo','Projeto desativado',false);

-- Two pre-existing entries in the previous (already ended) month.
do $$
declare
  pm date := (date_trunc('month', current_date) - interval '1 month')::date;
begin
  insert into public.time_entries(id,person_id,project_id,work_date,task,start_time,end_time,created_by) values
   ('44444444-4444-4444-8444-444444444444','person-a','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',pm+5,'Atividade de teste A','09:00','10:00','22222222-2222-4222-8222-222222222222'),
   ('55555555-5555-4555-8555-555555555555','person-b','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',pm+6,'Atividade de teste B','10:00','11:00','33333333-3333-4333-8333-333333333333');
end
$$;

-- Collaborator A: own data only, can add own work, cannot impersonate or overlap.
begin;
set local role authenticated;
select set_config('request.jwt.claims',
 '{"sub":"22222222-2222-4222-8222-222222222222","email":"person-a@example.test","role":"authenticated"}', true);

do $$
declare n integer; m integer;
begin
  select count(*) into n from public.staff_profiles;
  if n <> 1 then raise exception 'RLS failure: collaborator sees % staff profiles, expected 1', n; end if;

  select count(*) into n from public.time_entries;
  if n <> 1 then raise exception 'RLS failure: collaborator sees % seeded entries, expected 1', n; end if;

  select entry_count into n from public.hours_period_stats((date_trunc('month', current_date)-interval '1 month')::date);
  if n <> 1 then raise exception 'RLS failure: collaborator stats returned %, expected 1', n; end if;

  select count(*) into n from public.period_closures;
  if n <> 0 then raise exception 'Privacy failure: collaborator can read closure snapshots'; end if;

  select count(*) into n from public.period_closure_events;
  if n <> 0 then raise exception 'Privacy failure: collaborator can read manager audit events'; end if;

  if public.hours_period_is_closed((date_trunc('month', current_date)-interval '1 month')::date) then
    raise exception 'Unexpected closed status before manager close';
  end if;
end
$$;

insert into public.time_entries(person_id,project_id,work_date,task,start_time,end_time)
values ('person-a','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        (date_trunc('month', current_date)-interval '1 month')::date + 5,
        'Atividade de teste A2','11:00','12:00');

do $$
begin
  begin
    insert into public.time_entries(person_id,project_id,work_date,task)
    values ('person-b','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            (date_trunc('month', current_date)-interval '1 month')::date + 8,
            'Tentativa de impersonar');
    raise exception 'Security failure: collaborator inserted for another person';
  exception when sqlstate '42501' then null;
  end;

  begin
    update public.time_entries
      set created_by='33333333-3333-4333-8333-333333333333'
      where id='44444444-4444-4444-8444-444444444444';
    raise exception 'Security failure: original author was changed';
  exception when sqlstate '42501' then null;
  end;

  begin
    insert into public.time_entries(person_id,project_id,work_date,task,start_time,end_time)
    values ('person-a','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            (date_trunc('month', current_date)-interval '1 month')::date + 5,
            'Sobreposição','09:30','10:30');
    raise exception 'Integrity failure: overlapping time range was accepted';
  exception when exclusion_violation then null;
  end;

  begin
    insert into public.time_entries(person_id,project_id,work_date,task)
    values ('person-a','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
            (date_trunc('month', current_date)-interval '1 month')::date + 9,
            'Projeto inativo');
    raise exception 'Integrity failure: inactive project was accepted';
  exception when sqlstate '42501' or check_violation then null;
  end;
end
$$;
commit;

-- Manager: sees the team, can close only an ended month, and creates audit snapshot.
begin;
set local role authenticated;
select set_config('request.jwt.claims',
 '{"sub":"11111111-1111-4111-8111-111111111111","email":"hours-manager@example.test","role":"authenticated"}', true);

do $$
declare n integer;
begin
  select count(*) into n from public.time_entries;
  if n <> 3 then raise exception 'Manager should see all 3 entries, saw %', n; end if;

  begin
    insert into public.period_closures(period_month,is_closed,note)
    values (date_trunc('month',current_date)::date,true,'Tentativa de fechamento antecipado');
    raise exception 'Integrity failure: current month was closed';
  exception when check_violation then null;
  end;
end
$$;

insert into public.period_closures(period_month,is_closed,note)
values ((date_trunc('month',current_date)-interval '1 month')::date,true,'Fechamento de teste');

do $$
declare n integer; note_value text;
begin
  select entry_count,note into n,note_value from public.period_closures
  where period_month=(date_trunc('month',current_date)-interval '1 month')::date;
  if n <> 3 then raise exception 'Snapshot should contain 3 entries, got %', n; end if;

  select count(*) into n from public.period_closure_status
  where period_month=(date_trunc('month',current_date)-interval '1 month')::date and is_closed=true;
  if n <> 1 then raise exception 'Realtime closure status was not synchronized on close'; end if;

  update public.period_closures set entry_count=999,note='Tentativa de adulteração'
  where period_month=(date_trunc('month',current_date)-interval '1 month')::date;

  select entry_count,note into n,note_value from public.period_closures
  where period_month=(date_trunc('month',current_date)-interval '1 month')::date;
  if n <> 3 or note_value <> 'Fechamento de teste' then
    raise exception 'Frozen snapshot metadata was modified';
  end if;

  begin
    insert into public.time_entries(person_id,project_id,work_date,task)
    values ('person-a','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            (date_trunc('month',current_date)-interval '1 month')::date + 12,
            'Tentativa de gravação após fechamento');
    raise exception 'Security failure: manager wrote into closed month';
  exception when sqlstate '55000' then null;
  end;

  begin
    insert into public.time_entries(person_id,project_id,work_date,task)
    values ('person-a','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
            (date_trunc('month',current_date)-interval '1 month')::date + 13,
            'Tentativa do gestor com projeto inativo');
    raise exception 'Integrity failure: manager inserted with an inactive project';
  exception when check_violation then null;
  end;
end
$$;
commit;

-- Collaborators can see only the closed/open state and their own totals.
begin;
set local role authenticated;
select set_config('request.jwt.claims',
 '{"sub":"22222222-2222-4222-8222-222222222222","email":"person-a@example.test","role":"authenticated"}', true);

do $$
declare n integer;
begin
  if not public.hours_period_is_closed((date_trunc('month',current_date)-interval '1 month')::date) then
    raise exception 'Collaborator did not receive closed status';
  end if;

  select count(*) into n from public.period_closure_status
  where period_month=(date_trunc('month',current_date)-interval '1 month')::date and is_closed=true;
  if n <> 1 then raise exception 'Collaborator cannot read the realtime closure state'; end if;

  select count(*) into n from public.period_closures;
  if n <> 0 then raise exception 'Collaborator can read manager closure data'; end if;

  select entry_count into n from public.hours_period_stats((date_trunc('month',current_date)-interval '1 month')::date);
  if n <> 2 then raise exception 'Collaborator should see 2 own entries, saw %',n; end if;

  begin
    delete from public.time_entries where id='44444444-4444-4444-8444-444444444444';
    raise exception 'Security failure: collaborator deleted an entry in a closed month';
  exception when sqlstate '55000' then null;
  end;
end
$$;
commit;

-- Reopening requires a reason and preserves the last frozen snapshot.
begin;
set local role authenticated;
select set_config('request.jwt.claims',
 '{"sub":"11111111-1111-4111-8111-111111111111","email":"hours-manager@example.test","role":"authenticated"}', true);

do $$
begin
  begin
    update public.period_closures
      set is_closed=false,note='curto'
      where period_month=(date_trunc('month',current_date)-interval '1 month')::date;
    raise exception 'Security failure: closure reopened without a sufficient reason';
  exception when check_violation then null;
  end;
end
$$;

update public.period_closures
  set is_closed=false,note='Reabertura aprovada por teste automatizado'
  where period_month=(date_trunc('month',current_date)-interval '1 month')::date;

do $$
declare n integer;
begin
  select entry_count into n from public.period_closures
  where period_month=(date_trunc('month',current_date)-interval '1 month')::date;
  if n <> 3 then raise exception 'Reopen changed frozen snapshot, expected 3 got %',n; end if;

  select count(*) into n from public.period_closure_events
  where period_month=(date_trunc('month',current_date)-interval '1 month')::date;
  if n <> 2 then raise exception 'Expected close+reopen audit events, got %',n; end if;

  select count(*) into n from public.period_closure_status
  where period_month=(date_trunc('month',current_date)-interval '1 month')::date and is_closed=false;
  if n <> 1 then raise exception 'Realtime closure status was not synchronized on reopen'; end if;
end
$$;
commit;

select 'Hours and demands database security tests passed' as result;
