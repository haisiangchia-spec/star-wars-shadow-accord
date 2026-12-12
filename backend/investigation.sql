create table public.investigation_knowledge(
campaign_id uuid not null references public.campaigns on delete cascade,
id uuid not null,
sheet_id text not null,
title text not null,
description text not null,
kind text not null check(kind in ('evidence','conclusion','note')),
day integer not null check(day>=0),
primary key(campaign_id,id,sheet_id),
foreign key(campaign_id,sheet_id) references public.character_sheets(campaign_id,id) on delete cascade
);
alter table public.investigation_knowledge enable row level security;
revoke all on public.investigation_knowledge from anon,authenticated;
grant select,insert on public.investigation_knowledge to authenticated;
create policy knowledge_read on public.investigation_knowledge for select to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=investigation_knowledge.campaign_id and m.user_id=auth.uid() and (m.role='gm' or exists(select 1 from public.character_sheets s where s.campaign_id=investigation_knowledge.campaign_id and s.id=investigation_knowledge.sheet_id and s.owner_id=auth.uid()))));
create policy knowledge_insert on public.investigation_knowledge for insert to authenticated with check(exists(select 1 from public.memberships m where m.campaign_id=investigation_knowledge.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create or replace function public.investigation_step(p_campaign uuid,p_id uuid,p_op text,p_target text,p_day integer,p_data jsonb,p_reason text) returns jsonb language plpgsql security invoker set search_path='' as $$
declare pk jsonb; st jsonb; r jsonb; b jsonb; spec jsonb; k text; s text; kind text; ids text[]; title text; descr text; src text; n integer;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
if p_id is null or p_day is null or p_day<0 or trim(coalesce(p_reason,''))='' or jsonb_typeof(p_data) is distinct from 'object' then raise exception 'Valid day, data and justification required';end if;
perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
select body into r from public.gm_records where campaign_id=p_campaign and id='investigation-event:'||p_id::text;if found then return r;end if;
select body into pk from public.gm_records where campaign_id=p_campaign and id='pack';
select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';
if st is null or p_day>(st->>'day')::integer then raise exception 'Evidence date cannot exceed current campaign day';end if;
kind=case when p_target ~ '^C[0-9]{3}$' then 'evidence' when p_target ~ '^R[0-9]{2}$' then 'conclusion' else null end;
if kind is null then raise exception 'Invalid registry ID';end if;
select v into spec from jsonb_array_elements(case when kind='evidence' then pk->'clues' else pk->'conclusions' end) v where v->>'id'=p_target;
if spec is null then raise exception 'Unknown registry item';end if;
k='investigation:'||p_target;
select body into b from public.gm_records where campaign_id=p_campaign and id=k;
case p_op
when 'record' then
if kind<>'evidence' or b is not null then raise exception 'New evidence record required';end if;
if trim(coalesce(p_data->>'source',''))='' or trim(coalesce(p_data->>'holder',''))='' or trim(coalesce(p_data->>'description',''))='' or coalesce(p_data->>'authenticity','') not in ('unverified','authenticated','disputed','fabricated') or coalesce(p_data->>'completeness','') not in ('partial','complete','unknown') then raise exception 'Evidence source, holder, description and status required';end if;
b=jsonb_build_object('target',p_target,'kind',kind,'first_day',p_day,'last_day',p_day,'source',p_data->>'source','holder',p_data->>'holder','description',p_data->>'description','authenticity',p_data->>'authenticity','completeness',p_data->>'completeness','custody',coalesce(p_data->>'custody','held'),'updates','[]'::jsonb);
when 'update' then
if kind<>'evidence' or b is null then raise exception 'Record evidence first';end if;
if p_day<(b->>'last_day')::integer then raise exception 'Cannot backdate evidence update';end if;
if trim(coalesce(p_data->>'holder',''))='' or trim(coalesce(p_data->>'description',''))='' or coalesce(p_data->>'authenticity','') not in ('unverified','authenticated','disputed','fabricated') or coalesce(p_data->>'completeness','') not in ('partial','complete','unknown') then raise exception 'Evidence status and custody required';end if;
b=b||jsonb_build_object('last_day',p_day,'holder',p_data->>'holder','description',p_data->>'description','authenticity',p_data->>'authenticity','completeness',p_data->>'completeness','custody',coalesce(p_data->>'custody','held'),'updates',(b->'updates')||jsonb_build_array(jsonb_build_object('day',p_day,'previous',b-'updates','reason',p_reason)));
when 'conclude' then
if kind<>'conclusion' then raise exception 'Conclusion ID required';end if;
if b is not null and p_day<(b->>'last_day')::integer then raise exception 'Cannot backdate conclusion revision';end if;
if coalesce(p_data->>'status','') not in ('hypothesis','supported','confirmed','rejected') or trim(coalesce(p_data->>'description',''))='' or jsonb_typeof(p_data->'evidence') is distinct from 'array' then raise exception 'Conclusion status, explanation and evidence list required';end if;
for s in select jsonb_array_elements_text(p_data->'evidence') loop
if not exists(select 1 from public.gm_records where campaign_id=p_campaign and id='investigation:'||s and body->>'kind'='evidence') then raise exception 'Evidence not recorded: %',s;end if;
end loop;
if p_data->>'status' in ('supported','confirmed') and jsonb_array_length(p_data->'evidence')=0 then raise exception 'Supporting evidence required';end if;
b=jsonb_build_object('target',p_target,'kind',kind,'first_day',coalesce((b->>'first_day')::integer,p_day),'last_day',p_day,'status',p_data->>'status','description',p_data->>'description','evidence',p_data->'evidence','updates',coalesce(b->'updates','[]'::jsonb)||case when b is null then '[]'::jsonb else jsonb_build_array(b-'updates') end);
when 'reveal' then
if b is null then raise exception 'Record item before revealing';end if;
if p_day<(b->>'first_day')::integer then raise exception 'Cannot reveal before acquisition';end if;
title=trim(coalesce(p_data->>'title',''));descr=trim(coalesce(p_data->>'description',''));
if title='' or descr='' or jsonb_typeof(p_data->'recipients') is distinct from 'array' then raise exception 'Explicit player-safe title, text and recipients required';end if;
select array_agg(distinct v) into ids from jsonb_array_elements_text(p_data->'recipients') v;
if coalesce(cardinality(ids),0)=0 then raise exception 'Choose at least one character';end if;
foreach s in array ids loop
if not exists(select 1 from public.character_sheets where campaign_id=p_campaign and id=s) then raise exception 'Unknown character';end if;
insert into public.investigation_knowledge(campaign_id,id,sheet_id,title,description,kind,day) values(p_campaign,p_id,s,title,descr,kind,p_day);
end loop;
-- Never copy the private clue text, IDs, links or GM explanation into the player table.
else raise exception 'Unknown investigation operation';
end case;
if p_op<>'reveal' then insert into public.gm_records(campaign_id,id,body) values(p_campaign,k,b) on conflict(campaign_id,id) do update set body=excluded.body;end if;
r=jsonb_build_object('operation',p_op,'target',p_target,'day',p_day,'reason',p_reason,'data',p_data,'record',b);
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'investigation-event:'||p_id::text,r);
return r;
end $$;
revoke all on function public.investigation_step(uuid,uuid,text,text,integer,jsonb,text) from public,anon,authenticated;
grant execute on function public.investigation_step(uuid,uuid,text,text,integer,jsonb,text) to authenticated;