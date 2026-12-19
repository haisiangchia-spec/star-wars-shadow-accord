-- Consolidate character XP into one balance. Keep crew XP separate.
-- This trigger also normalizes old imports and cached clients, without losing earned XP.
CREATE OR REPLACE FUNCTION shadow_private.normalize_character_xp()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path TO '' AS $function$
DECLARE pool bigint;
BEGIN
 pool:=coalesce((NEW.body->>'xp_unallocated')::bigint,0)+coalesce((NEW.body->>'xp')::bigint,0);
 IF jsonb_typeof(NEW.body->'xp_tracks')='object' THEN
  SELECT pool+coalesce(sum(value::bigint),0) INTO pool FROM jsonb_each_text(NEW.body->'xp_tracks');
 END IF;
 IF pool<0 OR pool>2147483647 THEN RAISE EXCEPTION 'Invalid character XP balance'; END IF;
 NEW.body:=jsonb_set(NEW.body-'xp_tracks'-'xp','{xp_unallocated}',to_jsonb(pool));
 RETURN NEW;
END $function$;
REVOKE ALL ON FUNCTION shadow_private.normalize_character_xp() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS normalize_character_xp ON public.character_sheets;
CREATE TRIGGER normalize_character_xp BEFORE INSERT OR UPDATE OF body ON public.character_sheets
FOR EACH ROW EXECUTE FUNCTION shadow_private.normalize_character_xp();
UPDATE public.character_sheets SET body=body WHERE body ? 'xp_tracks' OR body ? 'xp' OR NOT body ? 'xp_unallocated';

CREATE OR REPLACE FUNCTION public.character_change(p_campaign uuid, p_sheet text, p_id uuid, p_op text, p_target text DEFAULT ''::text, p_amount integer DEFAULT 1)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b jsonb; h jsonb; item jsonb; lvl integer; tr text; n integer; cap integer; prior jsonb; a text;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
select body into b from public.character_sheets where campaign_id=p_campaign and id=p_sheet for update;
if not found then raise exception 'Character missing'; end if;
select body into prior from public.gm_records where campaign_id=p_campaign and id='char-event:'||p_id::text;
if found then return prior->'result'; end if;
if p_op in ('harm','heal') then
if exists(select 1 from jsonb_array_elements(coalesce(b->'harm','[]')) x where jsonb_typeof(x)<>'object' or not (x ? 'level') or not (x ? 'name')) then raise exception 'Convert legacy harm entries before continuing'; end if;
end if;
case p_op
when 'harm' then
if p_amount not between 1 and 3 or length(trim(p_target)) not between 1 and 120 then raise exception 'Invalid harm'; end if;
h=coalesce(b->'harm','[]'); lvl=p_amount;
loop
cap=case when lvl=3 then 1 else 2 end;
select count(*) into n from jsonb_array_elements(h) x where (x->>'level')::integer=lvl;
exit when n<cap; lvl=lvl+1; if lvl>3 then raise exception 'Fatal harm threshold: GM must resolve'; end if;
end loop;
b=jsonb_set(b,'{harm}',h||jsonb_build_array(jsonb_build_object('level',lvl,'name',trim(p_target))));
when 'heal' then
n=coalesce((b->>'healing')::integer,0);
if n<6 then raise exception 'Healing clock not complete (6 ticks)'; end if;
h='[]'; for item in select value from jsonb_array_elements(coalesce(b->'harm','[]')) loop
lvl=(item->>'level')::integer-1; if lvl>0 then h=h||jsonb_build_array(jsonb_set(item,'{level}',to_jsonb(lvl))); end if;
end loop;
b=jsonb_set(jsonb_set(b,'{harm}',h),'{healing}',to_jsonb(n-6));
when 'trauma' then
n=coalesce((b->>'trauma')::integer,0);
if n>=4 or length(trim(p_target)) not between 1 and 100 then raise exception 'Invalid trauma'; end if;
b=b||jsonb_build_object('stress',0,'trauma',n+1,'trauma_conditions',coalesce(b->'trauma_conditions','[]')||jsonb_build_array(trim(p_target)),'retirement_required',n+1>=4);
when 'award_xp','advance_action','advance_ability' then
n=coalesce((b->>'xp_unallocated')::integer,0);
if p_op='award_xp' then
 if p_amount not between 1 and 8 then raise exception 'Invalid XP award'; end if; n=n+p_amount;
elsif p_op='advance_action' then
 if p_target not in ('Doctor','Hack','Rig','Study','Helm','Scramble','Scrap','Skulk','Attune','Command','Consort','Sway') or p_target is null then raise exception 'Invalid action'; end if;
 if n<6 then raise exception 'Insufficient XP'; end if;
 a=p_target; cap=coalesce((b->'actions'->>a)::integer,0);
 if cap>=3 then raise exception 'Action cap reached; mastery not yet supported'; end if;
 b=jsonb_set(b,'{actions}',coalesce(b->'actions','{}'::jsonb));
 b=jsonb_set(b,array['actions',a],to_jsonb(cap+1)); n=n-6;
else
 if n<8 then raise exception 'Insufficient XP'; end if;
 if length(trim(p_target)) not between 1 and 100 or coalesce(b->'abilities','[]') ? trim(p_target) then raise exception 'Invalid or duplicate ability'; end if;
 b=jsonb_set(b,'{abilities}',coalesce(b->'abilities','[]')||jsonb_build_array(trim(p_target))); n=n-8;
end if;
b=jsonb_set(b,'{xp_unallocated}',to_jsonb(n));
else raise exception 'Unknown operation';
end case;
update public.character_sheets set body=b where campaign_id=p_campaign and id=p_sheet;
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'char-event:'||p_id::text,jsonb_build_object('sheet',p_sheet,'operation',p_op,'target',p_target,'result',b));
return b;
end $function$;

CREATE OR REPLACE FUNCTION public.resolve_action_bookkeeping(p_campaign uuid, p_roll uuid, p_gambit boolean DEFAULT false, p_push boolean DEFAULT false, p_assistant text DEFAULT NULL::text, p_award_gambit boolean DEFAULT false, p_award_xp boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare r public.roll_requests%rowtype; b jsonb; a jsonb; track text; delta integer; st integer; ast integer; result jsonb; g integer;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
select * into r from public.roll_requests where campaign_id=p_campaign and id=p_roll for update;
if not found or r.kind<>'action' then raise exception 'Action roll required'; end if;
select body into result from public.gm_records where campaign_id=p_campaign and id='action-event:'||p_roll::text;
if found then return result; end if;
if r.status<>'pending' then raise exception 'Roll not pending'; end if;
if p_gambit and p_award_gambit then raise exception 'Gambit-funded roll cannot generate gambit'; end if;
if p_award_gambit and (r.position<>'Risky' or r.value<>6) then raise exception 'Gambit requires risky six or critical'; end if;
if p_assistant=r.sheet_id then raise exception 'Cannot assist own action'; end if;
track=case when r.action in ('Doctor','Hack','Rig','Study') then 'Insight' when r.action in ('Helm','Scramble','Scrap','Skulk') then 'Prowess' when r.action in ('Attune','Command','Consort','Sway') then 'Resolve' else null end;
if track is null then raise exception 'Invalid action'; end if;
perform 1 from public.character_sheets where campaign_id=p_campaign and id in (r.sheet_id,p_assistant) order by id for update;
select body into b from public.character_sheets where campaign_id=p_campaign and id=r.sheet_id;
if p_assistant is not null then
select body into a from public.character_sheets where campaign_id=p_campaign and id=p_assistant;
if not found then raise exception 'Assistant missing'; end if;
ast=coalesce((a->>'stress')::integer,0)+1;
if ast>=9 then raise exception 'Assistant trauma threshold: resolve manually'; end if;
end if;
st=coalesce((b->>'stress')::integer,0)+case when p_push then 2 else 0 end;
if st>=9 then raise exception 'Actor trauma threshold: resolve manually'; end if;
delta=case when p_gambit then -1 when p_award_gambit then 1 else 0 end;
if delta<>0 then
perform public.crew_change(p_campaign,p_roll,'gambit','',delta,'Action roll '||r.action);
end if;
b=jsonb_set(b,'{stress}',to_jsonb(st));
if p_award_xp and r.position='Desperate' then
b=jsonb_set(b,'{xp_unallocated}',to_jsonb(coalesce((b->>'xp_unallocated')::integer,0)+1));
end if;
update public.character_sheets set body=b where campaign_id=p_campaign and id=r.sheet_id;
if p_assistant is not null then update public.character_sheets set body=jsonb_set(a,'{stress}',to_jsonb(ast)) where campaign_id=p_campaign and id=p_assistant; end if;
result=jsonb_build_object('roll',p_roll,'action',r.action,'push_stress',case when p_push then 2 else 0 end,'assistant',p_assistant,'assist_stress',case when p_assistant is not null then 1 else 0 end,'gambit_delta',delta,'xp_pool','unallocated','xp_awarded',case when p_award_xp and r.position='Desperate' then 1 else 0 end);
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'action-event:'||p_roll::text,result);
update public.roll_requests set status='resolved' where campaign_id=p_campaign and id=p_roll;
return result;
end $function$;

CREATE OR REPLACE FUNCTION public.resolve_downtime(p_campaign uuid, p_episode text, p_id uuid, p_sheet text, p_activity text, p_target text DEFAULT ''::text, p_roll integer DEFAULT NULL::integer, p_critical boolean DEFAULT false, p_paid boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b jsonb; n integer; cost integer; result jsonb; ticks integer; old integer; key text; st text; restricted boolean:=false; strategy jsonb; clock_state jsonb; clock_id text; reason text; shift integer;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
select status into st from public.downtime_intervals where campaign_id=p_campaign and episode=p_episode for update;
if not found then raise exception 'Interval not found'; end if;
select e.result into result from public.downtime_events e where campaign_id=p_campaign and id=p_id;
if found then return result; end if;
if st<>'open' then raise exception 'Interval closed'; end if;
-- Serialize free-activity reservations with venture requests; interval row is locked first.
perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
if p_activity='lay_low' then perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0)); end if;
select body into b from public.character_sheets where campaign_id=p_campaign and id=p_sheet for update;
if not found then raise exception 'Character missing'; end if;
select count(*) into n from public.downtime_events where campaign_id=p_campaign and episode=p_episode and sheet_id=p_sheet and not paid and not coalesce((downtime_events.result->>'restricted')::boolean,false);
n:=n+(select count(*) from public.venture_attempts va join public.venture_cycles vc on vc.campaign_id=va.campaign_id and vc.scene=va.scene where va.campaign_id=p_campaign and vc.episode=p_episode and va.sheet_id=p_sheet and not va.paid);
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
if exists(select 1 from public.downtime_events where campaign_id=p_campaign and episode=p_episode and sheet_id=p_sheet and activity='train') then raise exception 'Training already completed this interval'; end if;
old=coalesce((b->>'xp_unallocated')::integer,0);
b=jsonb_set(b,'{xp_unallocated}',to_jsonb(old+2));
result=result||jsonb_build_object('xp_awarded',2,'xp_unallocated',old+2);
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
end $function$;

CREATE OR REPLACE FUNCTION shadow_private.player_xp_change(p_campaign uuid, p_sheet text, p_expected bigint, p_op text, p_target text DEFAULT ''::text, p_alloc jsonb DEFAULT '{}'::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE uid uuid:=auth.uid(); s public.character_sheets%rowtype; b jsonb; remaining int; tr text; dots int; next_revision bigint; event text;
 catalogue jsonb:='{"Mechanic":["Bailing Wire and Mech-Tape","Construct Whisperer","Junkyard Hunter","Hacker","Fixed","Mechanic’s Heart","Overclock","Analyst"],"Muscle":["Wrecking Crew","Backup","Battleborn","Bodyguard","Flesh Wound","Predator","Ready for Anything","Scary"],"Mystic":["Kinetics","Psy-Blade","Center","Way Shield","Warded","Psy-Dancing","Visions","Sundering"],"Pilot":["Keen Eye","Side Job","Exceed Specs","Leaf on the Wind","Hedonist","Commander","Traveler","Punch It!"],"Scoundrel":["Never Tell Me the Odds","I Know a Guy","Tenacious","When the Chips are Down","Devil’s Own Luck","Daredevil","Shoot First","Ask Questions Later"],"Speaker":["Favors Owed","Player","Infiltrator","Subterfuge","Heart to Heart","Old Friends","Disarming","Purpose"],"Stitch":["Physicker","Patch","Welcome Anywhere","Under Pressure","Combat Medic","Moral Compass","Dr. Strange","Book Learning"]}'::jsonb; own jsonb; known jsonb; foreign_count int;
BEGIN
 IF uid IS NULL OR NOT EXISTS(SELECT 1 FROM public.memberships WHERE campaign_id=p_campaign AND user_id=uid AND role='player') THEN RAISE EXCEPTION 'Player membership required'; END IF;
 SELECT * INTO s FROM public.character_sheets WHERE campaign_id=p_campaign AND id=p_sheet AND owner_id=uid AND revision=p_expected AND coalesce(body->>'slot_reserved','false')<>'true' AND coalesce(body->>'creation_reopened','false')<>'true' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Only your own confirmed character can advance, or the sheet has changed. Refresh and retry.'; END IF;
 b:=s.body; remaining:=coalesce((b->>'xp_unallocated')::int,0);
 IF p_op='advance_action' THEN
  tr:=CASE WHEN p_target IN ('Doctor','Hack','Rig','Study') THEN 'Insight' WHEN p_target IN ('Helm','Scramble','Scrap','Skulk') THEN 'Prowess' WHEN p_target IN ('Attune','Command','Consort','Sway') THEN 'Resolve' END;
  IF tr IS NULL THEN RAISE EXCEPTION 'Invalid action';END IF;
  IF remaining<6 THEN RAISE EXCEPTION 'Insufficient XP';END IF;
  dots:=coalesce((b->'actions'->>p_target)::int,0);
  IF dots>=3 THEN RAISE EXCEPTION 'Action rating already at maximum';END IF;
  b:=jsonb_set(b,'{actions}',coalesce(b->'actions','{}'::jsonb));
  b:=jsonb_set(b,ARRAY['actions',p_target],to_jsonb(dots+1));remaining:=remaining-6;event:='Advanced '||p_target||' to '||(dots+1);
 ELSIF p_op='advance_ability' THEN
  IF remaining<8 THEN RAISE EXCEPTION 'Insufficient XP';END IF;
  own:=catalogue->(b->>'playbook');known:=coalesce(b->'abilities','[]'::jsonb);
  IF own IS NULL OR known ? p_target OR NOT EXISTS(SELECT 1 FROM jsonb_each(catalogue) e WHERE e.value ? p_target) THEN RAISE EXCEPTION 'Invalid or already learned special ability';END IF;
  IF NOT own ? p_target THEN
   SELECT count(*) INTO foreign_count FROM jsonb_array_elements_text(known) x(name) WHERE NOT own ? x.name AND EXISTS(SELECT 1 FROM jsonb_each(catalogue) e WHERE e.value ? x.name);
   IF foreign_count>=3 THEN RAISE EXCEPTION 'Veteran selections exhausted; ask the GM';END IF;
  END IF;
  b:=jsonb_set(b,'{abilities}',known||jsonb_build_array(p_target));remaining:=remaining-8;event:='Learned '||p_target;
 ELSE RAISE EXCEPTION 'Unknown XP operation';END IF;
 b:=jsonb_set(b,'{xp_unallocated}',to_jsonb(remaining));
 b:=jsonb_set(b,'{character_history}',coalesce(b->'character_history','[]'::jsonb)||jsonb_build_array(jsonb_build_object('at',clock_timestamp(),'event',event)));
 UPDATE public.character_sheets SET body=b WHERE campaign_id=p_campaign AND id=p_sheet AND revision=p_expected RETURNING revision INTO next_revision;
 IF NOT FOUND THEN RAISE EXCEPTION 'Sheet changed; refresh and retry';END IF;
 RETURN next_revision;
END $function$;

