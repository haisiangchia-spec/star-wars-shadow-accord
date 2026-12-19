-- Capture the free-action budget when downtime begins. War is faction status -3.
ALTER TABLE public.downtime_intervals ADD COLUMN free_limit integer NOT NULL DEFAULT 2 CHECK(free_limit IN (1,2));
CREATE OR REPLACE FUNCTION shadow_private.capture_downtime_war()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 NEW.free_limit:=CASE WHEN EXISTS(SELECT 1 FROM public.faction_status f WHERE f.campaign_id=NEW.campaign_id AND f.status=-3) THEN 1 ELSE 2 END;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION shadow_private.capture_downtime_war() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER capture_downtime_war BEFORE INSERT ON public.downtime_intervals FOR EACH ROW EXECUTE FUNCTION shadow_private.capture_downtime_war();
CREATE OR REPLACE FUNCTION shadow_private.downtime_free_limit(p_campaign uuid,p_episode text)
RETURNS integer LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $$
 SELECT coalesce((SELECT free_limit FROM public.downtime_intervals WHERE campaign_id=p_campaign AND episode=p_episode),2)
$$;
REVOKE ALL ON FUNCTION shadow_private.downtime_free_limit(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION shadow_private.downtime_free_limit(uuid,text) TO authenticated;

-- Debt is separate from missed ship upkeep.
ALTER TABLE public.crew_state ADD COLUMN debt integer NOT NULL DEFAULT 0 CHECK(debt BETWEEN 0 AND 8);

CREATE OR REPLACE FUNCTION public.repay_crew_debt(p_campaign uuid,p_id uuid,p_amount int)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE s public.crew_state%rowtype; r jsonb;
BEGIN
 IF NOT shadow_private.venture_is_gm(p_campaign) THEN RAISE EXCEPTION 'GM required';END IF;
 IF p_amount NOT BETWEEN 1 AND 8 THEN RAISE EXCEPTION 'Invalid debt repayment';END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 SELECT body INTO r FROM public.gm_records WHERE campaign_id=p_campaign AND id='debt-repayment:'||p_id;
 IF FOUND THEN RETURN r;END IF;
 SELECT * INTO s FROM public.crew_state WHERE campaign_id=p_campaign FOR UPDATE;
 IF s.debt<p_amount OR s.cred<2*p_amount THEN RAISE EXCEPTION 'Insufficient crew Cred or outstanding debt';END IF;
 UPDATE public.crew_state SET debt=debt-p_amount,cred=cred-2*p_amount,revision=revision+1 WHERE campaign_id=p_campaign;
 r:=jsonb_build_object('debt',s.debt-p_amount,'cred',s.cred-2*p_amount,'repaid',p_amount);
 INSERT INTO public.gm_records(campaign_id,id,body) VALUES(p_campaign,'debt-repayment:'||p_id,r);
 INSERT INTO public.crew_events(campaign_id,id,actor,operation,detail) VALUES(p_campaign,p_id,auth.uid(),'debt_repayment','Repaid '||p_amount||' debt for '||2*p_amount||' Cred');
 RETURN r;
END $$;
REVOKE ALL ON FUNCTION public.repay_crew_debt(uuid,uuid,int) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.repay_crew_debt(uuid,uuid,int) TO authenticated;

CREATE OR REPLACE FUNCTION public.return_from_vice(p_campaign uuid,p_id uuid,p_sheet text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE b jsonb; r jsonb;
BEGIN
 IF NOT shadow_private.venture_is_gm(p_campaign) THEN RAISE EXCEPTION 'GM required';END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 SELECT body INTO r FROM public.gm_records WHERE campaign_id=p_campaign AND id='vice-return:'||p_id;
 IF FOUND THEN RETURN r;END IF;
 SELECT body INTO b FROM public.character_sheets WHERE campaign_id=p_campaign AND id=p_sheet FOR UPDATE;
 IF NOT coalesce((b->'vice_lost'->>'active')::boolean,false) THEN RAISE EXCEPTION 'Character is not lost in vice';END IF;
 b:=jsonb_set(b,'{vice_lost}',b->'vice_lost'||jsonb_build_object('active',false,'returned_at',now()));
 b:=jsonb_set(jsonb_set(b,'{harm}','[]'::jsonb),'{healing}','0'::jsonb);
 UPDATE public.character_sheets SET body=b WHERE campaign_id=p_campaign AND id=p_sheet;
 r:=jsonb_build_object('sheet_id',p_sheet,'returned',true,'harm_cleared',true,'returned_at',now());
 INSERT INTO public.gm_records(campaign_id,id,body) VALUES(p_campaign,'vice-return:'||p_id,r);
 RETURN r;
END $$;
REVOKE ALL ON FUNCTION public.return_from_vice(uuid,uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.return_from_vice(uuid,uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION shadow_private.downtime_request(p_campaign uuid,p_episode text,p_id uuid,p_sheet text,p_activity text,p_target text,p_mode text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE q jsonb; old public.downtime_requests%rowtype; b jsonb;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.memberships m JOIN public.character_sheets s ON s.campaign_id=m.campaign_id AND s.id=p_sheet WHERE m.campaign_id=p_campaign AND m.user_id=auth.uid() AND (m.role='gm' OR (m.role='player' AND s.owner_id=m.user_id AND NOT coalesce((s.body->>'slot_reserved')::boolean,false) AND NOT coalesce((s.body->>'creation_reopened')::boolean,false)))) THEN RAISE EXCEPTION 'Only your own confirmed character may request downtime';END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 SELECT * INTO old FROM public.downtime_requests WHERE campaign_id=p_campaign AND id=p_id;
 IF FOUND THEN IF old.sheet_id<>p_sheet THEN RAISE EXCEPTION 'Request conflict';END IF; RETURN to_jsonb(old);END IF;
 IF NOT EXISTS(SELECT 1 FROM public.downtime_intervals WHERE campaign_id=p_campaign AND episode=p_episode AND status='open') THEN RAISE EXCEPTION 'Downtime is not open';END IF;
 SELECT value INTO q FROM jsonb_array_elements(shadow_private.downtime_allowances(p_campaign,p_episode)) WHERE value->>'sheet_id'=p_sheet;
 IF q IS NULL OR p_id IS NULL OR length(coalesce(p_target,''))>500 THEN RAISE EXCEPTION 'Invalid request';END IF;
 SELECT body INTO b FROM public.character_sheets WHERE campaign_id=p_campaign AND id=p_sheet;
 IF coalesce((b->'vice_lost'->>'active')::boolean,false) THEN RAISE EXCEPTION 'Character is lost in vice until the GM confirms their return';END IF;
 IF p_activity='side_job' AND NOT coalesce(b->'abilities' ? 'Side Job',false) THEN RAISE EXCEPTION 'Side Job ability required';END IF;
 IF p_activity='train' AND (EXISTS(SELECT 1 FROM public.downtime_events WHERE campaign_id=p_campaign AND episode=p_episode AND sheet_id=p_sheet AND activity='train') OR EXISTS(SELECT 1 FROM public.downtime_requests WHERE campaign_id=p_campaign AND episode=p_episode AND sheet_id=p_sheet AND activity='train' AND status='pending')) THEN RAISE EXCEPTION 'Training already used or requested';END IF;
 IF p_mode='free' THEN IF (q->>'remaining')::int<1 THEN RAISE EXCEPTION 'Free activities exhausted';END IF;
 ELSIF p_mode='paid' THEN IF (q->>'remaining')::int>0 OR (q->>'cred')::int<1 THEN RAISE EXCEPTION 'Use free activities first or insufficient Cred';END IF;
 ELSIF NOT shadow_private.downtime_extra_available(p_campaign,p_episode,p_sheet,p_activity,p_mode,NULL) THEN RAISE EXCEPTION 'Restricted extra activity unavailable';END IF;
 INSERT INTO public.downtime_requests(campaign_id,episode,id,sheet_id,activity,target,mode) VALUES(p_campaign,p_episode,p_id,p_sheet,p_activity,trim(coalesce(p_target,'')),p_mode) RETURNING * INTO old;
 RETURN to_jsonb(old);
END $function$;
CREATE OR REPLACE FUNCTION shadow_private.downtime_allowances(p_campaign uuid, p_episode text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE uid uuid:=auth.uid(); gm boolean;
BEGIN
 IF uid IS NULL OR NOT EXISTS(SELECT 1 FROM public.memberships m WHERE m.campaign_id=p_campaign AND m.user_id=uid) THEN RAISE EXCEPTION 'Campaign membership required'; END IF;
 gm:=shadow_private.venture_is_gm(p_campaign);
 RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('sheet_id',s.id,'used',x.used,'free_limit',shadow_private.downtime_free_limit(p_campaign,p_episode),'at_war',shadow_private.downtime_free_limit(p_campaign,p_episode)=1,'unavailable',coalesce((s.body->'vice_lost'->>'active')::boolean,false),'remaining',case when coalesce((s.body->'vice_lost'->>'active')::boolean,false) then 0 else greatest(0,shadow_private.downtime_free_limit(p_campaign,p_episode)-x.used) end,'paid',x.paid,'cred',case when coalesce((s.body->'vice_lost'->>'active')::boolean,false) then 0 else greatest(0,coalesce((s.body->>'cred')::int,0)-x.reserved_paid) end,'pending',x.pending,'reserved_paid',x.reserved_paid,'extras',to_jsonb(array_remove(ARRAY[case when shadow_private.downtime_extra_available(p_campaign,p_episode,s.id,'acquire_asset','air',NULL) then 'air' end,case when shadow_private.downtime_extra_available(p_campaign,p_episode,s.id,'repair','bailing',NULL) then 'bailing' end,case when shadow_private.downtime_extra_available(p_campaign,p_episode,s.id,'project','trail',NULL) then 'trail' end],NULL))) ORDER BY s.id)
 FROM public.character_sheets s CROSS JOIN LATERAL (
  SELECT
   (SELECT count(*) FROM public.downtime_events e WHERE e.campaign_id=p_campaign AND e.episode=p_episode AND e.sheet_id=s.id AND NOT e.paid AND NOT coalesce((e.result->>'restricted')::boolean,false))+
   (SELECT count(*) FROM public.venture_attempts va JOIN public.venture_cycles vc ON vc.campaign_id=va.campaign_id AND vc.scene=va.scene WHERE va.campaign_id=p_campaign AND vc.episode=p_episode AND va.sheet_id=s.id AND NOT va.paid)+(SELECT count(*) FROM public.downtime_requests r WHERE r.campaign_id=p_campaign AND r.episode=p_episode AND r.sheet_id=s.id AND r.status='pending' AND r.mode='free') AS used,
   (SELECT count(*) FROM public.downtime_events e WHERE e.campaign_id=p_campaign AND e.episode=p_episode AND e.sheet_id=s.id AND e.paid)+
   (SELECT count(*) FROM public.venture_attempts va JOIN public.venture_cycles vc ON vc.campaign_id=va.campaign_id AND vc.scene=va.scene WHERE va.campaign_id=p_campaign AND vc.episode=p_episode AND va.sheet_id=s.id AND va.paid) AS paid,
   (SELECT count(*) FROM public.downtime_requests r WHERE r.campaign_id=p_campaign AND r.episode=p_episode AND r.sheet_id=s.id AND r.status='pending' AND r.mode='paid') AS reserved_paid,
   (SELECT count(*) FROM public.downtime_requests r WHERE r.campaign_id=p_campaign AND r.episode=p_episode AND r.sheet_id=s.id AND r.status='pending') AS pending
 ) x WHERE s.campaign_id=p_campaign AND (gm OR s.owner_id=uid)),'[]'::jsonb);
END $function$;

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
  if not found or not exists(select 1 from public.downtime_intervals where campaign_id=p_campaign and episode=ep and status='open') then raise exception 'Venture activation has ended';end if;
  select count(*) into used from public.downtime_events e where e.campaign_id=p_campaign and e.episode=ep and e.sheet_id=p_sheet and not e.paid and not coalesce((e.result->>'restricted')::boolean,false);
  used:=used+(select count(*) from public.venture_attempts va join public.venture_cycles vc on vc.campaign_id=va.campaign_id and vc.scene=va.scene where va.campaign_id=p_campaign and vc.episode=ep and va.sheet_id=p_sheet and not va.paid);
  used:=used+(SELECT count(*) FROM public.downtime_requests dr WHERE dr.campaign_id=p_campaign AND dr.episode=ep AND dr.sheet_id=p_sheet AND dr.status='pending' AND dr.mode='free');
  IF EXISTS(SELECT 1 FROM public.character_sheets s WHERE s.campaign_id=p_campaign AND s.id=p_sheet AND coalesce((s.body->'vice_lost'->>'active')::boolean,false)) THEN RAISE EXCEPTION 'Character is lost in vice';END IF;
  paid_request:=p_op='request_paid';
  if not paid_request and used>=shadow_private.downtime_free_limit(p_campaign,ep) then raise exception 'Free downtime activities exhausted';end if;
  if paid_request then
   if used<shadow_private.downtime_free_limit(p_campaign,ep) then raise exception 'Use your free downtime activities first';end if;
   select body into b from public.character_sheets where campaign_id=p_campaign and id=p_sheet for update;
   if not found or coalesce((b->>'cred')::integer,0)<1+(SELECT count(*) FROM public.downtime_requests dr WHERE dr.campaign_id=p_campaign AND dr.episode=ep AND dr.sheet_id=p_sheet AND dr.status='pending' AND dr.mode='paid') then raise exception 'Insufficient personal Cred';end if;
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

CREATE OR REPLACE FUNCTION public.resolve_downtime(p_campaign uuid, p_episode text, p_id uuid, p_sheet text, p_activity text, p_target text DEFAULT ''::text, p_roll integer DEFAULT NULL::integer, p_critical boolean DEFAULT false, p_paid boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b jsonb; n integer; cost integer; result jsonb; ticks integer; old integer; key text; st text; restricted boolean:=false; strategy jsonb; clock_state jsonb; clock_id text; reason text; shift integer; opts jsonb:='{}'; mode text; q integer; minq integer; boost int; raw_roll int:=p_roll; raw_crit boolean:=p_critical; crew public.crew_state%rowtype; project jsonb; max_segments int; after_value int; harm jsonb; recovery int; vice_amount int; consequence text; repair_cost int;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
select status into st from public.downtime_intervals where campaign_id=p_campaign and episode=p_episode for update;
if not found then raise exception 'Interval not found'; end if;
select e.result into result from public.downtime_events e where campaign_id=p_campaign and id=p_id;
if found then return result; end if;
if st<>'open' then raise exception 'Interval closed'; end if;
-- Same lock order as requests and ventures.
if p_activity in ('lay_low','vice') then perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0)); end if;
select body into b from public.character_sheets where campaign_id=p_campaign and id=p_sheet for update;
if not found then raise exception 'Character missing'; end if;
select count(*) into n from public.downtime_events where campaign_id=p_campaign and episode=p_episode and sheet_id=p_sheet and not paid and not coalesce((downtime_events.result->>'restricted')::boolean,false);
n:=n+(select count(*) from public.venture_attempts va join public.venture_cycles vc on vc.campaign_id=va.campaign_id and vc.scene=va.scene where va.campaign_id=p_campaign and vc.episode=p_episode and va.sheet_id=p_sheet and not va.paid);
n:=n+(SELECT count(*) FROM public.downtime_requests dr WHERE dr.campaign_id=p_campaign AND dr.episode=p_episode AND dr.sheet_id=p_sheet AND dr.status='pending' AND dr.mode='free' AND dr.id<>p_id);
SELECT r.mode INTO mode FROM public.downtime_requests r WHERE r.campaign_id=p_campaign AND r.id=p_id AND r.status='pending';
IF mode IS NULL AND coalesce((b->'vice_lost'->>'active')::boolean,false) THEN RAISE EXCEPTION 'Character is lost in vice';END IF;
mode:=coalesce(mode,case when p_paid then 'paid' else 'free' end);
IF left(trim(p_target),1)='{' THEN opts:=p_target::jsonb; p_target:=trim(coalesce(opts->>'target',''));END IF;
IF mode IN ('air','bailing','trail') THEN
 IF NOT shadow_private.downtime_extra_available(p_campaign,p_episode,p_sheet,p_activity,mode,p_id) THEN RAISE EXCEPTION 'Extra activity unavailable';END IF;
 IF mode='trail' AND NOT coalesce((opts->>'bounty_tracking')::boolean,false) THEN RAISE EXCEPTION 'Confirm bounty tracking purpose';END IF;
 restricted:=true;
ELSIF mode='free' AND n>=shadow_private.downtime_free_limit(p_campaign,p_episode) THEN RAISE EXCEPTION 'Free activities exhausted';
ELSIF mode='paid' AND n<shadow_private.downtime_free_limit(p_campaign,p_episode) THEN RAISE EXCEPTION 'Use free activities first'; END IF;
boost:=coalesce((opts->>'boost')::int,0);
IF boost NOT BETWEEN 0 AND 4 THEN RAISE EXCEPTION 'Invalid extra Cred'; END IF;
IF p_activity NOT IN ('vice','recover','project','acquire_asset','lay_low','craft') AND boost<>0 THEN RAISE EXCEPTION 'Cannot boost non-rolled action';END IF;
cost:=case when mode='paid' then 1 else 0 end+boost;
IF coalesce((b->>'cred')::int,0)<cost+(SELECT count(*) FROM public.downtime_requests r WHERE r.campaign_id=p_campaign AND r.episode=p_episode AND r.sheet_id=p_sheet AND r.status='pending' AND r.mode='paid' AND r.id<>p_id) THEN RAISE EXCEPTION 'Insufficient personal Cred'; END IF;
b:=jsonb_set(b,'{cred}',to_jsonb(coalesce((b->>'cred')::int,0)-cost));
IF p_activity IN ('vice','recover','project','acquire_asset','lay_low','craft') AND (p_roll IS NULL OR p_roll NOT BETWEEN 1 AND 6 OR (p_critical AND (p_roll<>6 OR coalesce((opts->>'pool')::int,2)<2))) THEN RAISE EXCEPTION 'Valid physical roll required'; END IF;
IF p_activity<>'craft' THEN
 FOR q IN 1..boost LOOP
  IF p_critical THEN RAISE EXCEPTION 'Result already critical'; END IF;
  IF p_roll=6 THEN p_critical:=true; ELSIF p_roll>=4 THEN p_roll:=6; ELSE p_roll:=4; END IF;
 END LOOP;
END IF;
ticks:=case when p_critical then 5 when p_roll=6 then 3 when p_roll>=4 then 2 else 1 end;
SELECT * INTO crew FROM public.crew_state WHERE campaign_id=p_campaign;
result:=jsonb_build_object('activity',p_activity,'paid',mode='paid','cost',cost,'restricted',restricted,'restricted_type',case when restricted then mode else null end,'raw_roll',raw_roll,'effective_roll',p_roll,'critical',p_critical);
case p_activity
when 'vice' then
 old:=coalesce((b->>'stress')::int,0);q:=coalesce((opts->>'vice_modifier')::int,0);
 IF q NOT BETWEEN -2 AND 2 OR (q<>0 AND NOT coalesce(b->'abilities' ? 'Hedonist',false)) THEN RAISE EXCEPTION 'Invalid vice modifier';END IF;
 vice_amount:=greatest(0,p_roll+q);
 IF coalesce((opts->>'meditation')::boolean,false) THEN
  IF NOT coalesce(b->'abilities' ? 'Center',false) THEN RAISE EXCEPTION 'Center ability required';END IF;vice_amount:=vice_amount+1;
 END IF;
 b:=jsonb_set(b,'{stress}',to_jsonb(greatest(0,old-vice_amount)));
 consequence:=trim(coalesce(opts->>'overindulgence',''));
 IF vice_amount>old THEN
  CASE consequence
  WHEN 'rash_stash' THEN
   IF coalesce((b->>'stash')::int,0)<4 THEN RAISE EXCEPTION 'Insufficient Stash; choose crew debt or another consequence';END IF;
   b:=jsonb_set(b,'{stash}',to_jsonb((b->>'stash')::int-4));
   result:=result||jsonb_build_object('stash_spent',4);
  WHEN 'rash_debt' THEN
   SELECT * INTO crew FROM public.crew_state WHERE campaign_id=p_campaign FOR UPDATE;
   IF NOT FOUND OR crew.debt>6 THEN RAISE EXCEPTION 'Crew cannot take two more debt; choose another consequence';END IF;
   UPDATE public.crew_state SET debt=debt+2,revision=revision+1 WHERE campaign_id=p_campaign;
   INSERT INTO public.crew_events(campaign_id,id,actor,operation,detail) VALUES(p_campaign,p_id,auth.uid(),'vice_debt','Overindulgence: +2 crew debt');
   result:=result||jsonb_build_object('debt_added',2,'crew_debt',crew.debt+2);
  WHEN 'big_talk' THEN
   clock_id:=trim(coalesce(opts->>'threat_clock',''));
   SELECT body INTO strategy FROM public.gm_records WHERE campaign_id=p_campaign AND id='strategy-state' FOR UPDATE;
   clock_state:=strategy->'clocks'->clock_id;
   IF clock_state IS NULL OR NOT coalesce((clock_state->>'active')::boolean,false) OR coalesce((clock_state->>'ticks')::int,0)>=coalesce((clock_state->>'size')::int,0) THEN RAISE EXCEPTION 'Choose an active, incomplete campaign threat clock';END IF;
   shift:=least(2,(clock_state->>'size')::int-(clock_state->>'ticks')::int);
   PERFORM public.strategy_step(p_campaign,p_id,'clock',clock_id,shift::text,(strategy->>'day')::int,'Big Talk overindulgence','Downtime '||p_episode||' '||p_sheet);
   result:=result||jsonb_build_object('threat_clock',clock_id,'threat_added',shift);
  WHEN 'lost' THEN
   IF coalesce((b->'vice_lost'->>'active')::boolean,false) THEN RAISE EXCEPTION 'Character is already lost in vice';END IF;
   b:=jsonb_set(b,'{vice_lost}',jsonb_build_object('active',true,'episode',p_episode,'since',now(),'note',trim(coalesce(opts->>'consequence',''))));
   result:=result||jsonb_build_object('lost',true);
  ELSE RAISE EXCEPTION 'Select an overindulgence consequence';
  END CASE;
 END IF;
 result:=result||jsonb_build_object('stress_recovered',least(old,vice_amount),'overindulgence',vice_amount>old,'overindulgence_type',case when vice_amount>old then consequence else null end,'consequence',case when vice_amount>old then trim(coalesce(opts->>'consequence','')) else '' end);
when 'train' then
 IF EXISTS(SELECT 1 FROM public.downtime_events WHERE campaign_id=p_campaign AND episode=p_episode AND sheet_id=p_sheet AND activity='train') THEN RAISE EXCEPTION 'Training already completed this interval'; END IF;
 old:=coalesce((b->>'xp_unallocated')::int,0);
 q:=case when exists(select 1 from jsonb_array_elements_text(coalesce(crew.upgrades,'[]')) x where lower(x) like '%training%') then 2 else 1 end;
 b:=jsonb_set(b,'{xp_unallocated}',to_jsonb(old+q)); result:=result||jsonb_build_object('xp_awarded',q,'xp_unallocated',old+q);
when 'recover' then
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(b->'harm','[]'::jsonb)) h WHERE jsonb_typeof(h)<>'object') THEN RAISE EXCEPTION 'Convert legacy harm to structured harm first';END IF;
 IF coalesce((opts->>'self_treat')::boolean,false) THEN
  old:=coalesce((b->>'stress')::int,0);IF old>=8 THEN RAISE EXCEPTION 'Self-treatment would cause trauma; resolve with GM first';END IF;
  b:=jsonb_set(b,'{stress}',to_jsonb(old+1));
 END IF;
 harm:=(SELECT coalesce(jsonb_agg(h),'[]'::jsonb) FROM jsonb_array_elements(coalesce(b->'harm','[]'::jsonb)) h WHERE (h->>'level')::int<>1);
 old:=coalesce((b->>'healing')::int,0);recovery:=case when jsonb_array_length(harm)=0 then 0 else old+ticks end;
 IF recovery>=6 THEN harm:='[]';END IF;
 b:=jsonb_set(jsonb_set(b,'{harm}',harm),'{healing}',to_jsonb(case when recovery>=6 then 0 else recovery end));
 result:=result||jsonb_build_object('ticks',case when recovery=0 then 0 else ticks end,'healing_total',case when recovery>=6 then 0 else recovery end,'healed',jsonb_array_length(harm)=0,'completed_clock',recovery>=6);
when 'project' then
 IF length(p_target) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Project name required'; END IF;
 project:=b->'downtime_projects'->p_target;
 IF project IS NULL THEN
  max_segments:=coalesce((opts->>'size')::int,6);
  IF max_segments NOT IN (4,6,8,10,12) THEN RAISE EXCEPTION 'Invalid project clock size';END IF;
  project:=jsonb_build_object('title',p_target,'size',max_segments,'progress',least(max_segments,coalesce((b->'projects'->>p_target)::int,0)),'consequence',trim(coalesce(opts->>'consequence','')),'equipment',trim(coalesce(opts->>'award','')));
 END IF;
 old:=(project->>'progress')::int;max_segments:=(project->>'size')::int;
 IF old>=max_segments THEN RAISE EXCEPTION 'Project completed';END IF;
 after_value:=least(max_segments,old+ticks);project:=project||jsonb_build_object('progress',after_value,'completed',after_value>=max_segments);
 IF after_value>=max_segments AND trim(coalesce(project->>'equipment',''))<>'' THEN b:=jsonb_set(b,'{equipment}',coalesce(b->'equipment','[]')||jsonb_build_array(project->>'equipment'));END IF;
 b:=jsonb_set(b,'{downtime_projects}',coalesce(b->'downtime_projects','{}'));b:=jsonb_set(b,array['downtime_projects',p_target],project);
 result:=result||jsonb_build_object('ticks',after_value-old,'project',project);
when 'acquire_asset','craft' then
 IF length(p_target) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Item or asset name required'; END IF;
 IF p_activity='craft' AND NOT coalesce((opts->>'schematic')::boolean,false) THEN RAISE EXCEPTION 'GM must confirm schematic, materials and tools'; END IF;
 q:=greatest(0,coalesce(crew.quality,0)+case when p_critical then 2 when p_roll=6 then 1 when p_roll>=4 then 0 else -1 end+case when p_activity='craft' then boost+case when coalesce(crew.upgrades ? 'Workshop',false) then 1 else 0 end else 0 end);
 minq:=coalesce((opts->>'minimum_quality')::int,0);IF minq NOT BETWEEN 0 AND 10 THEN RAISE EXCEPTION 'Invalid minimum quality';END IF;
 IF q>=minq THEN
  IF p_activity='craft' THEN b:=jsonb_set(b,'{equipment}',coalesce(b->'equipment','[]')||jsonb_build_array(p_target||' (quality '||q||')'));
  ELSE b:=jsonb_set(b,'{downtime_assets}',coalesce(b->'downtime_assets','[]')||jsonb_build_array(jsonb_build_object('id',p_id,'name',p_target,'quality',q,'episode',p_episode,'duration','Next job or GM-confirmed use')));
  END IF;
 END IF;
 result:=result||jsonb_build_object('asset',p_target,'quality',q,'minimum_quality',minq,'awarded',q>=minq,'temporary',p_activity='acquire_asset');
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
IF p_target NOT IN ('engines','hull','comms','weapons') THEN RAISE EXCEPTION 'Choose a ship system';END IF;
 IF mode='bailing' THEN
  SELECT * INTO crew FROM public.crew_state WHERE campaign_id=p_campaign FOR UPDATE;
  old:=coalesce((crew.damage->>p_target)::int,0);IF old<1 THEN RAISE EXCEPTION 'No damage to repair';END IF;
  UPDATE public.crew_state SET damage=jsonb_set(damage,array[p_target],to_jsonb(old-1)),revision=revision+1 WHERE campaign_id=p_campaign;
  INSERT INTO public.crew_events(campaign_id,id,actor,operation,detail) VALUES(p_campaign,p_id,auth.uid(),'repair','Ability: free repair '||p_target);
  repair_cost:=0;
 ELSE
  PERFORM public.crew_change(p_campaign,p_id,'repair',p_target,1,'Downtime '||p_episode||' '||p_sheet);repair_cost:=1;
 END IF;
 result:=result||jsonb_build_object('system',p_target,'crew_cred_cost',repair_cost);
else raise exception 'Unsupported activity';
end case;
update public.character_sheets set body=b where campaign_id=p_campaign and id=p_sheet;
insert into public.downtime_events(campaign_id,episode,id,sheet_id,activity,target,roll,critical,paid,result) values(p_campaign,p_episode,p_id,p_sheet,p_activity,p_target,raw_roll,raw_crit,mode='paid',result);
return result;
end $function$;

CREATE OR REPLACE FUNCTION shadow_private.adventure_intro_preview(p_campaign uuid,p_episode text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE ep text; pending int; penalties jsonb;
BEGIN
 IF NOT shadow_private.venture_is_gm(p_campaign) THEN RAISE EXCEPTION 'GM required';END IF;
 SELECT episode INTO ep FROM public.downtime_intervals i WHERE i.campaign_id=p_campaign AND i.episode<p_episode
 AND NOT EXISTS(SELECT 1 FROM public.gm_records g WHERE g.campaign_id=p_campaign AND g.id='vice-settlement:'||i.episode)
 ORDER BY episode DESC LIMIT 1;
 IF ep IS NULL THEN RETURN jsonb_build_object('episode',null,'pending',0,'penalties','[]'::jsonb);END IF;
 SELECT (SELECT count(*) FROM public.downtime_requests r WHERE r.campaign_id=p_campaign AND r.episode=ep AND r.status='pending')+
 (SELECT count(*) FROM public.venture_attempts a JOIN public.venture_cycles c ON c.campaign_id=a.campaign_id AND c.scene=a.scene WHERE c.campaign_id=p_campaign AND c.episode=ep AND a.status<>'resolved') INTO pending;
 SELECT coalesce(jsonb_agg(jsonb_build_object('sheet_id',s.id,'name',s.body->>'name','stress',coalesce((s.body->>'stress')::int,0),'trauma',coalesce((s.body->>'trauma')::int,0),'new_trauma',coalesce((s.body->>'stress')::int,0)+coalesce((s.body->>'trauma')::int,0)>=9) ORDER BY s.id),'[]'::jsonb) INTO penalties
 FROM public.character_sheets s WHERE s.campaign_id=p_campaign AND s.owner_id IS NOT NULL AND NOT coalesce((s.body->>'slot_reserved')::boolean,false) AND NOT coalesce((s.body->>'creation_reopened')::boolean,false)
 AND NOT coalesce((s.body->'vice_lost'->>'active')::boolean,false)
 AND coalesce((s.body->>'trauma')::int,0) BETWEEN 1 AND 3
 AND NOT EXISTS(SELECT 1 FROM public.downtime_events e WHERE e.campaign_id=p_campaign AND e.episode=ep AND e.sheet_id=s.id AND e.activity='vice');
 RETURN jsonb_build_object('episode',ep,'pending',pending,'penalties',penalties);
END $$;
