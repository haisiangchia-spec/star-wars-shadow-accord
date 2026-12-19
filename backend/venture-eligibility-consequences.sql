CREATE OR REPLACE FUNCTION shadow_private.save_venture_card(p_campaign uuid, p_venture text, p_body jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare k text;
begin
 if not shadow_private.venture_is_gm(p_campaign) then raise exception 'GM required';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 if length(trim(coalesce(p_body->>'title',''))) not between 1 and 120 or length(trim(coalesce(p_body->>'description',''))) not between 1 and 4000 or coalesce(p_body->>'audience','') not in ('all','PC01','PC02','PC03') or coalesce(p_body->>'kind','') not in ('contract','story') or coalesce((p_body->>'tier')::integer,0) not between 1 and 3 or jsonb_typeof(p_body->'scenes') is distinct from 'array' then raise exception 'Invalid venture card';end if;
 for k in select jsonb_array_elements_text(p_body->'scenes') union select p_body->>'condition_scene' where coalesce(p_body->>'condition','')<>'' and coalesce(p_body->>'condition_scene','')<>'' loop
  if not exists(select 1 from public.gm_records g cross join lateral jsonb_array_elements(g.body->'episodes') e cross join lateral jsonb_array_elements(e->'scenes') s where g.campaign_id=p_campaign and g.id='pack' and s->>'id'=k) then raise exception 'Unknown scene';end if;
 end loop;
 if coalesce(p_body#>>'{clock,scope}','') not in ('campaign','downtime') or not exists(select 1 from public.venture_cards v where v.campaign_id=p_campaign and v.id=p_venture and v.body#>>'{clock,size}'=p_body#>>'{clock,size}' and (v.body#>>'{clock,scope}'=p_body#>>'{clock,scope}' or not exists(select 1 from public.venture_offers o where o.campaign_id=p_campaign and o.venture_id=p_venture))) or coalesce((p_body#>>'{clock,cred}')::int,-1) not between 0 and 10 then raise exception 'Invalid venture clock or repeatability already in use';end if;
 p_body=shadow_private.venture_episode_assignments(p_campaign,p_body);
 update public.venture_cards set body=p_body where campaign_id=p_campaign and id=p_venture;
 if not found then raise exception 'Unknown venture';end if;
 -- Amend player-facing copy only; eligibility and mechanics are frozen for the current activation.
 update public.venture_offers o set body=(o.body-ARRAY['actions','days','risk','kind','tier'])||jsonb_build_object('title',p_body->>'title','description',p_body->>'description','hub',p_body->>'hub') where o.campaign_id=p_campaign and o.venture_id=p_venture and exists(select 1 from public.venture_cycles c where c.campaign_id=o.campaign_id and c.scene=o.scene and c.active);
end $function$;

CREATE OR REPLACE FUNCTION shadow_private.venture_public(p jsonb)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$select jsonb_build_object('title',p->>'title','description',p->>'description','hub',p->>'hub','audience',p->>'audience')$function$;

CREATE OR REPLACE FUNCTION shadow_private.venture_apply_clock(p_campaign uuid, p_scene text, p_venture text, p_sheet text, p_delta integer, p_reference text, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.venture_offers%rowtype; cfg jsonb; st jsonb; participants jsonb; shifts jsonb; consequences jsonb; val int; sz int; applied int; cred int; payee text; sheet jsonb; reward jsonb; effect jsonb; completed boolean; rewarded boolean; paid int=0;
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
   reward=jsonb_build_object('venture',p_venture,'scene',p_scene,'title',o.body->>'title','cred',cred,'asset',case when payee=coalesce(p_sheet,participants->>0) then coalesce(cfg->>'asset','') else '' end,'achievement',coalesce(cfg->>'achievement',''));
   update public.character_sheets set body=sheet||jsonb_build_object('cred',least(4,coalesce((sheet->>'cred')::int,0)+cred),'stash',coalesce((sheet->>'stash')::int,0)+greatest(0,coalesce((sheet->>'cred')::int,0)+cred-4),'ventureRewards',coalesce(sheet->'ventureRewards','[]')||jsonb_build_array(reward)) where campaign_id=p_campaign and id=payee;
   if payee=p_sheet then paid=cred;end if;
  end loop;
  for effect in select value from jsonb_array_elements(coalesce(cfg->'effects','[]')) loop
   perform public.personal_tracker_step(p_campaign,gen_random_uuid(),effect->>'target',(effect->>'delta')::int,null,'Venture '||(o.body->>'title')||' completed');
   consequences=consequences||jsonb_build_array(jsonb_build_object('type','linked_shift','text','Linked clock shift · '||coalesce(effect->>'title',effect->>'target')||' '||(effect->>'delta'),'count',1));
  end loop;
  if jsonb_array_length(consequences)=0 then consequences=jsonb_build_array(jsonb_build_object('type','completion','text','Complete the objective','count',1));end if;
  rewarded=true;
 end if;
 st=jsonb_build_object('clock_value',val,'clock_participants',participants,'clock_shifts',shifts,'clock_completed',completed,'clock_rewards_granted',rewarded,'clock_active',not completed,'clock_consequences',consequences);
 update public.venture_offers set body=body||st where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture;
 return st||jsonb_build_object('paid',paid);
end $function$;

update public.venture_offers set body=body-ARRAY['actions','days','risk','kind','tier'] where body ?| ARRAY['actions','days','risk','kind','tier'];