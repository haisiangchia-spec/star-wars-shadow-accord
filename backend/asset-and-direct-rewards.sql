-- Structured asset cards: no automated roll modifiers; GM adjudicates the descriptions.
ALTER TABLE public.crew_state ADD COLUMN asset_cards jsonb NOT NULL DEFAULT '[]'::jsonb CHECK(jsonb_typeof(asset_cards)='array');
CREATE OR REPLACE FUNCTION shadow_private.asset_card(p_asset jsonb,p_source text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE a jsonb; k text;
BEGIN
 IF jsonb_typeof(p_asset) IS DISTINCT FROM 'object' OR length(trim(coalesce(p_asset->>'name',''))) NOT BETWEEN 1 AND 120 OR coalesce(p_asset->>'duration','') NOT IN ('permanent','job','single_use','standby') THEN RAISE EXCEPTION 'Invalid asset name or duration';END IF;
 IF p_asset->>'quality' IS NOT NULL AND (p_asset->>'quality' !~ '^[0-9]+$' OR (p_asset->>'quality')::int>20) THEN RAISE EXCEPTION 'Invalid asset quality';END IF;
 IF jsonb_typeof(coalesce(p_asset->'categories','[]'))<>'array' OR EXISTS(SELECT 1 FROM jsonb_array_elements_text(coalesce(p_asset->'categories','[]')) x WHERE x NOT IN ('position','effect','scale','potency','permission','avoid_roll')) THEN RAISE EXCEPTION 'Invalid asset benefit category';END IF;
 FOR k IN SELECT unnest(ARRAY['description','benefit','applicable']) LOOP IF length(coalesce(p_asset->>k,''))>2000 THEN RAISE EXCEPTION 'Asset description too long';END IF;END LOOP;
 a:=jsonb_build_object('id',coalesce(nullif(p_asset->>'id',''),gen_random_uuid()::text),'name',trim(p_asset->>'name'),'quality',p_asset->'quality','duration',p_asset->>'duration','description',coalesce(p_asset->>'description',''),'benefit',coalesce(p_asset->>'benefit',''),'applicable',coalesce(p_asset->>'applicable',''),'categories',coalesce(p_asset->'categories','[]'),'source',left(coalesce(p_source,''),300));
 RETURN a;
END $$;
CREATE OR REPLACE FUNCTION shadow_private.store_asset(p_campaign uuid,p_sheet text,p_asset jsonb,p_source text,p_remove boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE a jsonb; b jsonb; cards jsonb;
BEGIN
 IF NOT shadow_private.venture_is_gm(p_campaign) THEN RAISE EXCEPTION 'GM required';END IF;
 IF p_remove THEN a:=p_asset;ELSE a:=shadow_private.asset_card(p_asset,p_source);END IF;
 IF nullif(a->>'id','') IS NULL THEN RAISE EXCEPTION 'Asset ID required';END IF;
 IF p_sheet='crew' THEN
  SELECT asset_cards INTO cards FROM public.crew_state WHERE campaign_id=p_campaign FOR UPDATE;
 ELSE SELECT body INTO b FROM public.character_sheets WHERE campaign_id=p_campaign AND id=p_sheet FOR UPDATE;cards:=b->'asset_cards';END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'Asset recipient missing';END IF;
 cards:=(SELECT coalesce(jsonb_agg(v),'[]') FROM jsonb_array_elements(coalesce(cards,'[]')) v WHERE v->>'id' IS DISTINCT FROM a->>'id');
 IF NOT p_remove THEN cards:=cards||jsonb_build_array(a);END IF;
 IF p_sheet='crew' THEN UPDATE public.crew_state SET asset_cards=cards,revision=revision+1 WHERE campaign_id=p_campaign;
 ELSE
  b:=jsonb_set(b,'{asset_cards}',cards);
  -- Promote a legacy temporary card without duplicating it.
  IF b ? 'downtime_assets' THEN b:=jsonb_set(b,'{downtime_assets}',(SELECT coalesce(jsonb_agg(v),'[]') FROM jsonb_array_elements(b->'downtime_assets') v WHERE v->>'id' IS DISTINCT FROM a->>'id'));END IF;
  UPDATE public.character_sheets SET body=b WHERE campaign_id=p_campaign AND id=p_sheet;
 END IF;
 RETURN a;
END $$;
CREATE OR REPLACE FUNCTION public.manage_asset_card(p_campaign uuid,p_sheet text,p_asset jsonb,p_remove boolean DEFAULT false)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT shadow_private.store_asset(p_campaign,p_sheet,p_asset,coalesce(p_asset->>'source','GM award'),p_remove) $$;
REVOKE ALL ON FUNCTION shadow_private.asset_card(jsonb,text),shadow_private.store_asset(uuid,text,jsonb,text,boolean),public.manage_asset_card(uuid,text,jsonb,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION shadow_private.asset_card(jsonb,text),shadow_private.store_asset(uuid,text,jsonb,text,boolean),public.manage_asset_card(uuid,text,jsonb,boolean) TO authenticated;
CREATE OR REPLACE FUNCTION shadow_private.expire_asset_cards()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 UPDATE public.character_sheets s SET body=jsonb_set(body,'{asset_cards}',(SELECT coalesce(jsonb_agg(v),'[]') FROM jsonb_array_elements(s.body->'asset_cards') v WHERE v->>'duration' NOT IN ('job','single_use'))) WHERE campaign_id=new.campaign_id AND jsonb_typeof(body->'asset_cards')='array';
 UPDATE public.crew_state s SET asset_cards=(SELECT coalesce(jsonb_agg(v),'[]') FROM jsonb_array_elements(s.asset_cards) v WHERE v->>'duration' NOT IN ('job','single_use')) WHERE campaign_id=new.campaign_id;
 RETURN new;
END $$;
REVOKE ALL ON FUNCTION shadow_private.expire_asset_cards() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER expire_asset_cards AFTER INSERT ON public.downtime_intervals FOR EACH ROW EXECUTE FUNCTION shadow_private.expire_asset_cards();

-- Direct awards applied transactionally; marker prevents duplicate payouts if a clock is reversed.
CREATE OR REPLACE FUNCTION shadow_private.apply_direct_award(p_campaign uuid,p_source text,p_award jsonb,p_owner text,p_participants jsonb,p_lead text)
RETURNS text LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE k text; typ text; recipient text; sheet text; targets jsonb; amount int; before_score int; target text; b jsonb; a jsonb; title text; ref text; req text; holder uuid; info jsonb; pending record; st jsonb;
BEGIN
 IF NOT shadow_private.venture_is_gm(p_campaign) THEN RAISE EXCEPTION 'GM required';END IF;
 typ:=p_award->>'type';recipient:=coalesce(p_award->>'recipient','owner');target:=p_award->>'target';amount:=coalesce((p_award->>'amount')::int,0);
 k:='direct-award:'||p_source||':'||coalesce(p_award->>'id',md5(p_award::text));
 IF EXISTS(SELECT 1 FROM public.gm_records WHERE campaign_id=p_campaign AND id=k AND body->>'status'='applied') THEN RETURN '';END IF;
 req:=nullif(p_award->>'requires_info','');
 IF req IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.character_sheets s CROSS JOIN LATERAL jsonb_array_elements(coalesce(s.body->'personal_information','[]')) i WHERE s.campaign_id=p_campaign AND i->>'ref'=req AND (recipient='crew' OR typ IN ('faction','activate_quest','activate_clock','unlock_venture') OR (recipient='contributors' AND p_participants ? s.id) OR s.id=CASE recipient WHEN 'owner' THEN p_owner WHEN 'lead' THEN p_lead ELSE recipient END)) THEN
  INSERT INTO public.gm_records(campaign_id,id,body) VALUES(p_campaign,k,jsonb_build_object('status','pending','source',p_source,'award',p_award,'owner',p_owner,'participants',p_participants,'lead',p_lead)) ON CONFLICT DO NOTHING;
  RETURN 'Pending information prerequisite: '||req;
 END IF;
 INSERT INTO public.gm_records(campaign_id,id,body) VALUES(p_campaign,k,jsonb_build_object('status','applied','source',p_source,'award',p_award,'at',now())) ON CONFLICT(campaign_id,id) DO UPDATE SET body=excluded.body;
 targets:=CASE recipient WHEN 'contributors' THEN coalesce(p_participants,'[]') WHEN 'lead' THEN jsonb_build_array(p_lead) WHEN 'owner' THEN jsonb_build_array(p_owner) ELSE jsonb_build_array(recipient) END;
 IF typ='faction' THEN
  IF amount NOT IN (-2,-1,1,2) OR nullif(target,'') IS NULL THEN RAISE EXCEPTION 'Invalid faction shift';END IF;
  PERFORM public.change_faction_status(p_campaign,gen_random_uuid(),target,amount,p_source);RETURN 'Faction '||target||' '||amount;
 ELSIF typ='activate_quest' THEN
  PERFORM public.personal_tracker_step(p_campaign,gen_random_uuid(),target,NULL,true,p_source);UPDATE public.gm_records SET body=jsonb_set(body,'{published}','true'::jsonb) WHERE campaign_id=p_campaign AND id='tracker-config:personal:'||target;RETURN 'Personal quest activated: '||target;
 ELSIF typ='activate_clock' THEN
  SELECT body INTO st FROM public.gm_records WHERE campaign_id=p_campaign AND id='strategy-state';
  PERFORM public.strategy_step(p_campaign,gen_random_uuid(),'clock',target,'activate',(st->>'day')::int,p_source,p_source);RETURN 'Campaign clock activated: '||target;
 ELSIF typ='unlock_venture' THEN
  PERFORM shadow_private.seed_venture_cards(p_campaign);
  SELECT body->>'condition_scene' INTO ref FROM public.venture_cards WHERE campaign_id=p_campaign AND id=target;
  IF ref IS NULL OR ref='' THEN RAISE EXCEPTION 'Venture must have an assigned unlock condition';END IF;
  PERFORM shadow_private.unlock_venture(p_campaign,ref,target);RETURN 'Venture unlocked: '||target;
 END IF;
 IF jsonb_array_length(targets)=0 THEN RAISE EXCEPTION 'Award requires a recipient';END IF;
 FOR sheet IN SELECT DISTINCT value FROM jsonb_array_elements_text(targets) LOOP
  IF sheet IS NULL THEN RAISE EXCEPTION 'Award requires a recipient';END IF;
  IF typ='asset' THEN
   a:=shadow_private.store_asset(p_campaign,sheet,(p_award->'asset')-'id',p_source,false);title:=a->>'name';CONTINUE;
  END IF;
  IF sheet='crew' THEN
   IF typ NOT IN ('xp','cred') OR amount NOT BETWEEN 1 AND 10 THEN RAISE EXCEPTION 'Invalid shared crew award';END IF;
   PERFORM public.crew_change(p_campaign,gen_random_uuid(),typ,'',amount,p_source);CONTINUE;
  END IF;
  SELECT body,owner_id INTO b,holder FROM public.character_sheets WHERE campaign_id=p_campaign AND id=sheet FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Award recipient missing';END IF;
  CASE typ
  WHEN 'xp' THEN
   IF amount NOT BETWEEN 1 AND 10 THEN RAISE EXCEPTION 'Invalid XP award';END IF;
   b:=jsonb_set(b,'{xp_unallocated}',to_jsonb(coalesce((b->>'xp_unallocated')::int,0)+amount));
  WHEN 'cred' THEN
   IF amount NOT BETWEEN 1 AND 10 OR coalesce((b->>'stash')::int,0)+greatest(0,coalesce((b->>'cred')::int,0)+amount-4)>40 THEN RAISE EXCEPTION 'Invalid Cred award or Stash capacity exceeded';END IF;
   b:=b||jsonb_build_object('cred',least(4,coalesce((b->>'cred')::int,0)+amount),'stash',coalesce((b->>'stash')::int,0)+greatest(0,coalesce((b->>'cred')::int,0)+amount-4));
  WHEN 'relationship' THEN
   IF amount NOT IN (-2,-1,1,2) OR nullif(target,'') IS NULL THEN RAISE EXCEPTION 'Invalid relationship shift';END IF;
   SELECT coalesce((body->>'trust')::int,0) INTO before_score FROM public.gm_records WHERE campaign_id=p_campaign AND id='relationship:'||sheet||':'||target;
   before_score:=coalesce(before_score,0);PERFORM public.save_npc_relationships(p_campaign,target,jsonb_build_array(jsonb_build_object('sheet',sheet,'expected',before_score,'trust',greatest(-2,least(2,before_score+amount)))));CONTINUE;
  WHEN 'information' THEN
   ref:=trim(coalesce(p_award->>'info_ref',''));title:=trim(coalesce(p_award->>'title',''));
   IF length(ref) NOT BETWEEN 1 AND 120 OR length(title) NOT BETWEEN 1 AND 120 OR length(trim(coalesce(p_award->>'text',''))) NOT BETWEEN 1 AND 4000 THEN RAISE EXCEPTION 'Information needs reference, title and description';END IF;
   info:=jsonb_build_object('ref',ref,'title',title,'text',p_award->>'text','kind',coalesce(p_award->>'kind','rumour'),'source',p_source);
   IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(b->'personal_information','[]')) i WHERE i->>'ref'=ref) THEN b:=jsonb_set(b,'{personal_information}',coalesce(b->'personal_information','[]')||jsonb_build_array(info));END IF;
  ELSE RAISE EXCEPTION 'Unknown direct award type %',typ;
  END CASE;
  UPDATE public.character_sheets SET body=b WHERE campaign_id=p_campaign AND id=sheet;
 END LOOP;
 IF typ='information' THEN
  FOR pending IN SELECT body FROM public.gm_records WHERE campaign_id=p_campaign AND id LIKE 'direct-award:%' AND body->>'status'='pending' AND body->'award'->>'requires_info'=ref LOOP
   PERFORM shadow_private.apply_direct_award(p_campaign,pending.body->>'source',pending.body->'award',pending.body->>'owner',pending.body->'participants',pending.body->>'lead');
  END LOOP;
 END IF;
 RETURN CASE typ WHEN 'asset' THEN 'Asset awarded: '||title WHEN 'information' THEN 'Personal information: '||title WHEN 'relationship' THEN 'Relationship '||target||' '||amount ELSE upper(typ)||' +'||amount END;
END $$;
REVOKE ALL ON FUNCTION shadow_private.apply_direct_award(uuid,text,jsonb,text,jsonb,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION shadow_private.apply_direct_award(uuid,text,jsonb,text,jsonb,text) TO authenticated;

CREATE OR REPLACE FUNCTION shadow_private.crossing_direct_awards(p_campaign uuid,p_key text,p_before int,p_after int,p_active boolean,p_owner text)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE cfg jsonb; r jsonb; a jsonb;
BEGIN
 IF NOT p_active OR p_before IS NULL OR p_after IS NULL OR p_before=p_after OR public.tracker_shift_context() ? 'rollbackKey' THEN RETURN;END IF;
 SELECT body INTO cfg FROM public.gm_records WHERE campaign_id=p_campaign AND id='tracker-config:'||p_key;
 FOR r IN SELECT value FROM jsonb_array_elements(coalesce(cfg->'rules','[]')) LOOP
  IF (r->>'direction'='up' AND p_before<(r->>'at')::int AND p_after>=(r->>'at')::int) OR (r->>'direction'='down' AND p_before>(r->>'at')::int AND p_after<=(r->>'at')::int) THEN
   FOR a IN SELECT value FROM jsonb_array_elements(coalesce(r->'awards','[]')) LOOP
    PERFORM shadow_private.apply_direct_award(p_campaign,p_key||':'||(r->>'id'),a,p_owner,'[]',NULL);
   END LOOP;
  END IF;
 END LOOP;
END $$;
CREATE OR REPLACE FUNCTION shadow_private.clock_direct_award_trigger()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE k text; v jsonb; prev jsonb; owner text; initial int;
BEGIN
 IF new.id='strategy-state' THEN
  FOR k,v IN SELECT key,value FROM jsonb_each(coalesce(new.body->'clocks','{}')) LOOP
   prev:=CASE WHEN tg_op='UPDATE' THEN old.body->'clocks'->k ELSE NULL END;
   IF tg_op='UPDATE' AND prev IS DISTINCT FROM v THEN PERFORM shadow_private.crossing_direct_awards(new.campaign_id,'campaign:'||k,coalesce((prev->>'ticks')::int,0),(v->>'ticks')::int,coalesce((v->>'active')::boolean,false),NULL);END IF;
  END LOOP;
 ELSIF new.id LIKE 'clock:%' THEN
  PERFORM shadow_private.crossing_direct_awards(new.campaign_id,'scene:'||substring(new.id from 7),CASE WHEN tg_op='UPDATE' THEN coalesce((old.body->>'ticks')::int,0) ELSE 0 END,(new.body->>'ticks')::int,new.body->>'ticks' IS NOT NULL,NULL);
 ELSIF new.id LIKE 'personal-clock:%' THEN
  k:=substring(new.id from 16);
  SELECT x->>'sheet',(x->>'initial')::int INTO owner,initial FROM public.gm_records g CROSS JOIN LATERAL jsonb_array_elements(coalesce(g.body->'personalClocks','[]')) x WHERE g.campaign_id=new.campaign_id AND g.id='pack' AND x->>'id'=k;
  PERFORM shadow_private.crossing_direct_awards(new.campaign_id,'personal:'||k,CASE WHEN tg_op='UPDATE' THEN coalesce((old.body->>'ticks')::int,initial) ELSE initial END,(new.body->>'ticks')::int,coalesce((new.body->>'active')::boolean,true),owner);
 END IF;RETURN new;
END $$;
REVOKE ALL ON FUNCTION shadow_private.crossing_direct_awards(uuid,text,int,int,boolean,text),shadow_private.clock_direct_award_trigger() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION shadow_private.crossing_direct_awards(uuid,text,int,int,boolean,text) TO authenticated;
CREATE TRIGGER zz_clock_direct_awards AFTER INSERT OR UPDATE ON public.gm_records FOR EACH ROW WHEN (new.id='strategy-state' OR new.id LIKE 'clock:%' OR new.id LIKE 'personal-clock:%') EXECUTE FUNCTION shadow_private.clock_direct_award_trigger();

CREATE OR REPLACE FUNCTION shadow_private.venture_apply_clock(p_campaign uuid, p_scene text, p_venture text, p_sheet text, p_delta integer, p_reference text, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.venture_offers%rowtype; cfg jsonb; st jsonb; participants jsonb; shifts jsonb; consequences jsonb; val int; sz int; applied int; cred int; payee text; sheet jsonb; reward jsonb; effect jsonb; completed boolean; rewarded boolean; paid int=0; summary text;
begin
 if not shadow_private.venture_is_gm(p_campaign) then raise exception 'GM required';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 select * into o from public.venture_offers where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture for update;
 if not found or not exists(select 1 from public.venture_cycles where campaign_id=p_campaign and scene=p_scene and active) or not coalesce((o.body->>'clock_active')::boolean,true) then raise exception 'Venture is not active';end if;
 if coalesce((o.body->>'clock_completed')::boolean,false) then raise exception 'Venture completed';end if;
 select body->'clock' into cfg from public.venture_cards where campaign_id=p_campaign and id=p_venture;
 if p_delta is null or p_delta not between -8 and 8 or nullif(trim(p_reference),'') is null or nullif(trim(p_reason),'') is null then raise exception 'Enter a valid shift, reference and reason';end if;
 if p_sheet is not null and (o.audience not in ('all',p_sheet) or not exists(select 1 from public.character_sheets where campaign_id=p_campaign and id=p_sheet)) then raise exception 'Not eligible';end if;
 sz=coalesce((o.body->>'clock_size')::int,4);val=coalesce((o.body->>'clock_value')::int,0);applied=greatest(0,least(sz,val+p_delta))-val;val=val+applied;
 participants=coalesce(o.body->'clock_participants','[]');if p_sheet is not null and applied>0 and not participants ? p_sheet then participants=participants||jsonb_build_array(p_sheet);end if;
 shifts=coalesce(o.body->'clock_shifts','[]')||jsonb_build_array(jsonb_build_object('delta',applied,'before',val-applied,'after',val,'at',clock_timestamp(),'eventScene',p_scene,'reference',left(p_reference,240),'reason',left(p_reason,4000)));
 completed=val=sz;consequences=coalesce(o.body->'clock_consequences','[]');
 rewarded=coalesce((o.body->>'clock_rewards_granted')::boolean,(o.body->>'clock_completed')::boolean,false);
 if completed and jsonb_array_length(participants)=0 then raise exception 'Choose an eligible contributing character before completing';end if;
 if completed and not rewarded then
  cred=greatest(0,least(10,coalesce((cfg->>'cred')::int,0)));
  consequences='[]'::jsonb;
  if cred>0 then consequences=consequences||jsonb_build_array(jsonb_build_object('type','cred','text','Cred award · '||cred||' Cred per contributor','count',1));end if;
  if coalesce(cfg->>'asset','')<>'' then consequences=consequences||jsonb_build_array(jsonb_build_object('type','asset','text','Equipment / asset award · '||(cfg->>'asset'),'count',1));end if;
  if coalesce(cfg->>'achievement','')<>'' then consequences=consequences||jsonb_build_array(jsonb_build_object('type','achievement','text','Personal achievement award · '||(cfg->>'achievement'),'count',1));end if;
  for payee in select jsonb_array_elements_text(participants) loop
   select body into sheet from public.character_sheets where campaign_id=p_campaign and id=payee for update;
   if sheet is null then raise exception 'Missing contributor';end if;
   if coalesce((sheet->>'stash')::int,0)+greatest(0,coalesce((sheet->>'cred')::int,0)+cred-4)>40 then raise exception 'Contributor stash capacity exceeded';end if;
   sheet=sheet||jsonb_build_object('cred',least(4,coalesce((sheet->>'cred')::int,0)+cred),'stash',coalesce((sheet->>'stash')::int,0)+greatest(0,coalesce((sheet->>'cred')::int,0)+cred-4));
   if payee=coalesce(p_sheet,participants->>0) and coalesce(cfg->>'asset','')<>'' then
    sheet=sheet||jsonb_build_object('asset_cards',coalesce(sheet->'asset_cards','[]'::jsonb)||jsonb_build_array(shadow_private.asset_card(jsonb_build_object('name',cfg->>'asset','duration','permanent'),'Venture '||(o.body->>'title'))));
   end if;
   if coalesce(cfg->>'achievement','')<>'' then
    reward=jsonb_build_object('venture',p_venture,'scene',p_scene,'title',o.body->>'title','achievement',cfg->>'achievement');
    sheet=sheet||jsonb_build_object('ventureAchievements',coalesce(sheet->'ventureAchievements','[]'::jsonb)||jsonb_build_array(reward));
   end if;
   update public.character_sheets set body=sheet where campaign_id=p_campaign and id=payee;
   if payee=p_sheet then paid=cred;end if;
  end loop;
  for effect in select value from jsonb_array_elements(coalesce(cfg->'effects','[]')) loop
   perform public.personal_tracker_step(p_campaign,gen_random_uuid(),effect->>'target',(effect->>'delta')::int,null,'Venture '||(o.body->>'title')||' completed');
   consequences=consequences||jsonb_build_array(jsonb_build_object('type','linked_shift','text','Linked clock shift · '||coalesce(effect->>'title',effect->>'target')||' '||(effect->>'delta'),'count',1));
  end loop;
  FOR effect IN SELECT value FROM jsonb_array_elements(coalesce(cfg->'awards','[]')) LOOP
   summary:=shadow_private.apply_direct_award(p_campaign,'venture:'||p_venture||':'||p_scene,effect,NULL,participants,coalesce(p_sheet,participants->>0));
   IF summary<>'' THEN consequences:=consequences||jsonb_build_array(jsonb_build_object('type','award','text',CASE WHEN effect->>'type' IN ('information','activate_quest','relationship') OR effect ? 'requires_info' AND nullif(effect->>'requires_info','') IS NOT NULL THEN 'Private consequence recorded' ELSE summary END,'count',1));END IF;
  END LOOP;
  if jsonb_array_length(consequences)=0 then consequences=jsonb_build_array(jsonb_build_object('type','completion','text','Complete the objective','count',1));end if;
  rewarded=true;
 end if;
 st=jsonb_build_object('clock_value',val,'clock_participants',participants,'clock_shifts',shifts,'clock_completed',completed,'clock_rewards_granted',rewarded,'clock_active',not completed,'clock_consequences',consequences);
 update public.venture_offers set body=body||st where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture;
 return st||jsonb_build_object('paid',paid);
end $function$
;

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
 IF after_value>=max_segments AND trim(coalesce(project->>'equipment',''))<>'' THEN b:=jsonb_set(b,'{asset_cards}',coalesce(b->'asset_cards','[]')||jsonb_build_array(shadow_private.asset_card(jsonb_build_object('name',project->>'equipment','duration','permanent','description',coalesce(project->>'consequence','')),'Long-term project')));END IF;
 b:=jsonb_set(b,'{downtime_projects}',coalesce(b->'downtime_projects','{}'));b:=jsonb_set(b,array['downtime_projects',p_target],project);
 result:=result||jsonb_build_object('ticks',after_value-old,'project',project);
when 'acquire_asset','craft' then
 IF length(p_target) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Item or asset name required'; END IF;
 IF p_activity='craft' AND NOT coalesce((opts->>'schematic')::boolean,false) THEN RAISE EXCEPTION 'GM must confirm schematic, materials and tools'; END IF;
 q:=greatest(0,coalesce(crew.quality,0)+case when p_critical then 2 when p_roll=6 then 1 when p_roll>=4 then 0 else -1 end+case when p_activity='craft' then boost+case when coalesce(crew.upgrades ? 'Workshop',false) then 1 else 0 end else 0 end);
 minq:=coalesce((opts->>'minimum_quality')::int,0);IF minq NOT BETWEEN 0 AND 10 THEN RAISE EXCEPTION 'Invalid minimum quality';END IF;
 IF q>=minq THEN
  b:=jsonb_set(b,'{asset_cards}',coalesce(b->'asset_cards','[]')||jsonb_build_array(shadow_private.asset_card(coalesce(opts->'asset_card','{}')||jsonb_build_object('id',p_id,'name',p_target,'quality',q,'duration',CASE WHEN p_activity='craft' THEN 'permanent' ELSE CASE WHEN opts->'asset_card'->>'duration' IN ('job','single_use','standby') THEN opts->'asset_card'->>'duration' ELSE 'job' END END),'Downtime '||p_episode)));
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


