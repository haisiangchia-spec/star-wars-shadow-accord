create or replace function public.personal_story_step(p_campaign uuid,p_id uuid,p_op text,p_sheet text,p_target text,p_day integer,p_data jsonb,p_reason text) returns jsonb language plpgsql security invoker set search_path='' as $$
declare pk jsonb; st jsonb; b jsonb; r jsonb; k text; spec jsonb; n integer; v text; old text; kind text; title text; descr text; target_sheet text;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
if p_id is null or p_day is null or p_day<0 or trim(coalesce(p_reason,''))='' or jsonb_typeof(p_data) is distinct from 'object' then raise exception 'Day, data and justification required';end if;
perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
select body into r from public.gm_records where campaign_id=p_campaign and id='personal-event:'||p_id::text;if found then return r;end if;
select body into pk from public.gm_records where campaign_id=p_campaign and id='pack';
select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';
if st is null or p_day>(st->>'day')::integer then raise exception 'Day exceeds current campaign chronology';end if;
if p_op in ('relationship','promise','promise_update','quest','reveal') and not exists(select 1 from public.character_sheets where campaign_id=p_campaign and id=p_sheet) then raise exception 'Character required';end if;
case p_op
when 'relationship' then
select x into spec from jsonb_array_elements(pk->'npcs') x where x->>'id'=p_target;
if spec is null then raise exception 'Unknown NPC';end if;
k='relationship:'||p_sheet||':'||p_target;
select body into b from public.gm_records where campaign_id=p_campaign and id=k;
n=(p_data->>'delta')::integer;
if n is null or n not in (-2,-1,0,1,2) or trim(coalesce(p_data->>'description',''))='' then raise exception 'Trust adjustment and description required';end if;
if b is not null and p_day<(b->>'day')::integer then raise exception 'Cannot backdate relationship';end if;
b=jsonb_build_object('sheet',p_sheet,'npc',p_target,'trust',greatest(-2,least(2,coalesce((b->>'trust')::integer,0)+n)),'day',p_day,'description',p_data->>'description','history',coalesce(b->'history','[]'::jsonb)||jsonb_build_array(jsonb_build_object('day',p_day,'previous',b->'trust','delta',n,'reason',p_reason,'description',p_data->>'description')));
when 'clock' then
select x into spec from jsonb_array_elements(pk->'personalClocks') x where x->>'id'=p_target;
if spec is null then raise exception 'Unknown personal clock';end if;
k='personal-clock:'||p_target;
select body into b from public.gm_records where campaign_id=p_campaign and id=k;
if b is null then b=jsonb_build_object('id',p_target,'ticks',spec->'initial','size',spec->'size','active',true,'day',0,'history','[]'::jsonb);end if;
if p_day<(b->>'day')::integer then raise exception 'Cannot backdate clock';end if;
n=(p_data->>'delta')::integer;
if n is null or n not between -5 and 5 or n=0 then raise exception 'Nonzero adjustment between -5 and 5 required';end if;
b=b||jsonb_build_object('ticks',greatest(0,least((b->>'size')::integer,(b->>'ticks')::integer+n)),'day',p_day,'history',(b->'history')||jsonb_build_array(jsonb_build_object('day',p_day,'previous',b->'ticks','delta',n,'reason',p_reason)));
when 'promise' then
select x into spec from jsonb_array_elements(pk->'npcs') x where x->>'id'=p_target;
if spec is null or trim(coalesce(p_data->>'description',''))='' then raise exception 'NPC and actual promise required';end if;
k='promise:'||p_id::text;
b=jsonb_build_object('id',p_id,'sheet',p_sheet,'npc',p_target,'description',p_data->>'description','status','open','day',p_day,'history','[]'::jsonb);
when 'promise_update' then
k='promise:'||p_target;
select body into b from public.gm_records where campaign_id=p_campaign and id=k;
if b is null or b->>'sheet'<>p_sheet then raise exception 'Promise not found for character';end if;
if p_day<(b->>'day')::integer or b->>'status'<>'open' then raise exception 'Promise already resolved or date invalid';end if;
v=p_data->>'status';if v is null or v not in ('fulfilled','broken','released') then raise exception 'Invalid promise resolution';end if;
b=b||jsonb_build_object('status',v,'day',p_day,'history',(b->'history')||jsonb_build_array(jsonb_build_object('day',p_day,'status',v,'reason',p_reason)));
when 'quest' then
select x into spec from jsonb_array_elements(pk->'quests') x where x->>'id'=p_target;
if spec is null then raise exception 'Unknown quest';end if;
target_sheet=case left(p_target,2) when 'VT' then 'PC01' when 'DF' then 'PC02' when 'SV' then 'PC03' else p_sheet end;
if p_sheet<>target_sheet then raise exception 'Quest belongs to another protagonist';end if;
k='personal-quest:'||p_sheet||':'||p_target;
select body into b from public.gm_records where campaign_id=p_campaign and id=k;
old=coalesce(b->>'status','locked');v=p_data->>'status';
if b is not null and p_day<(b->>'day')::integer then raise exception 'Cannot backdate quest';end if;
if not ((old='locked' and v='available') or (old='available' and v in ('active','declined','unavailable')) or (old='active' and v in ('completed','failed','abandoned','unavailable')) or (old in ('declined','unavailable') and v='available')) or v is null then raise exception 'Invalid quest transition';end if;
if trim(coalesce(p_data->>'description',''))='' then raise exception 'Actual access or outcome required';end if;
b=jsonb_build_object('sheet',p_sheet,'quest',p_target,'status',v,'day',p_day,'description',p_data->>'description','history',coalesce(b->'history','[]'::jsonb)||jsonb_build_array(jsonb_build_object('day',p_day,'previous',old,'status',v,'reason',p_reason)));
when 'reveal' then
title=trim(coalesce(p_data->>'title',''));descr=trim(coalesce(p_data->>'description',''));
if title='' or descr='' then raise exception 'Explicit player-safe title and text required';end if;
-- A revelation must refer to a recorded personal item, and character ownership must match where applicable.
if p_target not like 'relationship:%' and p_target not like 'promise:%' and p_target not like 'personal-quest:%' and p_target not like 'personal-clock:%' then raise exception 'Invalid personal record reference';end if;
select body into b from public.gm_records where campaign_id=p_campaign and id=p_target;
if b is null or (b ? 'sheet' and b->>'sheet'<>p_sheet) then raise exception 'Record not available for character';end if;
if p_day<(b->>'day')::integer then raise exception 'Reveal cannot precede recorded update';end if;
insert into public.investigation_knowledge(campaign_id,id,sheet_id,title,description,kind,day) values(p_campaign,p_id,p_sheet,title,descr,'note',p_day);
else raise exception 'Unknown personal story operation';
end case;
if p_op<>'reveal' then insert into public.gm_records(campaign_id,id,body) values(p_campaign,k,b) on conflict(campaign_id,id) do update set body=excluded.body;end if;
r=jsonb_build_object('operation',p_op,'key',coalesce(k,p_target),'sheet',p_sheet,'target',p_target,'day',p_day,'reason',p_reason,'data',p_data,'record',b);
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'personal-event:'||p_id::text,r);return r;
end $$;
revoke all on function public.personal_story_step(uuid,uuid,text,text,text,integer,jsonb,text) from public,anon,authenticated;
grant execute on function public.personal_story_step(uuid,uuid,text,text,text,integer,jsonb,text) to authenticated;