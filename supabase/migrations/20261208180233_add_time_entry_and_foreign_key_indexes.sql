-- Indexes for frequent per-person/day time-entry reads and foreign-key maintenance.
create index if not exists time_entries_person_date_start_idx
  on public.time_entries (person_id, work_date, start_time);

create index if not exists period_closure_events_actor_user_idx
  on public.period_closure_events (actor_user_id);

create index if not exists period_closures_closed_by_user_idx
  on public.period_closures (closed_by_user_id);

create index if not exists period_closures_reopened_by_user_idx
  on public.period_closures (reopened_by_user_id);

create index if not exists scale_state_updated_by_user_idx
  on public.scale_state (updated_by);

create index if not exists system_backup_audit_backup_id_idx
  on public.system_backup_audit (backup_id);
