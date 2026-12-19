-- Close both activity systems together, including automatic closure when an episode starts.
CREATE OR REPLACE FUNCTION shadow_private.venture_close_on_episode_start()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE ep text;
BEGIN
 ep:=new.body->>'episode';
 IF new.recipient IS NOT NULL OR coalesce(new.body->>'kind','') NOT IN ('crawl','episode','scene') OR ep IS NULL OR ep !~ '^E(0[1-9]|10)$' THEN RETURN new; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(new.campaign_id::text||':ventures',0));
 INSERT INTO public.gm_records(campaign_id,id,body) VALUES(new.campaign_id,'venture-episode-start:'||ep,jsonb_build_object('episode',ep,'startedAt',now())) ON CONFLICT DO NOTHING;
 UPDATE public.downtime_intervals SET status='closed' WHERE campaign_id=new.campaign_id AND status='open' AND episode<ep;
 UPDATE public.venture_cycles SET active=false WHERE campaign_id=new.campaign_id AND active AND episode<ep;
 RETURN new;
END $$;
CREATE OR REPLACE FUNCTION shadow_private.guard_downtime_closure()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF old.status='open' AND new.status='closed' THEN
  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(new.campaign_id::text||':ventures',0));
  IF EXISTS(SELECT 1 FROM public.downtime_requests WHERE campaign_id=new.campaign_id AND episode=new.episode AND status='pending') THEN RAISE EXCEPTION 'Resolve or cancel pending downtime requests before ending downtime'; END IF;
  IF EXISTS(SELECT 1 FROM public.venture_attempts a JOIN public.venture_cycles c ON c.campaign_id=a.campaign_id AND c.scene=a.scene WHERE c.campaign_id=new.campaign_id AND c.episode=new.episode AND a.status<>'resolved') THEN RAISE EXCEPTION 'Resolve pending ventures before ending downtime'; END IF;
 END IF;
 RETURN new;
END $$;
REVOKE ALL ON FUNCTION shadow_private.guard_downtime_closure() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER guard_downtime_closure BEFORE UPDATE OF status ON public.downtime_intervals FOR EACH ROW EXECUTE FUNCTION shadow_private.guard_downtime_closure();
