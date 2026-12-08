-- Automatic backups for Escala 5x2.
-- Secrets are generated in PostgreSQL and stored encrypted in Supabase Vault.
-- No credential is exposed to the browser, repository, or Edge Function source.
create extension if not exists pg_cron;
create extension if not exists pg_net;

do $$
declare
  v_secret text;
begin
  if not exists (select 1 from vault.decrypted_secrets where name='escala_backup_project_url') then
    perform vault.create_secret('https://gybdcnxirnjrzdmrpncl.supabase.co','escala_backup_project_url',
      'Project URL used by the Escala 5x2 automatic backup scheduler');
  end if;

  if not exists (select 1 from vault.decrypted_secrets where name='escala_backup_cron_secret') then
    v_secret := encode(extensions.gen_random_bytes(48),'hex');
    perform vault.create_secret(v_secret,'escala_backup_cron_secret',
      'Private bearer secret used only by the Escala 5x2 pg_cron backup job');
    update public.backup_runtime_config
       set cron_secret_hash = encode(extensions.digest(convert_to(v_secret,'UTF8'),'sha256'),'hex'),
           updated_at = now()
     where id = true;
  end if;

  if not exists (select 1 from public.backup_runtime_config where id=true and cron_secret_hash is not null) then
    raise exception 'Backup cron authorization hash is not configured';
  end if;
end
$$;

select cron.schedule(
  'escala-backup-diario',
  '17 6 * * *',
  $job$
    select net.http_post(
      url := (select decrypted_secret from vault.decrypted_secrets where name='escala_backup_project_url') || '/functions/v1/system-backup',
      headers := jsonb_build_object(
        'Content-Type','application/json',
        'x-backup-cron-secret',(select decrypted_secret from vault.decrypted_secrets where name='escala_backup_cron_secret')
      ),
      body := jsonb_build_object('action','create','category','daily'),
      timeout_milliseconds := 60000
    );
  $job$
);

select cron.schedule(
  'escala-backup-mensal',
  '27 6 1 * *',
  $job$
    select net.http_post(
      url := (select decrypted_secret from vault.decrypted_secrets where name='escala_backup_project_url') || '/functions/v1/system-backup',
      headers := jsonb_build_object(
        'Content-Type','application/json',
        'x-backup-cron-secret',(select decrypted_secret from vault.decrypted_secrets where name='escala_backup_cron_secret')
      ),
      body := jsonb_build_object('action','create','category','monthly'),
      timeout_milliseconds := 60000
    );
  $job$
);

select cron.schedule(
  'escala-backup-anual',
  '37 6 1 1 *',
  $job$
    select net.http_post(
      url := (select decrypted_secret from vault.decrypted_secrets where name='escala_backup_project_url') || '/functions/v1/system-backup',
      headers := jsonb_build_object(
        'Content-Type','application/json',
        'x-backup-cron-secret',(select decrypted_secret from vault.decrypted_secrets where name='escala_backup_cron_secret')
      ),
      body := jsonb_build_object('action','create','category','yearly'),
      timeout_milliseconds := 60000
    );
  $job$
);
