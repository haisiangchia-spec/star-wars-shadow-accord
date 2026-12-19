CREATE OR REPLACE FUNCTION shadow_private.venture_apply_clock(p_campaign uuid, p_scene text, p_venture text, p_sheet text, p_delta integer, p_reference text, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.venture_offers%rowtype; cfg jsonb; st jsonb; participants jsonb; shifts jsonb; consequences jsonb; val int; sz int; applied int; cred int; payee text; sheet jsonb; reward jsonb; effect jsonb; completed boolean; rewarded boolean; award_text text; paid int=0;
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
  award_text=concat_ws(' · ',case when cred>0 then cred||' Cred per contributor' end,nullif(cfg->>'asset',''),nullif(cfg->>'achievement',''));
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
   award_text=concat_ws(' · ',award_text,(effect->>'title')||' '||(effect->>'delta'));
  end loop;
  consequences=jsonb_build_array(jsonb_build_object('text',coalesce(nullif(award_text,''),'Venture completed'),'count',1));
  rewarded=true;
 end if;
 st=jsonb_build_object('clock_value',val,'clock_participants',participants,'clock_shifts',shifts,'clock_completed',completed,'clock_rewards_granted',rewarded,'clock_active',not completed,'clock_consequences',consequences);
 update public.venture_offers set body=body||st where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture;
 return st||jsonb_build_object('paid',paid);
end $function$;

CREATE OR REPLACE FUNCTION shadow_private.venture_clock_snapshot(p_campaign uuid, p_venture text, p_scene text, p_body jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
select shadow_private.venture_public(p_body)||jsonb_build_object('clock_scope',coalesce(p_body#>>'{clock,scope}','downtime'),'clock_size',coalesce((p_body#>>'{clock,size}')::int,4),'clock_published',coalesce((p_body#>>'{clock,published}')::boolean,true),'clock_active',true,'clock_value',0,'clock_shifts',jsonb_build_array(jsonb_build_object('activated',true,'delta',0,'reference',p_scene,'reason','Episode downtime opened')),'clock_consequences','[]'::jsonb,'clock_completed',false,'clock_rewards_granted',false,'clock_participants','[]'::jsonb)
||coalesce((select jsonb_build_object('clock_value',o.body->'clock_value','clock_shifts',o.body->'clock_shifts','clock_consequences',o.body->'clock_consequences','clock_completed',o.body->'clock_completed','clock_rewards_granted',coalesce(o.body->'clock_rewards_granted',o.body->'clock_completed','false'::jsonb),'clock_participants',o.body->'clock_participants') from public.venture_offers o where o.campaign_id=p_campaign and o.venture_id=p_venture and p_body#>>'{clock,scope}'='campaign' and o.body ? 'clock_value' order by o.scene desc limit 1),'{}'::jsonb)
||jsonb_build_object('clock_active',not coalesce((select (o.body->>'clock_completed')::boolean from public.venture_offers o where o.campaign_id=p_campaign and o.venture_id=p_venture and p_body#>>'{clock,scope}'='campaign' order by o.scene desc limit 1),false))
$function$;

CREATE OR REPLACE FUNCTION shadow_private.venture_manual_event(p_campaign uuid,p_scene text,p_venture text,p_id uuid,p_action text,p_sheet text,p_delta integer,p_reference text,p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
declare o public.venture_offers%rowtype; r jsonb; history jsonb; item jsonb; current_body jsonb; prior_value integer; after_value integer; before_active boolean; after_active boolean; completed boolean; marker text;
begin
 if not shadow_private.venture_is_gm(p_campaign) then raise exception 'GM required';end if;
 if p_id is null or p_action not in ('activate','shift') or nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Enter a valid manual clock event and reason';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 marker='venture-manual-event:'||p_id::text;
 select body into r from public.gm_records where campaign_id=p_campaign and id=marker;if found then return r;end if;
 select * into o from public.venture_offers where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture for update;
 if not found or not exists(select 1 from public.venture_cycles where campaign_id=p_campaign and scene=p_scene and active) then raise exception 'Venture is not eligible in the current downtime';end if;
 if coalesce((o.body->>'clock_completed')::boolean,false) then raise exception 'Venture is completed';end if;
 prior_value=coalesce((o.body->>'clock_value')::int,0);before_active=coalesce((o.body->>'clock_active')::boolean,true);
 if p_action='activate' then
  if before_active then raise exception 'Venture is already active';end if;
  history=coalesce(o.body->'clock_shifts','[]'::jsonb)||jsonb_build_array(jsonb_build_object('activated',true,'delta',0,'before',prior_value,'after',prior_value,'at',clock_timestamp()));
  current_body=o.body||jsonb_build_object('clock_active',true);
 else
  if p_delta is null or p_delta=0 or p_delta not between -8 and 8 then raise exception 'Enter a nonzero valid shift';end if;
  r=shadow_private.venture_apply_clock(p_campaign,p_scene,p_venture,p_sheet,p_delta,coalesce(nullif(trim(p_reference),''),'Manual progress'),p_reason);
  select body into current_body from public.venture_offers where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture;
  if (current_body->>'clock_value')::integer=prior_value then raise exception 'No change to clock progress';end if;
  history=current_body->'clock_shifts';
 end if;
 after_value=(current_body->>'clock_value')::integer;
 after_active=coalesce((current_body->>'clock_active')::boolean,true);
 completed=coalesce((current_body->>'clock_completed')::boolean,false);
 item=(history->-1)||jsonb_build_object('manual',true,'manualId',p_id::text,'eventScene',p_scene,'activated',p_action='activate','reference',left(coalesce(trim(p_reference),''),240),'reason',left(trim(p_reason),4000),'before',prior_value,'after',after_value,'delta',after_value-prior_value,'activeBefore',before_active,'activeAfter',after_active,'completedAfter',completed,'participantsBefore',coalesce(o.body->'clock_participants','[]'::jsonb));
 history=(history-(-1))||jsonb_build_array(item);
 current_body=current_body||jsonb_build_object('clock_shifts',history);
 update public.venture_offers set body=current_body where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture;
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,marker,jsonb_build_object('venture',p_venture,'scene',p_scene,'record',item));
 return current_body;
end $function$;
revoke all on function shadow_private.venture_manual_event(uuid,text,text,uuid,text,text,integer,text,text) from public,anon;
grant execute on function shadow_private.venture_manual_event(uuid,text,text,uuid,text,text,integer,text,text) to authenticated;
CREATE OR REPLACE FUNCTION public.venture_manual_event(p_campaign uuid,p_scene text,p_venture text,p_id uuid,p_action text,p_sheet text,p_delta integer,p_reference text,p_reason text)
RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $function$
select shadow_private.venture_manual_event(p_campaign,p_scene,p_venture,p_id,p_action,p_sheet,p_delta,p_reference,p_reason)
$function$;
revoke all on function public.venture_manual_event(uuid,text,text,uuid,text,text,integer,text,text) from public,anon;
grant execute on function public.venture_manual_event(uuid,text,text,uuid,text,text,integer,text,text) to authenticated;

CREATE OR REPLACE FUNCTION public.venture_clock_adjust(p_campaign uuid, p_scene text, p_venture text, p_sheet text, p_delta integer, p_reference text, p_reason text)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$select shadow_private.venture_manual_event(p_campaign,p_scene,p_venture,gen_random_uuid(),'shift',p_sheet,p_delta,p_reference,p_reason)$function$;

CREATE OR REPLACE FUNCTION shadow_private.venture_rollback_manual(p_campaign uuid,p_scene text,p_venture text,p_manual_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
declare o public.venture_offers%rowtype; history jsonb; item jsonb; current_body jsonb; marker text; rewarded boolean;
begin
 if not shadow_private.venture_is_gm(p_campaign) then raise exception 'GM required';end if;
 if p_manual_id is null then raise exception 'Record ID required';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 select * into o from public.venture_offers where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture for update;
 if not found or not exists(select 1 from public.venture_cycles where campaign_id=p_campaign and scene=p_scene and active) then raise exception 'Only the current downtime can be rolled back';end if;
 history=coalesce(o.body->'clock_shifts','[]'::jsonb);item=history->-1;
 if item is null or not coalesce((item->>'manual')::boolean,false) or item->>'manualId' is distinct from p_manual_id::text or item->>'eventScene' is distinct from p_scene then raise exception 'Only the latest manual clock change in this downtime can be rolled back';end if;
 if (o.body->>'clock_value')::integer is distinct from (item->>'after')::integer or coalesce((o.body->>'clock_active')::boolean,true) is distinct from (item->>'activeAfter')::boolean or coalesce((o.body->>'clock_completed')::boolean,false) is distinct from (item->>'completedAfter')::boolean then raise exception 'Venture state has changed since this record';end if;
 if coalesce((item->>'activated')::boolean,false) and exists(select 1 from public.venture_attempts where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture and status<>'resolved') then raise exception 'Resolve outstanding attempts before undoing activation';end if;
 rewarded=coalesce((o.body->>'clock_rewards_granted')::boolean,(o.body->>'clock_completed')::boolean,false);
 current_body=o.body||jsonb_build_object('clock_shifts',history-(-1),'clock_value',(item->>'before')::integer,'clock_active',(item->>'activeBefore')::boolean,'clock_completed',false,'clock_participants',item->'participantsBefore','clock_rewards_granted',rewarded);
 update public.venture_offers set body=current_body where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture;
 marker='venture-manual-rollback:'||p_manual_id::text;
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,marker,jsonb_build_object('venture',p_venture,'scene',p_scene,'record',item,'rolledBackAt',clock_timestamp()));
 return current_body;
end $function$;
revoke all on function shadow_private.venture_rollback_manual(uuid,text,text,uuid) from public,anon;
grant execute on function shadow_private.venture_rollback_manual(uuid,text,text,uuid) to authenticated;
CREATE OR REPLACE FUNCTION public.venture_rollback_manual(p_campaign uuid,p_scene text,p_venture text,p_manual_id uuid)
RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $function$
select shadow_private.venture_rollback_manual(p_campaign,p_scene,p_venture,p_manual_id)
$function$;
revoke all on function public.venture_rollback_manual(uuid,text,text,uuid) from public,anon;
grant execute on function public.venture_rollback_manual(uuid,text,text,uuid) to authenticated;