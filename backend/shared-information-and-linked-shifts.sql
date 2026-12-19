CREATE OR REPLACE FUNCTION shadow_private.apply_direct_award(p_campaign uuid,p_source text,p_award jsonb,p_owner text,p_participants jsonb,p_lead text)
RETURNS text LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE k text; typ text; recipient text; sheet text; targets jsonb; amount int; before_score int; target text; b jsonb; a jsonb; title text; ref text; req text; holder uuid; info jsonb; pending record; st jsonb; offer public.venture_offers%rowtype; vcfg jsonb; who text; clock_key text; cb jsonb; cfg jsonb; current_ticks int; next_ticks int;
BEGIN
 IF NOT shadow_private.venture_is_gm(p_campaign) THEN RAISE EXCEPTION 'GM required';END IF;
 typ:=p_award->>'type';recipient:=coalesce(p_award->>'recipient','owner');target:=p_award->>'target';amount:=coalesce((p_award->>'amount')::int,0);
 k:='direct-award:'||p_source||':'||coalesce(p_award->>'id',md5(p_award::text));
 IF EXISTS(SELECT 1 FROM public.gm_records WHERE campaign_id=p_campaign AND id=k AND body->>'status'='applied') THEN RETURN '';END IF;
 req:=nullif(p_award->>'requires_info','');
 -- Party-wide information is a single public campaign journal entry.
 -- Existing published plots also satisfy a reference-based prerequisite.
 
 IF req IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.reveals r WHERE r.campaign_id=p_campaign AND r.recipient IS NULL AND r.body->>'kind'='plot' AND (r.body->>'plotRef'=req OR r.body->>'infoRef'=req OR r.id=req)) AND NOT EXISTS(SELECT 1 FROM public.character_sheets s CROSS JOIN LATERAL jsonb_array_elements(coalesce(s.body->'personal_information','[]')) i WHERE s.campaign_id=p_campaign AND i->>'ref'=req AND (recipient='crew' OR typ IN ('faction','activate_quest','activate_clock','unlock_venture','shift_venture','shift_clock') OR (recipient='contributors' AND p_participants ? s.id) OR s.id=CASE recipient WHEN 'owner' THEN p_owner WHEN 'lead' THEN p_lead ELSE recipient END)) THEN
  INSERT INTO public.gm_records(campaign_id,id,body) VALUES(p_campaign,k,jsonb_build_object('status','pending','source',p_source,'award',p_award,'owner',p_owner,'participants',p_participants,'lead',p_lead)) ON CONFLICT DO NOTHING;
  RETURN 'Pending information prerequisite: '||req;
 END IF;
 -- Queue a linked venture shift until an eligible offer exists. Never bypass
 -- episode assignment, the unlock condition, or GM suspension.
 IF typ='shift_venture' THEN
  IF amount NOT IN (-5,-3,-2,-1,1,2,3,5) OR nullif(target,'') IS NULL THEN RAISE EXCEPTION 'Invalid venture shift';END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
  SELECT body INTO vcfg FROM public.venture_cards WHERE campaign_id=p_campaign AND id=target;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unknown venture';END IF;
  SELECT o.* INTO offer FROM public.venture_offers o JOIN public.venture_cycles c ON c.campaign_id=o.campaign_id AND c.scene=o.scene AND c.active WHERE o.campaign_id=p_campaign AND o.venture_id=target ORDER BY o.scene DESC LIMIT 1 FOR UPDATE OF o;
  IF (vcfg#>>'{clock,scope}'='campaign' AND EXISTS(SELECT 1 FROM public.venture_offers o WHERE o.campaign_id=p_campaign AND o.venture_id=target AND coalesce((o.body->>'clock_completed')::boolean,false))) OR (offer.scene IS NOT NULL AND coalesce((offer.body->>'clock_completed')::boolean,false)) THEN
   INSERT INTO public.gm_records(campaign_id,id,body) VALUES(p_campaign,k,jsonb_build_object('status','applied','source',p_source,'award',p_award,'note','Target already completed')) ON CONFLICT(campaign_id,id) DO UPDATE SET body=excluded.body;RETURN 'Venture already completed: '||target;
  END IF;
  who:=CASE WHEN offer.audience<>'all' THEN offer.audience WHEN recipient='owner' THEN p_owner WHEN recipient='lead' THEN p_lead ELSE recipient END;
  IF offer.scene IS NULL OR NOT coalesce((offer.body->>'clock_active')::boolean,true) OR (amount>0 AND (who IS NULL OR NOT EXISTS(SELECT 1 FROM public.character_sheets WHERE campaign_id=p_campaign AND id=who))) THEN
   INSERT INTO public.gm_records(campaign_id,id,body) VALUES(p_campaign,k,jsonb_build_object('status','pending','source',p_source,'award',p_award,'owner',p_owner,'participants',p_participants,'lead',p_lead)) ON CONFLICT DO NOTHING;
   RETURN 'Pending venture availability: '||target;
  END IF;
 END IF;
 INSERT INTO public.gm_records(campaign_id,id,body) VALUES(p_campaign,k,jsonb_build_object('status','applied','source',p_source,'award',p_award,'at',now())) ON CONFLICT(campaign_id,id) DO UPDATE SET body=excluded.body;
 targets:=CASE recipient WHEN 'contributors' THEN coalesce(p_participants,'[]') WHEN 'lead' THEN jsonb_build_array(p_lead) WHEN 'owner' THEN jsonb_build_array(p_owner) ELSE jsonb_build_array(recipient) END;
 IF typ='shift_venture' THEN
  PERFORM shadow_private.venture_apply_clock(p_campaign,offer.scene,target,CASE WHEN amount>0 THEN who ELSE NULL END,amount,'Linked consequence','Linked venture shift');
  RETURN 'Venture shift: '||target||' '||amount;
 ELSIF typ='shift_clock' THEN
  IF amount NOT IN (-5,-3,-2,-1,1,2,3,5) THEN RAISE EXCEPTION 'Invalid clock shift';END IF;
  clock_key:=split_part(target,':',2);
  IF target LIKE 'personal:%' THEN
   PERFORM public.personal_tracker_step(p_campaign,gen_random_uuid(),clock_key,amount,NULL,p_source);
  ELSIF target LIKE 'campaign:%' THEN
   SELECT body INTO st FROM public.gm_records WHERE campaign_id=p_campaign AND id='strategy-state';
   IF amount=-5 THEN RAISE EXCEPTION 'Campaign reduction maximum is three segments';END IF;
   IF NOT (st->'clocks' ? clock_key) THEN RAISE EXCEPTION 'Unknown campaign clock';END IF;
   IF (clock_key='FC13' AND st->>'phase'<>'returned') OR (clock_key='FC12' AND ((st->'clocks'->'FC01'->>'ticks')::int<12 OR st->'dependencies'->'JD02'->>'status' IS DISTINCT FROM 'met')) THEN RETURN 'Clock shift skipped: phase prerequisite not met';END IF;
   PERFORM public.strategy_step(p_campaign,gen_random_uuid(),'clock',clock_key,CASE WHEN coalesce((st->'clocks'->clock_key->>'active')::boolean,false) THEN amount::text ELSE 'stage:'||amount END,(st->>'day')::int,p_source,p_source);
  ELSIF target LIKE 'scene:%' THEN
   SELECT body INTO cfg FROM public.gm_records WHERE campaign_id=p_campaign AND id='tracker-config:'||target;
   SELECT body INTO cb FROM public.gm_records WHERE campaign_id=p_campaign AND id='clock:'||clock_key FOR UPDATE;
   IF cfg IS NULL THEN RAISE EXCEPTION 'Unknown scene clock';END IF;
   IF cb->>'ticks' IS NULL THEN RETURN 'Clock shift skipped: scene clock is inactive';END IF;
   current_ticks:=(cb->>'ticks')::int;next_ticks:=greatest((cfg->>'min')::int,least((cfg->>'max')::int,current_ticks+amount));
   UPDATE public.gm_records SET body=body||jsonb_build_object('ticks',next_ticks,'retainedTicks',next_ticks) WHERE campaign_id=p_campaign AND id='clock:'||clock_key;
   UPDATE public.reveals SET body=body||jsonb_build_object('text',next_ticks::text||'/'||(cfg->>'max'),'active',true,'updatedAt',now()) WHERE campaign_id=p_campaign AND id='clock:'||clock_key AND recipient IS NULL;
  ELSE RAISE EXCEPTION 'Invalid clock target';END IF;
  RETURN 'Clock shift: '||target||' '||amount;
 ELSIF typ='information' AND recipient='crew' THEN
  ref:=trim(coalesce(p_award->>'info_ref',''));title:=trim(coalesce(p_award->>'title',''));
  IF length(ref) NOT BETWEEN 1 AND 120 OR length(title) NOT BETWEEN 1 AND 120 OR length(trim(coalesce(p_award->>'text',''))) NOT BETWEEN 1 AND 4000 THEN RAISE EXCEPTION 'Information needs reference, title and description';END IF;
  INSERT INTO public.reveals(campaign_id,id,recipient,body) VALUES(p_campaign,'shared-information:'||ref,NULL,jsonb_build_object('kind','plot','plotRef',ref,'infoRef',ref,'informationType',coalesce(p_award->>'kind','rumour'),'title',title,'text',p_award->>'text','updatedAt',now(),'sharedInformation',true)) ON CONFLICT DO NOTHING;
  -- The reveal trigger handles pending prerequisites (including manually published plots).
  RETURN 'Party information: '||title;
 ELSIF typ='faction' THEN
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
  -- Claim completion before downstream consequences, so a circular link cannot repay this venture.
  UPDATE public.venture_offers SET body=body||jsonb_build_object('clock_value',val,'clock_participants',participants,'clock_completed',true,'clock_rewards_granted',true,'clock_active',false) WHERE campaign_id=p_campaign AND scene=p_scene AND venture_id=p_venture;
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
   IF summary<>'' THEN consequences:=consequences||jsonb_build_array(jsonb_build_object('type','award','text',CASE WHEN (effect->>'type'='information' AND coalesce(effect->>'recipient','owner')<>'crew') OR effect->>'type' IN ('activate_quest','relationship','shift_venture','shift_clock') OR effect ? 'requires_info' AND nullif(effect->>'requires_info','') IS NOT NULL THEN 'Private consequence recorded' ELSE summary END,'count',1));END IF;
  END LOOP;
  if jsonb_array_length(consequences)=0 then consequences=jsonb_build_array(jsonb_build_object('type','completion','text','Complete the objective','count',1));end if;
  rewarded=true;
 end if;
 st=jsonb_build_object('clock_value',val,'clock_participants',participants,'clock_shifts',shifts,'clock_completed',completed,'clock_rewards_granted',rewarded,'clock_active',not completed,'clock_consequences',consequences);
 update public.venture_offers set body=body||st where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture;
 return st||jsonb_build_object('paid',paid);
end $function$
;



CREATE OR REPLACE FUNCTION shadow_private.retry_linked_venture_awards() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE p record;
BEGIN
 FOR p IN SELECT g.campaign_id,g.body FROM public.gm_records g WHERE g.id LIKE 'direct-award:%' AND g.body->>'status'='pending' AND g.body->'award'->>'type'='shift_venture' AND EXISTS(SELECT 1 FROM new_offers n JOIN public.venture_cycles c ON c.campaign_id=n.campaign_id AND c.scene=n.scene AND c.active WHERE n.campaign_id=g.campaign_id AND n.venture_id=g.body->'award'->>'target' AND coalesce((n.body->>'clock_active')::boolean,true) AND NOT coalesce((n.body->>'clock_completed')::boolean,false)) ORDER BY g.id LOOP
  PERFORM shadow_private.apply_direct_award(p.campaign_id,p.body->>'source',p.body->'award',p.body->>'owner',p.body->'participants',p.body->>'lead');
 END LOOP;RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION shadow_private.retry_linked_venture_awards() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER retry_linked_venture_insert AFTER INSERT ON public.venture_offers REFERENCING NEW TABLE AS new_offers FOR EACH STATEMENT EXECUTE FUNCTION shadow_private.retry_linked_venture_awards();
CREATE TRIGGER retry_linked_venture_update AFTER UPDATE ON public.venture_offers REFERENCING NEW TABLE AS new_offers FOR EACH STATEMENT EXECUTE FUNCTION shadow_private.retry_linked_venture_awards();

CREATE OR REPLACE FUNCTION shadow_private.retry_shared_information_awards() RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE p record;
BEGIN
 IF NEW.recipient IS NOT NULL OR NEW.body->>'kind' IS DISTINCT FROM 'plot' THEN RETURN NEW;END IF;
 FOR p IN SELECT body FROM public.gm_records WHERE campaign_id=NEW.campaign_id AND id LIKE 'direct-award:%' AND body->>'status'='pending' AND body->'award'->>'requires_info' IN (NEW.id,NEW.body->>'plotRef',NEW.body->>'infoRef') ORDER BY id LOOP
  PERFORM shadow_private.apply_direct_award(NEW.campaign_id,p.body->>'source',p.body->'award',p.body->>'owner',p.body->'participants',p.body->>'lead');
 END LOOP;RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION shadow_private.retry_shared_information_awards() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER retry_shared_information_awards AFTER INSERT OR UPDATE ON public.reveals FOR EACH ROW EXECUTE FUNCTION shadow_private.retry_shared_information_awards();

-- The vault lead is a party-wide discovery from a shared venture.
UPDATE public.venture_cards
SET body=jsonb_set(body,'{clock,awards,0,recipient}','"crew"'::jsonb),
    original=jsonb_set(original,'{clock,awards,0,recipient}','"crew"'::jsonb)
WHERE id='V10-JAK-001' AND body#>>'{clock,awards,0,id}'='vault-lead-authenticated'
AND body#>>'{clock,awards,0,recipient}'='lead'
AND NOT EXISTS (SELECT 1 FROM public.venture_offers o WHERE o.campaign_id=venture_cards.campaign_id AND o.venture_id=venture_cards.id);
