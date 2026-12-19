-- Unified episode downtime: reservations, audited approval and shared allowance.
CREATE TABLE public.downtime_requests(
 campaign_id uuid NOT NULL, episode text NOT NULL, id uuid NOT NULL, sheet_id text NOT NULL,
 activity text NOT NULL CHECK(activity IN ('vice','recover','train','project','acquire_asset','craft','lay_low','repair','side_job')),
 target text NOT NULL DEFAULT '', mode text NOT NULL CHECK(mode IN ('free','paid','air','bailing','trail')),
 status text NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','resolved','cancelled')),
 created_at timestamptz NOT NULL DEFAULT now(), result jsonb,
 PRIMARY KEY(campaign_id,id), FOREIGN KEY(campaign_id,episode) REFERENCES public.downtime_intervals ON DELETE CASCADE,
 FOREIGN KEY(campaign_id,sheet_id) REFERENCES public.character_sheets(campaign_id,id) ON DELETE CASCADE
);
CREATE INDEX downtime_request_quota ON public.downtime_requests(campaign_id,episode,sheet_id,status);
ALTER TABLE public.downtime_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.downtime_requests FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.downtime_requests TO authenticated;
CREATE POLICY downtime_request_read ON public.downtime_requests FOR SELECT TO authenticated USING (
 EXISTS(SELECT 1 FROM public.memberships m WHERE m.campaign_id=downtime_requests.campaign_id AND m.user_id=auth.uid() AND
 (m.role='gm' OR (m.role='player' AND EXISTS(SELECT 1 FROM public.character_sheets s WHERE s.campaign_id=m.campaign_id AND s.id=downtime_requests.sheet_id AND s.owner_id=m.user_id)))));
CREATE POLICY downtime_interval_member_read ON public.downtime_intervals FOR SELECT TO authenticated USING(
 EXISTS(SELECT 1 FROM public.memberships m WHERE m.campaign_id=downtime_intervals.campaign_id AND m.user_id=auth.uid()));
CREATE POLICY downtime_event_owner_read ON public.downtime_events FOR SELECT TO authenticated USING(
 EXISTS(SELECT 1 FROM public.memberships m JOIN public.character_sheets s ON s.campaign_id=m.campaign_id AND s.owner_id=m.user_id WHERE m.campaign_id=downtime_events.campaign_id AND m.user_id=auth.uid() AND m.role='player' AND s.id=downtime_events.sheet_id));

CREATE OR REPLACE FUNCTION shadow_private.downtime_extra_available(p_campaign uuid,p_episode text,p_sheet text,p_activity text,p_mode text,p_exclude uuid)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path TO '' AS $function$
DECLARE b jsonb; crew jsonb;
BEGIN
 SELECT body INTO b FROM public.character_sheets WHERE campaign_id=p_campaign AND id=p_sheet;
 SELECT abilities INTO crew FROM public.crew_state WHERE campaign_id=p_campaign;
 IF p_mode='air' THEN
  IF p_activity NOT IN ('acquire_asset','lay_low') OR NOT coalesce(b->'abilities' ? 'Air of Respectability',false) THEN RETURN false;END IF;
 ELSIF p_mode='bailing' THEN
  IF p_activity<>'repair' OR NOT coalesce(b->'abilities' ? 'Bailing Wire and Mech-Tape',false) THEN RETURN false;END IF;
 ELSIF p_mode='trail' THEN
  IF p_activity NOT IN ('project','acquire_asset') OR NOT coalesce(crew ? 'On the Trail',false) THEN RETURN false;END IF;
 ELSE RETURN false; END IF;
 RETURN NOT EXISTS(SELECT 1 FROM public.downtime_events e WHERE e.campaign_id=p_campaign AND e.episode=p_episode AND (p_mode='trail' OR e.sheet_id=p_sheet) AND (e.result->>'restricted_type'=p_mode OR (p_mode='air' AND coalesce((e.result->>'restricted')::boolean,false) AND NOT e.result ? 'restricted_type')))
 AND NOT EXISTS(SELECT 1 FROM public.downtime_requests r WHERE r.campaign_id=p_campaign AND r.episode=p_episode AND (p_mode='trail' OR r.sheet_id=p_sheet) AND r.status='pending' AND r.mode=p_mode AND r.id IS DISTINCT FROM p_exclude);
END $function$;
REVOKE ALL ON FUNCTION shadow_private.downtime_extra_available(uuid,text,text,text,text,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION shadow_private.downtime_extra_available(uuid,text,text,text,text,uuid) TO authenticated;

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
 IF p_activity='side_job' AND NOT coalesce(b->'abilities' ? 'Side Job',false) THEN RAISE EXCEPTION 'Side Job ability required';END IF;
 IF p_activity='train' AND (EXISTS(SELECT 1 FROM public.downtime_events WHERE campaign_id=p_campaign AND episode=p_episode AND sheet_id=p_sheet AND activity='train') OR EXISTS(SELECT 1 FROM public.downtime_requests WHERE campaign_id=p_campaign AND episode=p_episode AND sheet_id=p_sheet AND activity='train' AND status='pending')) THEN RAISE EXCEPTION 'Training already used or requested';END IF;
 IF p_mode='free' THEN IF (q->>'remaining')::int<1 THEN RAISE EXCEPTION 'Free activities exhausted';END IF;
 ELSIF p_mode='paid' THEN IF (q->>'remaining')::int>0 OR (q->>'cred')::int<1 THEN RAISE EXCEPTION 'Use free activities first or insufficient Cred';END IF;
 ELSIF NOT shadow_private.downtime_extra_available(p_campaign,p_episode,p_sheet,p_activity,p_mode,NULL) THEN RAISE EXCEPTION 'Restricted extra activity unavailable';END IF;
 INSERT INTO public.downtime_requests(campaign_id,episode,id,sheet_id,activity,target,mode) VALUES(p_campaign,p_episode,p_id,p_sheet,p_activity,trim(coalesce(p_target,'')),p_mode) RETURNING * INTO old;
 RETURN to_jsonb(old);
END $function$;
CREATE OR REPLACE FUNCTION public.downtime_request(p_campaign uuid,p_episode text,p_id uuid,p_sheet text,p_activity text,p_target text,p_mode text)
RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $function$ SELECT shadow_private.downtime_request(p_campaign,p_episode,p_id,p_sheet,p_activity,p_target,p_mode) $function$;
REVOKE ALL ON FUNCTION shadow_private.downtime_request(uuid,text,uuid,text,text,text,text),public.downtime_request(uuid,text,uuid,text,text,text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION shadow_private.downtime_request(uuid,text,uuid,text,text,text,text),public.downtime_request(uuid,text,uuid,text,text,text,text) TO authenticated;
CREATE OR REPLACE FUNCTION shadow_private.cancel_downtime_request(p_campaign uuid,p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
BEGIN
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 UPDATE public.downtime_requests r SET status='cancelled' WHERE r.campaign_id=p_campaign AND r.id=p_id AND r.status='pending' AND
 EXISTS(SELECT 1 FROM public.memberships m JOIN public.character_sheets s ON s.campaign_id=m.campaign_id AND s.id=r.sheet_id WHERE m.campaign_id=p_campaign AND m.user_id=auth.uid() AND (m.role='gm' OR (m.role='player' AND s.owner_id=m.user_id)));
 IF NOT FOUND THEN RAISE EXCEPTION 'No pending request you may cancel';END IF;
END $function$;
CREATE OR REPLACE FUNCTION public.cancel_downtime_request(p_campaign uuid,p_id uuid)
RETURNS void LANGUAGE sql SET search_path TO '' AS $function$ SELECT shadow_private.cancel_downtime_request(p_campaign,p_id) $function$;
REVOKE ALL ON FUNCTION shadow_private.cancel_downtime_request(uuid,uuid),public.cancel_downtime_request(uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION shadow_private.cancel_downtime_request(uuid,uuid),public.cancel_downtime_request(uuid,uuid) TO authenticated;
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
 RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object('sheet_id',s.id,'used',x.used,'remaining',greatest(0,2-x.used),'paid',x.paid,'cred',greatest(0,coalesce((s.body->>'cred')::int,0)-x.reserved_paid),'pending',x.pending,'reserved_paid',x.reserved_paid,'extras',to_jsonb(array_remove(ARRAY[case when shadow_private.downtime_extra_available(p_campaign,p_episode,s.id,'acquire_asset','air',NULL) then 'air' end,case when shadow_private.downtime_extra_available(p_campaign,p_episode,s.id,'repair','bailing',NULL) then 'bailing' end,case when shadow_private.downtime_extra_available(p_campaign,p_episode,s.id,'project','trail',NULL) then 'trail' end],NULL))) ORDER BY s.id)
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
  paid_request:=p_op='request_paid';
  if not paid_request and used>=2 then raise exception 'Free downtime activities exhausted';end if;
  if paid_request then
   if used<2 then raise exception 'Use your free downtime activities first';end if;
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

CREATE OR REPLACE FUNCTION shadow_private.activate_scene_ventures(p_campaign uuid, p_scene text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare ep text; n integer; old boolean;
begin
 if not shadow_private.venture_is_gm(p_campaign) then raise exception 'GM required';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 select e->>'id' into ep from public.gm_records g cross join lateral jsonb_array_elements(g.body->'episodes') e where g.campaign_id=p_campaign and g.id='pack' and e->'scenes'->-1->>'id'=p_scene;
 if ep is null then raise exception 'Ventures can only be activated at episode downtime';end if;
 select active into old from public.venture_cycles where campaign_id=p_campaign and episode=ep;
 if found then if old then insert into public.downtime_intervals(campaign_id,episode) values(p_campaign,ep) on conflict do nothing;end if; return jsonb_build_object('already',true,'active',old);end if;
 if exists(select 1 from public.downtime_intervals where campaign_id=p_campaign and episode=ep and status='closed') then raise exception 'This episode downtime has ended';end if;
 if exists(select 1 from public.venture_cycles where campaign_id=p_campaign and episode>ep)
 or exists(select 1 from public.gm_records where campaign_id=p_campaign and id like 'venture-episode-start:%' and substring(id from 23)>ep)
 or exists(select 1 from public.reveals where campaign_id=p_campaign and recipient is null and body->>'kind' in ('crawl','episode','scene') and body->>'episode'>ep)
 then raise exception 'A later episode has already started';end if;
 IF EXISTS(SELECT 1 FROM public.downtime_requests WHERE campaign_id=p_campaign AND episode<>ep AND status='pending') THEN RAISE EXCEPTION 'Resolve or cancel previous downtime requests first';END IF;
 UPDATE public.downtime_intervals SET status='closed' WHERE campaign_id=p_campaign AND episode<>ep AND status='open';
 INSERT INTO public.downtime_intervals(campaign_id,episode) VALUES(p_campaign,ep) ON CONFLICT DO NOTHING;
 UPDATE public.character_sheets SET body=jsonb_set(body,'{downtime_assets}','[]'::jsonb) WHERE campaign_id=p_campaign AND body ? 'downtime_assets';
 UPDATE public.character_sheets SET body=jsonb_set(body,'{healing}',to_jsonb(greatest(3,coalesce((body->>'healing')::int,0)))) WHERE campaign_id=p_campaign AND coalesce(body->'abilities' ? 'Flesh Wound',false) AND jsonb_typeof(body->'harm')='array' AND jsonb_array_length(body->'harm')>0;
 perform shadow_private.seed_venture_cards(p_campaign);
 update public.venture_cycles set active=false where campaign_id=p_campaign and active;
 insert into public.venture_cycles(campaign_id,scene,episode) values(p_campaign,p_scene,ep);
 perform shadow_private.offer_scene_ventures(p_campaign,p_scene);
 select count(*) into n from public.venture_offers where campaign_id=p_campaign and scene=p_scene;
 return jsonb_build_object('already',false,'count',n);
end $function$;

CREATE OR REPLACE FUNCTION shadow_private.close_episode_ventures(p_campaign uuid, p_episode text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if not shadow_private.venture_is_gm(p_campaign) then raise exception 'GM required';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 IF EXISTS(SELECT 1 FROM public.downtime_requests WHERE campaign_id=p_campaign AND episode=p_episode AND status='pending') THEN RAISE EXCEPTION 'Resolve or cancel pending activities before ending downtime';END IF;
 IF EXISTS(SELECT 1 FROM public.venture_attempts a JOIN public.venture_cycles c ON c.campaign_id=a.campaign_id AND c.scene=a.scene WHERE c.campaign_id=p_campaign AND c.episode=p_episode AND a.status<>'resolved') THEN RAISE EXCEPTION 'Resolve pending ventures before ending downtime';END IF;
 UPDATE public.downtime_intervals SET status='closed' WHERE campaign_id=p_campaign AND episode=p_episode AND status='open';
 update public.venture_cycles set active=false where campaign_id=p_campaign and episode=p_episode and active;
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
if p_activity='lay_low' then perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0)); end if;
select body into b from public.character_sheets where campaign_id=p_campaign and id=p_sheet for update;
if not found then raise exception 'Character missing'; end if;
select count(*) into n from public.downtime_events where campaign_id=p_campaign and episode=p_episode and sheet_id=p_sheet and not paid and not coalesce((downtime_events.result->>'restricted')::boolean,false);
n:=n+(select count(*) from public.venture_attempts va join public.venture_cycles vc on vc.campaign_id=va.campaign_id and vc.scene=va.scene where va.campaign_id=p_campaign and vc.episode=p_episode and va.sheet_id=p_sheet and not va.paid);
n:=n+(SELECT count(*) FROM public.downtime_requests dr WHERE dr.campaign_id=p_campaign AND dr.episode=p_episode AND dr.sheet_id=p_sheet AND dr.status='pending' AND dr.mode='free' AND dr.id<>p_id);
SELECT r.mode INTO mode FROM public.downtime_requests r WHERE r.campaign_id=p_campaign AND r.id=p_id AND r.status='pending';
mode:=coalesce(mode,case when p_paid then 'paid' else 'free' end);
IF left(trim(p_target),1)='{' THEN opts:=p_target::jsonb; p_target:=trim(coalesce(opts->>'target',''));END IF;
IF mode IN ('air','bailing','trail') THEN
 IF NOT shadow_private.downtime_extra_available(p_campaign,p_episode,p_sheet,p_activity,mode,p_id) THEN RAISE EXCEPTION 'Extra activity unavailable';END IF;
 IF mode='trail' AND NOT coalesce((opts->>'bounty_tracking')::boolean,false) THEN RAISE EXCEPTION 'Confirm bounty tracking purpose';END IF;
 restricted:=true;
ELSIF mode='free' AND n>=2 THEN RAISE EXCEPTION 'Free activities exhausted';
ELSIF mode='paid' AND n<2 THEN RAISE EXCEPTION 'Use free activities first'; END IF;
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
 b:=jsonb_set(b,'{stress}',to_jsonb(greatest(0,old-vice_amount)));consequence:=trim(coalesce(opts->>'consequence',''));
 IF vice_amount>old AND consequence='' THEN RAISE EXCEPTION 'Record overindulgence consequence';END IF;
 IF vice_amount>old AND coalesce((opts->>'rash_stash')::boolean,false) THEN
  IF coalesce((b->>'stash')::int,0)<4 THEN RAISE EXCEPTION 'Insufficient stash; adjudicate other consequence';END IF;
  b:=jsonb_set(b,'{stash}',to_jsonb((b->>'stash')::int-4));
 END IF;
 result:=result||jsonb_build_object('stress_recovered',least(old,vice_amount),'overindulgence',vice_amount>old,'consequence',case when vice_amount>old then consequence else '' end);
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

CREATE OR REPLACE FUNCTION shadow_private.resolve_downtime_request(p_campaign uuid,p_id uuid,p_roll integer,p_critical boolean,p_options jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE r public.downtime_requests%rowtype; outcome jsonb; opts jsonb;
BEGIN
 IF NOT shadow_private.venture_is_gm(p_campaign) THEN RAISE EXCEPTION 'GM required';END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 SELECT * INTO r FROM public.downtime_requests WHERE campaign_id=p_campaign AND id=p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Request missing';END IF;
 IF r.status='resolved' THEN RETURN r.result;END IF;
 IF r.status<>'pending' THEN RAISE EXCEPTION 'Request no longer pending';END IF;
 IF jsonb_typeof(p_options)<>'object' THEN RAISE EXCEPTION 'Invalid options';END IF;
 opts:=p_options||jsonb_build_object('target',coalesce(p_options->>'target',r.target));
 outcome:=public.resolve_downtime(p_campaign,r.episode,r.id,r.sheet_id,r.activity,opts::text,p_roll,p_critical,r.mode='paid');
 UPDATE public.downtime_requests SET status='resolved',result=outcome WHERE campaign_id=p_campaign AND id=p_id;
 RETURN outcome;
END $function$;
CREATE OR REPLACE FUNCTION public.resolve_downtime_request(p_campaign uuid,p_id uuid,p_roll integer,p_critical boolean,p_options jsonb)
RETURNS jsonb LANGUAGE SQL SET search_path TO '' AS $function$ SELECT shadow_private.resolve_downtime_request(p_campaign,p_id,p_roll,p_critical,p_options) $function$;
REVOKE ALL ON FUNCTION public.resolve_downtime_request(uuid,uuid,integer,boolean,jsonb),shadow_private.resolve_downtime_request(uuid,uuid,integer,boolean,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.resolve_downtime_request(uuid,uuid,integer,boolean,jsonb),shadow_private.resolve_downtime_request(uuid,uuid,integer,boolean,jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION shadow_private.reset_healing_on_new_harm()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path TO '' AS $function$
BEGIN
 IF jsonb_typeof(NEW.body->'harm')='array' AND EXISTS(
  SELECT 1 FROM jsonb_array_elements(NEW.body->'harm') h GROUP BY h.value
  HAVING count(*)>(SELECT count(*) FROM jsonb_array_elements(case when jsonb_typeof(OLD.body->'harm')='array' then OLD.body->'harm' else '[]'::jsonb end) o WHERE o.value=h.value)
 ) THEN NEW.body:=jsonb_set(NEW.body,'{healing}','0'::jsonb);END IF;
 RETURN NEW;
END $function$;
REVOKE ALL ON FUNCTION shadow_private.reset_healing_on_new_harm() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER reset_healing_on_new_harm BEFORE UPDATE OF body ON public.character_sheets FOR EACH ROW EXECUTE FUNCTION shadow_private.reset_healing_on_new_harm();

-- One crew XP assessment per episode. Manual corrections remain available.
CREATE OR REPLACE FUNCTION public.award_crew_episode_xp(p_campaign uuid,p_episode text,p_scores jsonb,p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path TO '' AS $function$
DECLARE k text; total int; old jsonb; state public.crew_state%rowtype;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.memberships WHERE campaign_id=p_campaign AND user_id=auth.uid() AND role='gm') THEN RAISE EXCEPTION 'GM required';END IF;
 IF p_episode !~ '^E(0[1-9]|10)$' OR jsonb_typeof(p_scores)<>'array' OR jsonb_array_length(p_scores)<>4 OR EXISTS(SELECT 1 FROM jsonb_array_elements_text(p_scores) x WHERE x !~ '^[012]$') THEN RAISE EXCEPTION 'Four trigger awards of 0 to 2 required';END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':crew-xp',0));
 k:='crew-xp:'||p_episode;SELECT body INTO old FROM public.gm_records WHERE campaign_id=p_campaign AND id=k;
 IF FOUND THEN RAISE EXCEPTION 'Episode crew XP already recorded; use a GM correction for changes';END IF;
 SELECT sum(x::int) INTO total FROM jsonb_array_elements_text(p_scores) x;
 SELECT * INTO state FROM public.crew_change(p_campaign,gen_random_uuid(),'xp','',total,p_episode||' crew XP '||p_scores::text||' '||left(coalesce(p_reason,''),300));
 old:=jsonb_build_object('episode',p_episode,'scores',p_scores,'xp_awarded',total,'reason',coalesce(p_reason,''),'total_xp',state.xp);
 INSERT INTO public.gm_records(campaign_id,id,body) VALUES(p_campaign,k,old);
 RETURN old;
END $function$;
REVOKE ALL ON FUNCTION public.award_crew_episode_xp(uuid,text,jsonb,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.award_crew_episode_xp(uuid,text,jsonb,text) TO authenticated;

-- Player-safe history: no private approval notes or GM-only records are returned.
CREATE OR REPLACE FUNCTION shadow_private.crew_advancement_history(p_campaign uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.memberships WHERE campaign_id=p_campaign AND user_id=auth.uid()) THEN RAISE EXCEPTION 'Campaign membership required';END IF;
 RETURN coalesce((SELECT jsonb_agg(entry ORDER BY sort_key DESC) FROM (
  SELECT jsonb_build_object('type','XP award','episode',body->>'episode','xp',body->'xp_awarded','balance',body->'total_xp') AS entry,id AS sort_key FROM public.gm_records WHERE campaign_id=p_campaign AND id LIKE 'crew-xp:%'
  UNION ALL
  SELECT jsonb_build_object('type',operation,'date',created_at) AS entry,created_at::text AS sort_key FROM public.crew_events WHERE campaign_id=p_campaign AND operation IN ('advance_system','advance_quality','advance_boxes','advance_ability','install_upgrade','install_module','buy_module','buy_upgrade','xp')
 ) x),'[]'::jsonb);
END $function$;
CREATE OR REPLACE FUNCTION public.crew_advancement_history(p_campaign uuid)
RETURNS jsonb LANGUAGE SQL STABLE SET search_path TO '' AS $function$ SELECT shadow_private.crew_advancement_history(p_campaign) $function$;
REVOKE ALL ON FUNCTION shadow_private.crew_advancement_history(uuid),public.crew_advancement_history(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION shadow_private.crew_advancement_history(uuid),public.crew_advancement_history(uuid) TO authenticated;
