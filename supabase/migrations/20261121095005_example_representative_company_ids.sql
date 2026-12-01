-- User-authorized sample identification for demonstration records.
lock table public.authorized_representatives in access exclusive mode;
create table private.representative_demo_id_history (
 representative_id uuid primary key references public.authorized_representatives(id),
 previous_identity_type text,
 previous_identity_number text not null,
 sample_identity_number text not null,
 changed_at timestamptz not null default now()
);
revoke all on private.representative_demo_id_history from public,anon,authenticated;
insert into private.representative_demo_id_history(representative_id,previous_identity_type,previous_identity_number,sample_identity_number)
select r.id,r.identity_type,r.identity_number,
 'DEMO-'||split_part(c.code,'-',2)||'-'||lpad((row_number() over(partition by r.client_id order by r.full_name,r.id))::text,3,'0')
from public.authorized_representatives r join public.clients c on c.id=r.client_id where r.identity_type is null;
update public.authorized_representatives r set identity_type='COMPANY_ID',identity_number=h.sample_identity_number
from private.representative_demo_id_history h where h.representative_id=r.id;
