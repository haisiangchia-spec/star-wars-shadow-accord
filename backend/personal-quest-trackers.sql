-- Private personal quests use current character ownership, never party-wide publication.
drop policy if exists read_reveals on public.reveals;
create policy read_reveals on public.reveals for select to authenticated using (
 exists(select 1 from public.memberships m where m.campaign_id=reveals.campaign_id and m.user_id=auth.uid()
 and (m.role='gm' or (case when reveals.id like 'tracker:personal:%' then exists(
 select 1 from public.character_sheets s where s.campaign_id=reveals.campaign_id and s.id=reveals.body->>'sheet' and s.owner_id=auth.uid() and not coalesce((s.body->>'slot_reserved')::boolean,false))
 else reveals.recipient is null or reveals.recipient=auth.uid() end)))
);
CREATE OR REPLACE FUNCTION public.tracker_sync(p_campaign uuid, p_key text, p_before integer, p_value integer, p_active boolean, p_peak integer DEFAULT NULL::integer)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare cfg jsonb; prior jsonb; fired jsonb; rule jsonb; rid text; threshold integer; direction text; hit boolean; results jsonb:='[]'::jsonb; audience text; recipient_id uuid; public_body jsonb;
begin
if p_key like 'personal:%' then
 select c->>'sheet' into audience from public.gm_records p cross join lateral jsonb_array_elements(coalesce(p.body->'personalClocks','[]')) c where p.campaign_id=p_campaign and p.id='pack' and c->>'id'=substring(p_key from 10);
 if audience not in ('PC01','PC02','PC03') or audience is null then raise exception 'Personal clock requires an assigned protagonist';end if;
 select owner_id into recipient_id from public.character_sheets where campaign_id=p_campaign and id=audience;
end if;
select body into cfg from public.gm_records where campaign_id=p_campaign and id='tracker-config:'||p_key;
if cfg is null then return; end if;
select body into prior from public.gm_records where campaign_id=p_campaign and id='tracker-state:'||p_key for update;
fired=coalesce(prior->'fired','{}'::jsonb);
for rule in select value from jsonb_array_elements(coalesce(cfg->'rules','[]'::jsonb)) loop
 rid=rule->>'id'; threshold=(rule->>'at')::integer; direction=rule->>'direction';
 if rid is null or threshold is null or direction not in ('up','down') then continue; end if;
 hit=false;
 if p_active and p_value is not null then
  if p_before is null then
   hit=not (fired ? rid) and (case when direction='down' then p_value<=threshold else p_value>=threshold end);
  elsif direction='down' then hit=p_peak is null and p_before>threshold and p_value<=threshold;
  else hit=(p_before<threshold and greatest(p_value,coalesce(p_peak,p_value))>=threshold) or (p_peak is not null and p_peak>=(cfg->>'max')::integer and p_value>=threshold and threshold>=(cfg->>'min')::integer and p_before>=threshold); end if;
 end if;
 if hit then fired=jsonb_set(fired,array[rid],to_jsonb(coalesce((fired->>rid)::integer,0)+1)); end if;
 if fired ? rid and coalesce((rule->>'share')::boolean,false) and trim(coalesce(rule->>'text',''))<>'' then
  results=results||jsonb_build_array(jsonb_build_object('id',rid,'text',rule->>'text','count',(fired->>rid)::integer));
 end if;
end loop;
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'tracker-state:'||p_key,jsonb_build_object('value',p_value,'active',p_active,'fired',fired))
on conflict(campaign_id,id) do update set body=excluded.body;
if coalesce((cfg->>'published')::boolean,false) then
 public_body=jsonb_build_object('kind','tracker','title',cfg->>'title','text',coalesce(cfg->>'description',''),'value',p_value,'min',(cfg->>'min')::integer,'max',(cfg->>'max')::integer,'active',p_active,'consequences',results,'group',split_part(p_key,':',1),'updatedAt',now());
 if audience is not null then public_body=public_body||jsonb_build_object('sheet',audience);end if;
 insert into public.reveals(campaign_id,id,recipient,body) values(p_campaign,'tracker:'||p_key,recipient_id,public_body)
 on conflict(campaign_id,id) do update set body=excluded.body,recipient=excluded.recipient;
else delete from public.reveals where campaign_id=p_campaign and id='tracker:'||p_key;
end if;
end $function$
;
create or replace function public.personal_tracker_record_changed() returns trigger language plpgsql security invoker set search_path='' as $$
declare target text; spec jsonb; current_record jsonb; before_ticks integer;
begin
 target=case when new.id like 'personal-clock:%' then substring(new.id from 16) else substring(new.id from 25) end;
 select c into spec from public.gm_records p cross join lateral jsonb_array_elements(coalesce(p.body->'personalClocks','[]')) c where p.campaign_id=new.campaign_id and p.id='pack' and c->>'id'=target;
 if spec is null or spec->>'sheet' is null then raise exception 'Unknown or unassigned personal clock';end if;
 if new.id like 'personal-clock:%' then
  current_record=new.body;
  before_ticks=case when tg_op='UPDATE' and coalesce((old.body->>'active')::boolean,true) then (old.body->>'ticks')::integer else null end;
 else
  if (new.body->>'min')::integer<>0 or (new.body->>'max')::integer<>(spec->>'size')::integer then raise exception 'Personal clock range is fixed';end if;
  select body into current_record from public.gm_records where campaign_id=new.campaign_id and id='personal-clock:'||target;
 end if;
 perform public.tracker_sync(new.campaign_id,'personal:'||target,before_ticks,coalesce((current_record->>'ticks')::integer,(spec->>'initial')::integer),coalesce((current_record->>'active')::boolean,true));
 return new;
end $$;
drop trigger if exists personal_tracker_record_change on public.gm_records;
create trigger personal_tracker_record_change after insert or update on public.gm_records for each row when(new.id like 'personal-clock:%' or new.id like 'tracker-config:personal:%') execute function public.personal_tracker_record_changed();
revoke all on function public.personal_tracker_record_changed() from public,anon,authenticated;
create or replace function public.personal_tracker_step(p_campaign uuid,p_id uuid,p_target text,p_delta integer default null,p_active boolean default null,p_reason text default '') returns jsonb language plpgsql security invoker set search_path='' as $$
declare spec jsonb; b jsonb; prior jsonb; day_no integer; k text;
begin
 if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
 if p_id is null or trim(coalesce(p_reason,''))='' or ((p_delta is null)=(p_active is null)) then raise exception 'Provide a single adjustment and reason';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
 select body into prior from public.gm_records where campaign_id=p_campaign and id='personal-event:'||p_id::text;if found then return prior;end if;
 select c into spec from public.gm_records p cross join lateral jsonb_array_elements(coalesce(p.body->'personalClocks','[]')) c where p.campaign_id=p_campaign and p.id='pack' and c->>'id'=p_target;
 if spec is null or spec->>'sheet' is null then raise exception 'Unknown personal clock';end if;
 select (body->>'day')::integer into day_no from public.gm_records where campaign_id=p_campaign and id='strategy-state';
 k='personal-clock:'||p_target;select body into b from public.gm_records where campaign_id=p_campaign and id=k for update;
 b=coalesce(b,jsonb_build_object('id',p_target,'ticks',spec->'initial','size',spec->'size','active',true,'history','[]'::jsonb));
 if p_delta is not null then
  if p_delta not between -5 and 5 or p_delta=0 or not coalesce((b->>'active')::boolean,true) then raise exception 'Invalid adjustment or inactive clock';end if;
  b=jsonb_set(b,'{ticks}',to_jsonb(greatest(0,least((spec->>'size')::integer,(b->>'ticks')::integer+p_delta))));
 else b=jsonb_set(b,'{active}',to_jsonb(p_active));end if;
 b=b||jsonb_build_object('sheet',spec->>'sheet','day',day_no,'history',coalesce(b->'history','[]'::jsonb)||jsonb_build_array(jsonb_build_object('day',day_no,'delta',p_delta,'active',p_active,'reason',p_reason)));
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,k,b) on conflict(campaign_id,id) do update set body=excluded.body;
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,'personal-event:'||p_id::text,b);
 return b;
end $$;
revoke all on function public.personal_tracker_step(uuid,uuid,text,integer,boolean,text) from public,anon,authenticated;
grant execute on function public.personal_tracker_step(uuid,uuid,text,integer,boolean,text) to authenticated;
insert into public.gm_records(campaign_id,id,body)
select p.campaign_id,'tracker-config:personal:'||(c->>'id'),jsonb_build_object('title',c->>'title','description',coalesce(c->>'playerDescription',''),'min',0,'max',(c->>'size')::integer,'published',false,'rules',jsonb_build_array(public.tracker_rule('completion',(c->>'size')::integer,'up',coalesce(c->>'playerCompletion','Resolve the personal development through play.'))))
from public.gm_records p cross join lateral jsonb_array_elements(coalesce(p.body->'personalClocks','[]')) c where p.id='pack' and c->>'sheet' in ('PC01','PC02','PC03') on conflict(campaign_id,id) do nothing;
