create or replace function public.faction_turn_step(p_campaign uuid,p_id uuid,p_turn text,p_op text,p_day integer,p_faction text default '',p_clock text default '',p_pool integer default 0,p_value integer default 0,p_critical boolean default false,p_reason text default '',p_source text default '',p_event text default '',p_direction integer default 1) returns jsonb language plpgsql security invoker set search_path='' as $$
declare b jsonb; pk jsonb; st jsonb; r jsonb; f jsonb; ev jsonb; n integer; ticks integer; actual integer; beforeticks integer; afterticks integer; actions jsonb; allowed text[]; turnkey text; activekey text; a jsonb;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
if p_id is null or trim(coalesce(p_turn,''))='' or length(p_turn)>80 or p_day is null or p_day<0 or trim(coalesce(p_reason,''))='' or trim(coalesce(p_source,''))='' then raise exception 'Turn, day, reason and source required';end if;
perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
select body into r from public.gm_records where campaign_id=p_campaign and id='faction-turn-event:'||p_id::text;if found then return r;end if;
select body into pk from public.gm_records where campaign_id=p_campaign and id='pack';
select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';
if st is null or p_day<(st->>'day')::integer then raise exception 'Invalid campaign chronology';end if;
turnkey='faction-turn:'||trim(p_turn);
select body into b from public.gm_records where campaign_id=p_campaign and id=turnkey;
if p_op='open' then
if b is not null then raise exception 'Turn already exists';end if;
if exists(select 1 from public.gm_records where campaign_id=p_campaign and id like 'faction-turn:%' and body->>'status'='open') then raise exception 'Close existing turn first';end if;
if exists(select 1 from public.gm_records where campaign_id=p_campaign and id like 'faction-turn:%' and (body->>'day')::integer=p_day) then raise exception 'A turn already exists for this campaign day';end if;
b=jsonb_build_object('turn',trim(p_turn),'day',p_day,'status','open','reason',p_reason,'source',p_source,'actions','[]'::jsonb,'events','[]'::jsonb);
insert into public.gm_records(campaign_id,id,body) values(p_campaign,turnkey,b);
elsif p_op in ('action','event','close') then
if b is null or b->>'status'<>'open' then raise exception 'Open turn required';end if;
if p_day<>(b->>'day')::integer then raise exception 'Use the open turn day';end if;
actions=b->'actions';n=jsonb_array_length(actions);
if p_op='action' then
if n>=4 then raise exception 'Four actions maximum per turn';end if;
select v into f from jsonb_array_elements(pk->'organizations') v where v->>'id'=p_faction;
if f is null then raise exception 'Unknown faction';end if;
if p_pool is null or p_pool not between 0 and 12 or p_value is null or p_value not between 1 and 6 or p_critical is null or (p_critical and (p_pool<2 or p_value<>6)) or p_direction is null or p_direction not in (-1,1) then raise exception 'Invalid physical fortune result';end if;
allowed=case p_faction when 'F01' then array['FC01','FC02','FC07','FC09','FC10','FC13'] when 'F02' then array['FC03','FC06','FC11','FC14'] when 'F03' then array['FC01','FC07','FC09','FC12'] when 'F04' then array['FC01','FC04','FC06','FC08','FC12'] when 'F05' then array['FC01','FC03','FC06'] when 'F06' then array['FC02','FC03','FC07','FC10','FC11'] when 'F07' then array['FC06','FC08'] else array[]::text[] end;
if p_clock is null or not (p_clock=any(allowed)) then raise exception 'Clock not available for this faction';end if;
-- Evidence credit remains a separate evidence workflow.
ticks=case when p_critical then 5 when p_value=6 then 3 when p_value>=4 then 2 else 1 end;
beforeticks=(st->'clocks'->p_clock->>'ticks')::integer;
if beforeticks is null then raise exception 'Unknown clock';end if;
if not (st->'clocks'->p_clock->>'active')::boolean then perform public.strategy_step(p_campaign,gen_random_uuid(),'clock',p_clock,'activate',p_day,p_reason,p_source);end if;
-- Apply signed progress in supported increments, including -5 as -3 and -2.
if p_direction=-1 and ticks=5 then
perform public.strategy_step(p_campaign,gen_random_uuid(),'clock',p_clock,'-3',p_day,p_reason,p_source);
perform public.strategy_step(p_campaign,gen_random_uuid(),'clock',p_clock,'-2',p_day,p_reason,p_source);
else perform public.strategy_step(p_campaign,gen_random_uuid(),'clock',p_clock,(ticks*p_direction)::text,p_day,p_reason,p_source);end if;
select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';
afterticks=(st->'clocks'->p_clock->>'ticks')::integer;actual=afterticks-beforeticks;
a=jsonb_build_object('id',p_id,'faction',p_faction,'clock',p_clock,'pool',p_pool,'value',p_value,'critical',p_critical,'direction',p_direction,'rolled_progress',ticks,'actual_change',actual,'before',beforeticks,'after',afterticks,'reason',p_reason,'source',p_source);
b=jsonb_set(b,'{actions}',actions||jsonb_build_array(a));
elsif p_op='event' then
select v into ev from jsonb_array_elements(pk->'factionEvents') v where v->>'id'=p_event;
if ev is null then raise exception 'Unknown faction event';end if;
if exists(select 1 from public.gm_records where campaign_id=p_campaign and id='faction-event-fired:'||p_event) then raise exception 'Event already recorded';end if;
if (p_event='FE01' and (st->'clocks'->'FC02'->>'ticks')::integer<2) or (p_event='FE05' and (st->'clocks'->'FC02'->>'ticks')::integer<8) or (p_event='FE06' and (st->'clocks'->'FC10'->>'ticks')::integer<6) or (p_event='FE11' and (st->'clocks'->'FC03'->>'ticks')::integer<8) then raise exception 'Event clock threshold not met';end if;
a=jsonb_build_object('id',p_event,'faction',ev->>'faction','day',p_day,'reason',p_reason,'source',p_source,'status','recorded');
if p_event='FE12' then perform public.strategy_step(p_campaign,gen_random_uuid(),'clock','FC14','activate',p_day,p_reason,p_source);end if;
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'faction-event-fired:'||p_event,a);
b=jsonb_set(b,'{events}',(b->'events')||jsonb_build_array(a));
else
if n<2 then raise exception 'At least two faction actions required';end if;
b=jsonb_set(b,'{status}','"closed"');b=jsonb_set(b,'{closure}',jsonb_build_object('reason',p_reason,'source',p_source));
end if;
update public.gm_records set body=b where campaign_id=p_campaign and id=turnkey;
else raise exception 'Unknown turn operation';end if;
r=jsonb_build_object('operation',p_op,'turn',b,'action',a);
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'faction-turn-event:'||p_id::text,r);
return r;
end $$;
revoke all on function public.faction_turn_step(uuid,uuid,text,text,integer,text,text,integer,integer,boolean,text,text,text,integer) from public,anon,authenticated;
grant execute on function public.faction_turn_step(uuid,uuid,text,text,integer,text,text,integer,integer,boolean,text,text,text,integer) to authenticated;