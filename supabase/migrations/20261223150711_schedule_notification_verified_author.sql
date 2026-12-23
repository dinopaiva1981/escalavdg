create or replace function public.notify_scale_person_changes()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
 p record; old_person jsonb; new_person jsonb; old_overrides jsonb; new_overrides jsonb;
 actor text; detail text; msg text; metadata jsonb; fields text; dates text;
begin
 if new.state is not distinct from old.state then return new; end if;
 -- Only attribute to the authenticated author of this exact update.
 if auth.uid() is not null and new.updated_by = auth.uid() then
  select nullif(btrim(sp.display_name),'') into actor from public.staff_profiles sp
   where sp.auth_user_id=auth.uid() and sp.is_active and sp.can_manage_schedule limit 1;
 end if;
 for p in select auth_user_id,person_id from public.staff_profiles where role='collaborator' and is_active=true and person_id is not null loop
  select e into old_person from jsonb_array_elements(coalesce(old.state->'people','[]'::jsonb)) e where e->>'id'=p.person_id limit 1;
  select e into new_person from jsonb_array_elements(coalesce(new.state->'people','[]'::jsonb)) e where e->>'id'=p.person_id limit 1;
  select coalesce(jsonb_object_agg(k,v),'{}'::jsonb) into old_overrides from jsonb_each(coalesce(old.state->'ov','{}'::jsonb)) x(k,v) where k like p.person_id||'|%';
  select coalesce(jsonb_object_agg(k,v),'{}'::jsonb) into new_overrides from jsonb_each(coalesce(new.state->'ov','{}'::jsonb)) x(k,v) where k like p.person_id||'|%';
  if old_person is distinct from new_person or old_overrides is distinct from new_overrides then
   detail := null; fields := null; dates := null;
   if old_person is distinct from new_person then
    select string_agg(distinct label, ', ' order by label) into fields from (
      select case k
       when 'group' then 'grupo' when 'tl' then 'grupo' when 'plantaoDay' then 'plantão' when 'plantaoTl' then 'plantão'
       when 'start' then 'horário' when 'end' then 'horário' when 'wS' then 'horário de plantão' when 'wE' then 'horário de plantão'
       when 'bS' then 'intervalo' when 'bE' then 'intervalo' when 'wbS' then 'intervalo' when 'wbE' then 'intervalo'
       when 'home' then 'home office' when 'homeMain' then 'home office' when 'vac' then 'férias'
       when 'abono' then 'abonos' when 'active' then 'situação cadastral' when 'requiresHours' then 'apontamentos'
       else 'cadastro' end as label
      from (select jsonb_object_keys(coalesce(old_person,'{}'::jsonb)) as k union select jsonb_object_keys(coalesce(new_person,'{}'::jsonb))) ks
      where old_person->k is distinct from new_person->k
    ) as changed;
    detail := coalesce(fields,'cadastro') || ' atualizado(s)';
   end if;
   if old_overrides is distinct from new_overrides then
    select string_agg(day, ', ' order by day) into dates from (
      select distinct split_part(k,'|',2) as day
      from (select jsonb_object_keys(old_overrides) as k union select jsonb_object_keys(new_overrides)) ks
      where old_overrides->k is distinct from new_overrides->k
       and split_part(k,'|',2) ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      order by day limit 5
    ) d;
    detail := concat_ws(' · ',detail,'Dias/horários alterados' || case when dates is not null then ': '||dates else '' end);
   end if;
   msg := 'A gestão publicou uma mudança na sua jornada ou nos seus dias de trabalho. Confira sua escala.';
   metadata := jsonb_build_object('tab','escala','person_id',p.person_id,'published_at',new.updated_at);
   if actor is not null then
    metadata := metadata || jsonb_build_object('changed_by',actor,'change',coalesce(detail,'Ajuste na escala'),'changed_at',new.updated_at);
    msg := msg || E'\nAlterado por ' || actor || ': ' || coalesce(detail,'Ajuste na escala');
   end if;
   insert into public.notifications(recipient_user_id,person_id,type,title,body,priority,data,dedupe_key)
   values(p.auth_user_id,p.person_id,'schedule_changed','Sua escala foi alterada',msg,'important',metadata, 'scale:'||new.version||':'||p.person_id)
   on conflict (recipient_user_id,dedupe_key) where dedupe_key is not null do nothing;
  end if;
 end loop;
 return new;
end
$function$;
