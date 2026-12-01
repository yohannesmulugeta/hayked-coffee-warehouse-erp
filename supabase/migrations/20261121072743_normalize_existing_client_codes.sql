-- Preserve the previous display code; business relationships use the unchanged UUID.
lock table public.clients in share row exclusive mode;
select setval('private.client_code_counter', coalesce(max(substring(code from '[0-9]+$')::bigint),0)+1,false)
from public.clients where code ~ '^HYK-[A-Z]{3}-[0-9]{4}-[0-9]+$';
create table private.client_code_history (
  client_id uuid primary key references public.clients(id),
  previous_code text not null,
  replacement_code text not null unique,
  changed_at timestamptz not null default now()
);
revoke all on private.client_code_history from public,anon,authenticated;
do $$
declare client record; replacement text; letters text; serial text;
begin
  for client in select id,code,legal_name from public.clients
    where code !~ '^HYK-[A-Z]{3}-[0-9]{4}-[0-9]+$' order by created_at,id
  loop
    letters := left(regexp_replace(upper(client.legal_name),'[^A-Z]','','g'),3);
    if length(letters) <> 3 then raise exception 'Client % requires a three-letter company code',client.id; end if;
    loop
      serial := nextval('private.client_code_counter')::text;
      replacement := 'HYK-' || letters || '-' || extract(year from now() at time zone 'Africa/Addis_Ababa')::integer::text || '-' || lpad(serial,greatest(3,length(serial)),'0');
      exit when not exists(select 1 from public.clients where code=replacement);
    end loop;
    insert into private.client_code_history(client_id,previous_code,replacement_code) values(client.id,client.code,replacement);
    update public.clients set code=replacement where id=client.id;
  end loop;
end $$;
