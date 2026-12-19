-- Migrate any legacy reward ledgers without crediting currency a second time.
update public.character_sheets s set body=(s.body-'ventureRewards')||jsonb_build_object(
 'equipment',coalesce(s.body->'equipment','[]'::jsonb)||coalesce((select jsonb_agg(r->>'asset') from jsonb_array_elements(s.body->'ventureRewards') r where coalesce(r->>'asset','')<>''),'[]'::jsonb),
 'ventureAchievements',coalesce(s.body->'ventureAchievements','[]'::jsonb)||coalesce((select jsonb_agg(r-ARRAY['asset','cred']) from jsonb_array_elements(s.body->'ventureRewards') r where coalesce(r->>'achievement','')<>''),'[]'::jsonb)
) where jsonb_typeof(s.body->'ventureRewards')='array';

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
   sheet=sheet||jsonb_build_object('cred',least(4,coalesce((sheet->>'cred')::int,0)+cred),'stash',coalesce((sheet->>'stash')::int,0)+greatest(0,coalesce((sheet->>'cred')::int,0)+cred-4));
   if payee=coalesce(p_sheet,participants->>0) and coalesce(cfg->>'asset','')<>'' then
    sheet=sheet||jsonb_build_object('equipment',coalesce(sheet->'equipment','[]'::jsonb)||jsonb_build_array(cfg->>'asset'));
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
  if jsonb_array_length(consequences)=0 then consequences=jsonb_build_array(jsonb_build_object('type','completion','text','Complete the objective','count',1));end if;
  rewarded=true;
 end if;
 st=jsonb_build_object('clock_value',val,'clock_participants',participants,'clock_shifts',shifts,'clock_completed',completed,'clock_rewards_granted',rewarded,'clock_active',not completed,'clock_consequences',consequences);
 update public.venture_offers set body=body||st where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture;
 return st||jsonb_build_object('paid',paid);
end $function$;
CREATE OR REPLACE FUNCTION shadow_private.save_player_profile(p_campaign uuid, p_sheet text, p_expected bigint, p_name text, p_alias text, p_notes text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare uid uuid:=auth.uid(); n bigint;
begin
 if uid is null or not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=uid and role='player') then raise exception 'Player membership required';end if;
 if p_sheet not in ('PC01','PC02','PC03') or length(trim(coalesce(p_name,''))) not between 1 and 80 or length(coalesce(p_alias,''))>80 or length(coalesce(p_notes,''))>4000 then raise exception 'Invalid profile details';end if;
 update public.character_sheets set body=body||jsonb_build_object('profile_notes',trim(coalesce(p_notes,'')))
 where campaign_id=p_campaign and id=p_sheet and owner_id=uid and revision=p_expected and coalesce(body->>'name','')=trim(p_name) and coalesce(body->>'alias','')=trim(coalesce(p_alias,'')) and coalesce(body->>'slot_reserved','false')<>'true' and coalesce(body->>'creation_reopened','false')<>'true'
 returning revision into n;
 if not found then raise exception 'Only your own confirmed character can be edited, or the sheet changed. Refresh before saving.';end if;
 return n;
end $function$;

CREATE OR REPLACE FUNCTION shadow_private.my_npc_relationships(p_campaign uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select coalesce(jsonb_agg(jsonb_build_object('sheet',s.id,'npc',r.body->>'npc','trust',(r.body->>'trust')::integer)), '[]'::jsonb)
 from public.gm_records r
 join public.character_sheets s on s.campaign_id=r.campaign_id and s.id=r.body->>'sheet'
 where r.campaign_id=p_campaign and r.id like 'relationship:%'
 and s.owner_id=auth.uid()
 and exists(select 1 from public.memberships m where m.campaign_id=p_campaign and m.user_id=auth.uid() and m.role='player')
 and exists(select 1 from public.reveals v where v.campaign_id=p_campaign and v.recipient is null and v.id='npc-profile:'||(r.body->>'npc'))
$function$;