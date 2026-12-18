-- Lay Low replaces system pressure with a GM-approved campaign clock reduction. Keep historic pressure data intact.
CREATE OR REPLACE FUNCTION public.resolve_downtime(p_campaign uuid, p_episode text, p_id uuid, p_sheet text, p_activity text, p_target text DEFAULT ''::text, p_roll integer DEFAULT NULL::integer, p_critical boolean DEFAULT false, p_paid boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b jsonb; n integer; cost integer; result jsonb; ticks integer; old integer; key text; st text; restricted boolean:=false; strategy jsonb; clock_state jsonb; clock_id text; reason text; shift integer;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
if p_activity='lay_low' then perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0)); end if;
select status into st from public.downtime_intervals where campaign_id=p_campaign and episode=p_episode for update;
if not found then raise exception 'Interval not found'; end if;
select e.result into result from public.downtime_events e where campaign_id=p_campaign and id=p_id;
if found then return result; end if;
if st<>'open' then raise exception 'Interval closed'; end if;
select body into b from public.character_sheets where campaign_id=p_campaign and id=p_sheet for update;
if not found then raise exception 'Character missing'; end if;
select count(*) into n from public.downtime_events where campaign_id=p_campaign and episode=p_episode and sheet_id=p_sheet and not paid and not coalesce((downtime_events.result->>'restricted')::boolean,false);
if n>=2 and not p_paid then
if p_activity not in ('acquire_asset','lay_low') or not (coalesce(b->'abilities','[]'::jsonb) ? 'Air of Respectability') or exists(select 1 from public.downtime_events e where e.campaign_id=p_campaign and e.episode=p_episode and e.sheet_id=p_sheet and coalesce((e.result->>'restricted')::boolean,false)) then raise exception 'Free activities exhausted'; end if;
restricted:=true;
end if;
cost=case when p_paid then 1 else 0 end;
if coalesce((b->>'cred')::integer,0)<cost then raise exception 'Insufficient personal Cred'; end if;
b=jsonb_set(b,'{cred}',to_jsonb(coalesce((b->>'cred')::integer,0)-cost));
if p_activity in ('vice','recover','project','acquire_asset','lay_low') and (p_roll is null or p_roll not between 1 and 6 or (p_critical and p_roll<>6)) then raise exception 'Valid physical roll required'; end if;
ticks=case when p_critical then 5 when p_roll=6 then 3 when p_roll>=4 then 2 else 1 end;
result=jsonb_build_object('activity',p_activity,'paid',p_paid,'cost',cost,'restricted',restricted);
case p_activity
when 'vice' then
old=coalesce((b->>'stress')::integer,0);
b=jsonb_set(b,'{stress}',to_jsonb(greatest(0,old-p_roll)));
result=result||jsonb_build_object('stress_recovered',least(old,p_roll),'overindulgence',p_roll>old);
when 'train' then
if p_target not in ('Insight','Prowess','Resolve','Playbook') then raise exception 'Invalid XP track'; end if;
if exists(select 1 from public.downtime_events where campaign_id=p_campaign and episode=p_episode and sheet_id=p_sheet and activity='train' and target=p_target) then raise exception 'Track already trained this interval'; end if;
b=jsonb_set(b,'{xp_tracks}',coalesce(b->'xp_tracks','{}'::jsonb));
old=coalesce((b->'xp_tracks'->>p_target)::integer,0);
b=jsonb_set(b,array['xp_tracks',p_target],to_jsonb(old+case when p_target='Prowess' then 2 else 1 end));
result=result||jsonb_build_object('track',p_target,'xp',old+case when p_target='Prowess' then 2 else 1 end);
when 'recover' then
if exists(select 1 from jsonb_array_elements(coalesce(b->'harm','[]'::jsonb)) h where jsonb_typeof(h)<>'object') then raise exception 'Convert legacy harm to structured harm first'; end if;
b=jsonb_set(b,'{harm}',(select coalesce(jsonb_agg(h),'[]'::jsonb) from jsonb_array_elements(coalesce(b->'harm','[]'::jsonb)) h where (h->>'level')::integer<>1));
old=coalesce((b->>'healing')::integer,0);
b=jsonb_set(b,'{healing}',to_jsonb(old+ticks));
result=result||jsonb_build_object('ticks',ticks,'healing_total',old+ticks,'gm_review',old+ticks>=6);
when 'project' then
if length(trim(p_target)) not between 1 and 100 then raise exception 'Project name required'; end if;
b=jsonb_set(b,'{projects}',coalesce(b->'projects','{}'::jsonb));
old=coalesce((b->'projects'->>p_target)::integer,0);
b=jsonb_set(b,array['projects',p_target],to_jsonb(old+ticks));
result=result||jsonb_build_object('ticks',ticks,'project_total',old+ticks);
when 'acquire_asset' then
if length(trim(p_target)) not between 1 and 100 then raise exception 'Asset description required'; end if;
result=result||jsonb_build_object('asset',p_target,'quality_relative_to_crew',case when p_critical then 2 when p_roll=6 then 1 when p_roll>=4 then 0 else -1 end,'gm_review',true,'favors_owed',coalesce(b->'abilities','[]'::jsonb) ? 'Favors Owed');
when 'lay_low' then
clock_id=trim(split_part(p_target,'|',1)); reason=trim(substr(p_target,position('|' in p_target)+1));
if position('|' in p_target)=0 or length(reason) not between 1 and 500 then raise exception 'Choose a campaign threat clock and explain how the action reduces it'; end if;
select body into strategy from public.gm_records where campaign_id=p_campaign and id='strategy-state' for update;
clock_state=strategy->'clocks'->clock_id;
if clock_state is null or not coalesce((clock_state->>'active')::boolean,false) or coalesce((clock_state->>'ticks')::integer,0)<1 then raise exception 'Choose an active campaign clock with progress'; end if;
old=(clock_state->>'ticks')::integer;
shift=least(old,ticks);
perform public.strategy_step(p_campaign,p_id,'clock',clock_id,(-least(shift,3))::text,(strategy->>'day')::integer,reason,'Downtime '||p_episode||' '||p_sheet);
if shift>3 then
 select body into strategy from public.gm_records where campaign_id=p_campaign and id='strategy-state';
 perform public.strategy_step(p_campaign,gen_random_uuid(),'clock',clock_id,(-(shift-3))::text,(strategy->>'day')::integer,reason,'Downtime '||p_episode||' '||p_sheet);
end if;
select body into strategy from public.gm_records where campaign_id=p_campaign and id='strategy-state';
result=result||jsonb_build_object('clock',clock_id,'before',old,'after',(strategy->'clocks'->clock_id->>'ticks')::integer,'reduction',shift,'favors_owed',coalesce(b->'abilities','[]'::jsonb) ? 'Favors Owed');
when 'side_job' then
if not (coalesce(b->'abilities','[]'::jsonb) ? 'Side Job') then raise exception 'Side Job ability required'; end if;
if coalesce((b->>'cred')::integer,0)>=4 then raise exception 'Personal Cred full; allocate existing Cred first'; end if;
b=jsonb_set(b,'{cred}',to_jsonb(coalesce((b->>'cred')::integer,0)+1));
result=result||jsonb_build_object('cred_earned',1);
when 'repair' then
perform public.crew_change(p_campaign,p_id,'repair',p_target,1,'Downtime '||p_episode||' '||p_sheet);
result=result||jsonb_build_object('system',p_target,'crew_cred_cost',1);
else raise exception 'Unsupported activity';
end case;
update public.character_sheets set body=b where campaign_id=p_campaign and id=p_sheet;
insert into public.downtime_events(campaign_id,episode,id,sheet_id,activity,target,roll,critical,paid,result) values(p_campaign,p_episode,p_id,p_sheet,p_activity,p_target,p_roll,p_critical,p_paid,result);
return result;
end $function$
;

