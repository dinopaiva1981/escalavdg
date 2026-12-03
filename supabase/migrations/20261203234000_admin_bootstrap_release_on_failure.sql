create or replace function public.release_admin_bootstrap(p_token_hash text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  affected integer := 0;
begin
  update public.admin_bootstrap
    set claimed_at = null
  where token_hash = p_token_hash
    and claimed_at is not null
    and not exists (
      select 1 from public.staff_profiles p
      where p.role = 'admin_master'
    );
  get diagnostics affected = row_count;
  return affected = 1;
end
$fn$;

revoke all on function public.release_admin_bootstrap(text) from public, anon, authenticated;
grant execute on function public.release_admin_bootstrap(text) to service_role;
