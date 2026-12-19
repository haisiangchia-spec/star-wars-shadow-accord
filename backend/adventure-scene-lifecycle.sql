-- Explicit scene starts, not publication or browsing, control the episode lifecycle.
CREATE OR REPLACE FUNCTION shadow_private.venture_close_on_episode_start()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 RETURN new;
END $$;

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
 AND coalesce((s.body->>'trauma')::int,0) BETWEEN 1 AND 3
 AND NOT EXISTS(SELECT 1 FROM public.downtime_events e WHERE e.campaign_id=p_campaign AND e.episode=ep AND e.sheet_id=s.id AND e.activity='vice');
 RETURN jsonb_build_object('episode',ep,'pending',pending,'penalties',penalties);
END $$;
CREATE OR REPLACE FUNCTION public.adventure_intro_preview(p_campaign uuid,p_episode text)
RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $$ SELECT shadow_private.adventure_intro_preview(p_campaign,p_episode) $$;

-- The explicit start record is idempotent and each transition commits as one transaction.
CREATE OR REPLACE FUNCTION shadow_private.start_adventure_scene(p_campaign uuid,p_episode text,p_scene text,p_expected jsonb,p_trauma jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE ep jsonb; sc jsonb; heading text; ord int; final_scene text; key text; marker text; prior jsonb; preview jsonb; penalty jsonb; condition text; b jsonb; n int; result jsonb;
BEGIN
 IF NOT shadow_private.venture_is_gm(p_campaign) THEN RAISE EXCEPTION 'GM required';END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 SELECT e INTO ep FROM public.gm_records g CROSS JOIN LATERAL jsonb_array_elements(g.body->'episodes') e WHERE g.campaign_id=p_campaign AND g.id='pack' AND e->>'id'=p_episode;
 IF ep IS NULL THEN RAISE EXCEPTION 'Unknown episode'; END IF;
 IF p_scene='intro' THEN ord:=0;heading:='Episode introduction';
 ELSIF p_scene='resolution' THEN ord:=jsonb_array_length(ep->'scenes')+1;heading:='Episode resolution';
 ELSE SELECT e,i::int INTO sc,ord FROM jsonb_array_elements(ep->'scenes') WITH ORDINALITY AS x(e,i) WHERE e->>'id'=p_scene;
 IF sc IS NULL THEN RAISE EXCEPTION 'Unknown scene';END IF;heading:=sc->>'title';END IF;
 key:='adventure-start:'||p_episode||':'||p_scene;
 SELECT body INTO prior FROM public.gm_records WHERE campaign_id=p_campaign AND id=key;
 IF FOUND THEN RETURN prior||jsonb_build_object('already',true);END IF;
 IF EXISTS(SELECT 1 FROM public.gm_records g WHERE g.campaign_id=p_campaign AND g.id LIKE 'adventure-start:%' AND g.body->>'episode'>p_episode) THEN RAISE EXCEPTION 'A later episode has already started';END IF;
 IF p_scene<>'intro' AND NOT EXISTS(SELECT 1 FROM public.gm_records WHERE campaign_id=p_campaign AND id='adventure-start:'||p_episode||':intro') THEN RAISE EXCEPTION 'Start the episode introduction first';END IF;
 IF p_scene NOT IN ('intro','resolution') AND EXISTS(SELECT 1 FROM public.gm_records WHERE campaign_id=p_campaign AND id='adventure-start:'||p_episode||':resolution') THEN RAISE EXCEPTION 'Episode resolution already started';END IF;
 result:=jsonb_build_object('episode',p_episode,'scene',p_scene,'order',ord,'title',heading,'startedAt',now());
 IF p_scene='intro' THEN
  preview:=shadow_private.adventure_intro_preview(p_campaign,p_episode);
  IF preview IS DISTINCT FROM p_expected THEN RAISE EXCEPTION 'Downtime changed; reopen the confirmation to review current effects';END IF;
  IF (preview->>'pending')::int>0 THEN RAISE EXCEPTION 'Resolve or cancel all pending downtime and venture requests first';END IF;
  IF preview->>'episode' IS NOT NULL THEN
   FOR penalty IN SELECT value FROM jsonb_array_elements(preview->'penalties') LOOP
    SELECT body INTO b FROM public.character_sheets WHERE campaign_id=p_campaign AND id=penalty->>'sheet_id' FOR UPDATE;
    n:=coalesce((b->>'stress')::int,0)+coalesce((b->>'trauma')::int,0);
    IF n>=9 THEN
     condition:=trim(coalesce(p_trauma->>(penalty->>'sheet_id'),''));
     IF length(condition) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Select a new Trauma condition for %',penalty->>'name';END IF;
     n:=coalesce((b->>'trauma')::int,0)+1;
     IF coalesce(b->'trauma_conditions','[]'::jsonb) ? condition THEN RAISE EXCEPTION 'Select a different Trauma condition for %',penalty->>'name';END IF;
     b:=b||jsonb_build_object('stress',0,'trauma',n,'trauma_conditions',coalesce(b->'trauma_conditions','[]'::jsonb)||jsonb_build_array(condition),'retirement_required',n>=4);
    ELSE b:=jsonb_set(b,'{stress}',to_jsonb(n)); END IF;
    UPDATE public.character_sheets SET body=b WHERE campaign_id=p_campaign AND id=penalty->>'sheet_id';
   END LOOP;
   INSERT INTO public.gm_records(campaign_id,id,body) VALUES(p_campaign,'vice-settlement:'||(preview->>'episode'),preview||jsonb_build_object('appliedAt',now(),'trauma_conditions',coalesce(p_trauma,'{}'::jsonb),'next_episode',p_episode));
  END IF;
  UPDATE public.downtime_intervals SET status='closed' WHERE campaign_id=p_campaign AND status='open' AND episode<p_episode;
  UPDATE public.venture_cycles SET active=false WHERE campaign_id=p_campaign AND active AND episode<p_episode;
  INSERT INTO public.gm_records(campaign_id,id,body) VALUES(p_campaign,'venture-episode-start:'||p_episode,jsonb_build_object('episode',p_episode,'startedAt',now())) ON CONFLICT DO NOTHING;
 ELSIF p_scene='resolution' THEN
  IF EXISTS(SELECT 1 FROM public.downtime_intervals WHERE campaign_id=p_campaign AND status='open' AND episode<>p_episode) THEN RAISE EXCEPTION 'Close prior downtime via episode introduction first';END IF;
  final_scene:=ep->'scenes'->-1->>'id';
  IF final_scene IS NULL THEN RAISE EXCEPTION 'No episode scenes';END IF;
  result:=result||jsonb_build_object('downtime',shadow_private.activate_scene_ventures(p_campaign,final_scene));
 END IF;
 INSERT INTO public.gm_records(campaign_id,id,body) VALUES(p_campaign,key,result);
 marker:='adventure-open:'||p_episode||':'||p_scene;
 INSERT INTO public.reveals(campaign_id,id,recipient,body) VALUES(p_campaign,marker,NULL,jsonb_build_object('kind','adventure-scene-start','episode',p_episode,'scene',p_scene,'order',ord,'title',heading,'updatedAt',now())) ON CONFLICT(campaign_id,id) DO NOTHING;
 RETURN result;
END $$;
CREATE OR REPLACE FUNCTION public.start_adventure_scene(p_campaign uuid,p_episode text,p_scene text,p_expected jsonb,p_trauma jsonb)
RETURNS jsonb LANGUAGE sql SET search_path='' AS $$ SELECT shadow_private.start_adventure_scene(p_campaign,p_episode,p_scene,p_expected,p_trauma) $$;
REVOKE ALL ON FUNCTION public.adventure_intro_preview(uuid,text),shadow_private.adventure_intro_preview(uuid,text),public.start_adventure_scene(uuid,text,text,jsonb,jsonb),shadow_private.start_adventure_scene(uuid,text,text,jsonb,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.adventure_intro_preview(uuid,text),shadow_private.adventure_intro_preview(uuid,text),public.start_adventure_scene(uuid,text,text,jsonb,jsonb),shadow_private.start_adventure_scene(uuid,text,text,jsonb,jsonb) TO authenticated;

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

