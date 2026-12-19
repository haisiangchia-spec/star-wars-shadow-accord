-- Shared two-activity downtime pool across normal actions and ventures.
ALTER TABLE public.venture_attempts ADD COLUMN IF NOT EXISTS paid boolean NOT NULL DEFAULT false;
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
end $function$;
CREATE OR REPLACE FUNCTION shadow_private.venture_attempt_step(p_campaign uuid, p_scene text, p_venture text, p_sheet text, p_op text, p_pool integer DEFAULT NULL::integer, p_value integer DEFAULT NULL::integer, p_critical boolean DEFAULT false, p_source text DEFAULT 'physical'::text, p_outcome text DEFAULT ''::text)
 RETURNS venture_attempts
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r public.venture_attempts%rowtype; offer public.venture_offers%rowtype; b jsonb; gm boolean; delta integer; tier integer; result jsonb; shift int; ep text; used int; paid_request boolean;
begin
 gm=shadow_private.venture_is_gm(p_campaign);
 if not gm and (p_op not in ('request','request_paid') or not exists(select 1 from public.memberships m join public.character_sheets s on s.campaign_id=m.campaign_id and s.owner_id=m.user_id where m.campaign_id=p_campaign and m.user_id=auth.uid() and m.role='player' and s.id=p_sheet)) then raise exception 'Not eligible';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 select * into offer from public.venture_offers where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture;
 if not found or p_sheet is null or offer.audience not in ('all',p_sheet) then raise exception 'Venture unavailable';end if;
 select * into r from public.venture_attempts where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture and sheet_id=p_sheet for update;
 if p_op in ('request','request_paid') then
  if found then return r;end if;
  if not coalesce((offer.body->>'clock_active')::boolean,true) or not coalesce((offer.body->>'clock_published')::boolean,true) or coalesce((offer.body->>'clock_completed')::boolean,false) then raise exception 'Venture unavailable';end if;
  select episode into ep from public.venture_cycles where campaign_id=p_campaign and scene=p_scene and active;
  if not found or exists(select 1 from public.downtime_intervals where campaign_id=p_campaign and episode=ep and status='closed') then raise exception 'Venture activation has ended';end if;
  select count(*) into used from public.downtime_events e where e.campaign_id=p_campaign and e.episode=ep and e.sheet_id=p_sheet and not e.paid and not coalesce((e.result->>'restricted')::boolean,false);
  used:=used+(select count(*) from public.venture_attempts va join public.venture_cycles vc on vc.campaign_id=va.campaign_id and vc.scene=va.scene where va.campaign_id=p_campaign and vc.episode=ep and va.sheet_id=p_sheet and not va.paid);
  paid_request:=p_op='request_paid';
  if not paid_request and used>=2 then raise exception 'Free downtime activities exhausted';end if;
  if paid_request then
   if used<2 then raise exception 'Use your free downtime activities first';end if;
   select body into b from public.character_sheets where campaign_id=p_campaign and id=p_sheet for update;
   if not found or coalesce((b->>'cred')::integer,0)<1 then raise exception 'Insufficient personal Cred';end if;
   b:=jsonb_set(b,'{cred}',to_jsonb((b->>'cred')::integer-1));
   update public.character_sheets set body=b where campaign_id=p_campaign and id=p_sheet;
  end if;
  insert into public.venture_attempts(campaign_id,scene,venture_id,sheet_id,paid) values(p_campaign,p_scene,p_venture,p_sheet,paid_request) returning * into r;return r;
 end if;
 if r.id is null then raise exception 'Request this venture first';end if;
 if r.status<>'resolved' and not exists(select 1 from public.venture_cycles where campaign_id=p_campaign and scene=p_scene and active) then raise exception 'Downtime has ended';end if;
 if p_op='commit' then
  if r.status<>'requested' then return r;end if;
  if p_pool is null or p_pool not between 0 and 12 then raise exception 'Invalid dice pool';end if;
  update public.venture_attempts set status='committed',pool=p_pool where campaign_id=p_campaign and id=r.id returning * into r;
 elsif p_op='roll' then
  if r.status<>'committed' then return r;end if;
  if p_value is null or p_value not between 1 and 6 or (p_critical and (r.pool<2 or p_value<>6)) or p_source not in ('physical','digital') then raise exception 'Invalid roll';end if;
  update public.venture_attempts set status='rolled',value=p_value,critical=p_critical,source=p_source where campaign_id=p_campaign and id=r.id returning * into r;
 elsif p_op='resolve' then
  if r.status='resolved' then return r;end if;
  if r.status<>'rolled' then raise exception 'Record roll first';end if;
  if r.value<6 and trim(coalesce(p_outcome,''))='' then raise exception 'Record complication or explicit waiver';end if;
  if coalesce((offer.body->>'clock_completed')::boolean,false) then delta=0; p_outcome=concat_ws(' · ',nullif(p_outcome,''),'Already completed by another contributor');
  else
   shift=case when offer.body->>'clock_scope'='campaign' then case when r.critical then 5 when r.value=6 then 3 when r.value>=4 then 2 else 1 end else case when r.value=6 then 4 when r.value>=4 then 2 else 1 end end;
   result=shadow_private.venture_apply_clock(p_campaign,p_scene,p_venture,p_sheet,shift,p_scene||' · downtime',concat_ws(' — ',case when r.critical then 'Critical' else 'Roll '||r.value end,nullif(p_outcome,'')));
   delta=coalesce((result->>'paid')::int,0);
  end if;
  update public.venture_attempts set status='resolved',net_cred=delta,outcome=left(coalesce(p_outcome,''),4000) where campaign_id=p_campaign and id=r.id returning * into r;
 else raise exception 'Unknown venture operation';end if;
 return r;
end $function$;

CREATE OR REPLACE FUNCTION shadow_private.downtime_allowances(p_campaign uuid,p_episode text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE uid uuid:=auth.uid(); gm boolean;
BEGIN
 IF uid IS NULL OR NOT EXISTS(SELECT 1 FROM public.memberships m WHERE m.campaign_id=p_campaign AND m.user_id=uid) THEN RAISE EXCEPTION 'Campaign membership required'; END IF;
 gm:=shadow_private.venture_is_gm(p_campaign);
 RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('sheet_id',s.id,'used',x.used,'remaining',greatest(0,2-x.used),'paid',x.paid,'cred',coalesce((s.body->>'cred')::int,0)) ORDER BY s.id)
 FROM public.character_sheets s CROSS JOIN LATERAL (
  SELECT
   (SELECT count(*) FROM public.downtime_events e WHERE e.campaign_id=p_campaign AND e.episode=p_episode AND e.sheet_id=s.id AND NOT e.paid AND NOT coalesce((e.result->>'restricted')::boolean,false))+
   (SELECT count(*) FROM public.venture_attempts va JOIN public.venture_cycles vc ON vc.campaign_id=va.campaign_id AND vc.scene=va.scene WHERE va.campaign_id=p_campaign AND vc.episode=p_episode AND va.sheet_id=s.id AND NOT va.paid) AS used,
   (SELECT count(*) FROM public.downtime_events e WHERE e.campaign_id=p_campaign AND e.episode=p_episode AND e.sheet_id=s.id AND e.paid)+
   (SELECT count(*) FROM public.venture_attempts va JOIN public.venture_cycles vc ON vc.campaign_id=va.campaign_id AND vc.scene=va.scene WHERE va.campaign_id=p_campaign AND vc.episode=p_episode AND va.sheet_id=s.id AND va.paid) AS paid
 ) x WHERE s.campaign_id=p_campaign AND (gm OR s.owner_id=uid)),'[]'::jsonb);
END $function$;
REVOKE ALL ON FUNCTION shadow_private.downtime_allowances(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION shadow_private.downtime_allowances(uuid,text) TO authenticated;
CREATE OR REPLACE FUNCTION public.downtime_allowances(p_campaign uuid,p_episode text)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $function$ SELECT shadow_private.downtime_allowances(p_campaign,p_episode) $function$;
REVOKE ALL ON FUNCTION public.downtime_allowances(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.downtime_allowances(uuid,text) TO authenticated;
CREATE INDEX IF NOT EXISTS venture_attempts_by_character_cycle ON public.venture_attempts(campaign_id,scene,sheet_id);
DROP INDEX IF EXISTS public.venture_one_attempt_per_pc_episode;
-- Player-controlled allocation of GM-approved XP and earned advances.
CREATE OR REPLACE FUNCTION shadow_private.player_xp_change(p_campaign uuid,p_sheet text,p_expected bigint,p_op text,p_target text DEFAULT '',p_alloc jsonb DEFAULT '{}'::jsonb)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE uid uuid:=auth.uid(); s public.character_sheets%rowtype; b jsonb; tracks jsonb; a text; n int; total int:=0; remaining int; tr text; dots int; next_revision bigint; event text;
 catalogue jsonb:='{"Mechanic":["Bailing Wire and Mech-Tape","Construct Whisperer","Junkyard Hunter","Hacker","Fixed","Mechanic’s Heart","Overclock","Analyst"],"Muscle":["Wrecking Crew","Backup","Battleborn","Bodyguard","Flesh Wound","Predator","Ready for Anything","Scary"],"Mystic":["Kinetics","Psy-Blade","Center","Way Shield","Warded","Psy-Dancing","Visions","Sundering"],"Pilot":["Keen Eye","Side Job","Exceed Specs","Leaf on the Wind","Hedonist","Commander","Traveler","Punch It!"],"Scoundrel":["Never Tell Me the Odds","I Know a Guy","Tenacious","When the Chips are Down","Devil’s Own Luck","Daredevil","Shoot First","Ask Questions Later"],"Speaker":["Favors Owed","Player","Infiltrator","Subterfuge","Heart to Heart","Old Friends","Disarming","Purpose"],"Stitch":["Physicker","Patch","Welcome Anywhere","Under Pressure","Combat Medic","Moral Compass","Dr. Strange","Book Learning"]}'::jsonb; own jsonb; known jsonb; foreign_count int;
BEGIN
 IF uid IS NULL OR NOT EXISTS(SELECT 1 FROM public.memberships WHERE campaign_id=p_campaign AND user_id=uid AND role='player') THEN RAISE EXCEPTION 'Player membership required'; END IF;
 SELECT * INTO s FROM public.character_sheets WHERE campaign_id=p_campaign AND id=p_sheet AND owner_id=uid AND revision=p_expected AND coalesce(body->>'slot_reserved','false')<>'true' AND coalesce(body->>'creation_reopened','false')<>'true' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Only your own confirmed character can advance, or the sheet has changed. Refresh and retry.'; END IF;
 b:=s.body; tracks:=coalesce(b->'xp_tracks','{}'::jsonb);
 IF p_op='allocate' THEN
  IF p_alloc IS NULL OR jsonb_typeof(p_alloc)<>'object' THEN RAISE EXCEPTION 'Invalid XP allocation';END IF;
  remaining:=coalesce((b->>'xp_unallocated')::int,0);
  FOR a IN SELECT jsonb_object_keys(p_alloc) LOOP
   IF a NOT IN ('Insight','Prowess','Resolve','Playbook') OR jsonb_typeof(p_alloc->a)<>'number' OR (p_alloc->>a)!~'^[0-9]{1,4}$' THEN RAISE EXCEPTION 'Invalid XP track or amount';END IF;
   n:=(p_alloc->>a)::int;total:=total+n;
   tracks:=jsonb_set(tracks,ARRAY[a],to_jsonb(coalesce((tracks->>a)::int,0)+n));
  END LOOP;
  IF total<1 OR total>remaining THEN RAISE EXCEPTION 'Not enough unallocated XP';END IF;
  b:=jsonb_set(b,'{xp_unallocated}',to_jsonb(remaining-total));
  event:='Allocated '||total||' session XP: '||p_alloc::text;
 ELSIF p_op='advance_action' THEN
  tr:=CASE WHEN p_target IN ('Doctor','Hack','Rig','Study') THEN 'Insight' WHEN p_target IN ('Helm','Scramble','Scrap','Skulk') THEN 'Prowess' WHEN p_target IN ('Attune','Command','Consort','Sway') THEN 'Resolve' END;
  IF tr IS NULL OR coalesce((tracks->>tr)::int,0)<6 THEN RAISE EXCEPTION 'Insufficient attribute XP';END IF;
  dots:=coalesce((b->'actions'->>p_target)::int,0);
  IF dots>=3 THEN RAISE EXCEPTION 'Action rating already at maximum';END IF;
  b:=jsonb_set(b,'{actions}',coalesce(b->'actions','{}'::jsonb));
  b:=jsonb_set(b,ARRAY['actions',p_target],to_jsonb(dots+1));tracks:=jsonb_set(tracks,ARRAY[tr],to_jsonb((tracks->>tr)::int-6));event:='Advanced '||p_target||' to '||(dots+1);
 ELSIF p_op='advance_ability' THEN
  IF coalesce((tracks->>'Playbook')::int,0)<8 THEN RAISE EXCEPTION 'Insufficient Playbook XP';END IF;
  own:=catalogue->(b->>'playbook');known:=coalesce(b->'abilities','[]'::jsonb);
  IF own IS NULL OR known ? p_target OR NOT EXISTS(SELECT 1 FROM jsonb_each(catalogue) e WHERE e.value ? p_target) THEN RAISE EXCEPTION 'Invalid or already learned special ability';END IF;
  IF NOT own ? p_target THEN
   SELECT count(*) INTO foreign_count FROM jsonb_array_elements_text(known) x(name) WHERE NOT own ? x.name AND EXISTS(SELECT 1 FROM jsonb_each(catalogue) e WHERE e.value ? x.name);
   IF foreign_count>=3 THEN RAISE EXCEPTION 'Veteran selections exhausted; ask the GM';END IF;
  END IF;
  b:=jsonb_set(b,'{abilities}',known||jsonb_build_array(p_target));tracks:=jsonb_set(tracks,'{Playbook}',to_jsonb((tracks->>'Playbook')::int-8));event:='Learned '||p_target;
 ELSE RAISE EXCEPTION 'Unknown XP operation';END IF;
 b:=jsonb_set(b,'{xp_tracks}',tracks);
 b:=jsonb_set(b,'{character_history}',coalesce(b->'character_history','[]'::jsonb)||jsonb_build_array(jsonb_build_object('at',clock_timestamp(),'event',event)));
 UPDATE public.character_sheets SET body=b WHERE campaign_id=p_campaign AND id=p_sheet AND revision=p_expected RETURNING revision INTO next_revision;
 IF NOT FOUND THEN RAISE EXCEPTION 'Sheet changed; refresh and retry';END IF;
 RETURN next_revision;
END $function$;
REVOKE ALL ON FUNCTION shadow_private.player_xp_change(uuid,text,bigint,text,text,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION shadow_private.player_xp_change(uuid,text,bigint,text,text,jsonb) TO authenticated;
CREATE OR REPLACE FUNCTION public.player_xp_change(p_campaign uuid,p_sheet text,p_expected bigint,p_op text,p_target text DEFAULT '',p_alloc jsonb DEFAULT '{}'::jsonb)
RETURNS bigint LANGUAGE sql SET search_path TO '' AS $function$ SELECT shadow_private.player_xp_change(p_campaign,p_sheet,p_expected,p_op,p_target,p_alloc) $function$;
REVOKE ALL ON FUNCTION public.player_xp_change(uuid,text,bigint,text,text,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.player_xp_change(uuid,text,bigint,text,text,jsonb) TO authenticated;
