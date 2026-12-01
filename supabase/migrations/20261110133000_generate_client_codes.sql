create sequence private.client_code_counter;

lock table public.clients in share row exclusive mode;
select setval(
  'private.client_code_counter',
  coalesce(max(substring(code from '[0-9]+$')::bigint), 0) + 1,
  false
)
from public.clients
where code ~ '^HYK-[A-Z]{3}-[0-9]{4}-[0-9]+$';

create function private.generate_client_code()
returns trigger language plpgsql security definer set search_path='' as $$
declare
  serial text;
  calendar_year text := extract(year from now() at time zone 'Africa/Addis_Ababa')::integer::text;
begin
  if new.code ~ '^AUTO-[A-Z]{3}$' then
    serial := nextval('private.client_code_counter')::text;
    new.code := 'HYK-' || substring(new.code from 6) || '-' || calendar_year || '-' ||
      lpad(serial, greatest(3, length(serial)), '0');
  end if;
  return new;
end;
$$;
revoke all on function private.generate_client_code() from public,anon,authenticated;

create trigger generate_client_code before insert on public.clients
for each row execute function private.generate_client_code();
