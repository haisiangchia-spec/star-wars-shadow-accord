-- Existing relationship records remain authoritative. Only the owning player
-- receives the numeric trust value, never descriptions, GM notes or history.
create schema if not exists shadow_private;
revoke all on schema shadow_private from public;
grant usage on schema shadow_private to authenticated;

create or replace function shadow_private.my_npc_relationships(p_campaign uuid)
returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('npc',r.body->>'npc','trust',(r.body->>'trust')::integer)), '[]'::jsonb)
 from public.gm_records r
 join public.character_sheets s on s.campaign_id=r.campaign_id and s.id=r.body->>'sheet'
 where r.campaign_id=p_campaign and r.id like 'relationship:%'
 and s.owner_id=auth.uid()
 and exists(select 1 from public.memberships m where m.campaign_id=p_campaign and m.user_id=auth.uid() and m.role='player')
 and exists(select 1 from public.reveals v where v.campaign_id=p_campaign and v.recipient is null and v.id='npc-profile:'||(r.body->>'npc'))
$$;
revoke all on function shadow_private.my_npc_relationships(uuid) from public,anon,authenticated;
grant execute on function shadow_private.my_npc_relationships(uuid) to authenticated;
create or replace function public.my_npc_relationships(p_campaign uuid)
returns jsonb language sql stable security invoker set search_path='' as $$ select shadow_private.my_npc_relationships(p_campaign) $$;
revoke all on function public.my_npc_relationships(uuid) from public,anon,authenticated;
grant execute on function public.my_npc_relationships(uuid) to authenticated;

-- One transaction writes all edited PC scores and preserves prior history.
create or replace function public.save_npc_relationships(p_campaign uuid,p_npc text,p_changes jsonb)
returns void language plpgsql security invoker set search_path='' as $$
declare x jsonb; old jsonb; k text; slot text; score integer; prev integer; day integer; seen text[]:='{}';
begin
 if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
 if jsonb_typeof(p_changes) is distinct from 'array' then raise exception 'Invalid changes'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
 if not exists(select 1 from public.gm_records r cross join lateral jsonb_array_elements(r.body->'npcs') n where r.campaign_id=p_campaign and r.id='pack' and n->>'id'=p_npc) then raise exception 'Unknown NPC'; end if;
 select (body->>'day')::integer into day from public.gm_records where campaign_id=p_campaign and id='strategy-state';
 if day is null then raise exception 'Campaign not initialized'; end if;
 for x in select value from jsonb_array_elements(p_changes) loop
  slot=x->>'sheet'; if slot is null or slot=any(seen) or not exists(select 1 from public.character_sheets where campaign_id=p_campaign and id=slot) then raise exception 'Invalid PC slot'; end if;
  seen=array_append(seen,slot);score=(x->>'trust')::integer;
  if score is null or score not between -2 and 2 then raise exception 'Trust must be -2 to +2'; end if;
  k='relationship:'||slot||':'||p_npc;old=null;
  select body into old from public.gm_records where campaign_id=p_campaign and id=k for update;
  prev=coalesce((old->>'trust')::integer,0);
  if (x->>'expected')::integer is distinct from prev then raise exception 'Relationship changed elsewhere; reopen the card'; end if;
  if score<>prev then
   insert into public.gm_records(campaign_id,id,body) values(p_campaign,k,
    jsonb_build_object('sheet',slot,'npc',p_npc,'trust',score,'day',day,'description',coalesce(old->>'description',''),'history',coalesce(old->'history','[]'::jsonb)||jsonb_build_array(jsonb_build_object('day',day,'previous',prev,'delta',score-prev,'reason','GM edited NPC card'))))
    on conflict(campaign_id,id) do update set body=excluded.body;
  end if;
 end loop;
end $$;
revoke all on function public.save_npc_relationships(uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.save_npc_relationships(uuid,text,jsonb) to authenticated;

-- Reserve a slot as soon as the player chooses a protagonist, without finalizing
-- the character's details. Existing unique owner index prevents double claims.
create or replace function shadow_private.reserve_pc_slot(p_campaign uuid,p_sheet text)
returns void language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); st jsonb;
begin
 if uid is null or not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=uid and role='player') then raise exception 'Player membership required'; end if;
 if p_sheet not in ('PC01','PC02','PC03') then raise exception 'Invalid protagonist slot'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':onboarding',0));
 select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';
 if st is null or st->>'day'<>'0' or st->>'revision'<>'0' then raise exception 'Character creation closed; contact GM'; end if;
 if exists(select 1 from public.character_sheets where campaign_id=p_campaign and owner_id=uid) then raise exception 'You already have a character slot'; end if;
 update public.character_sheets set owner_id=uid,body=body||jsonb_build_object('slot_reserved',true)
 where campaign_id=p_campaign and id=p_sheet and owner_id is null and revision=0;
 if not found then raise exception 'This character slot is no longer available'; end if;
end $$;
revoke all on function shadow_private.reserve_pc_slot(uuid,text) from public,anon,authenticated;
grant execute on function shadow_private.reserve_pc_slot(uuid,text) to authenticated;
create or replace function public.reserve_pc_slot(p_campaign uuid,p_sheet text)
returns void language sql security invoker set search_path='' as $$ select shadow_private.reserve_pc_slot(p_campaign,p_sheet) $$;
revoke all on function public.reserve_pc_slot(uuid,text) from public,anon,authenticated;
grant execute on function public.reserve_pc_slot(uuid,text) to authenticated;

create or replace function public.claim_starting_character(p_campaign uuid,p_user uuid,p_sheet text,p_concept text,p_name text,p_alias text,p_actions jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare c jsonb;b jsonb;st jsonb;a text;n integer;total integer:=0;f jsonb;
begin
perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':onboarding',0));
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=p_user and role='player') then raise exception 'Player membership required';end if;
select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';
if st is null or st->>'day'<>'0' or st->>'revision'<>'0' then raise exception 'Character creation closed; contact GM';end if;
if exists(select 1 from public.character_sheets where campaign_id=p_campaign and owner_id=p_user and not (id=p_sheet and coalesce(body->>'slot_reserved','false')='true')) then raise exception 'You already have a character';end if;
select body into c from public.starting_concepts where id=p_concept;
if c is null or c->>'template'<>p_sheet then raise exception 'Invalid concept';end if;
if length(trim(coalesce(p_name,''))) not between 1 and 80 or length(coalesce(p_alias,''))>80 or jsonb_typeof(p_actions) is distinct from 'object' then raise exception 'Invalid character details';end if;
f=case c->>'playbook' when 'Muscle' then '{"Scrap":2,"Command":1}'::jsonb when 'Speaker' then '{"Consort":2,"Command":1}'::jsonb else '{"Helm":2,"Rig":1}'::jsonb end;
for a in select jsonb_object_keys(p_actions) loop if a not in ('Doctor','Hack','Rig','Study','Helm','Scramble','Scrap','Skulk','Attune','Command','Consort','Sway') then raise exception 'Invalid action';end if;end loop;
foreach a in array array['Doctor','Hack','Rig','Study','Helm','Scramble','Scrap','Skulk','Attune','Command','Consort','Sway'] loop
if coalesce(p_actions->>a,'0') !~ '^[012]$' then raise exception 'Invalid action rating';end if;n=coalesce((p_actions->>a)::integer,0);if n<coalesce((f->>a)::integer,0) then raise exception 'Fixed action minimum';end if;total=total+n;end loop;
if total<>7 then raise exception 'Exactly seven action dots required';end if;
update public.character_sheets set owner_id=p_user,body=(body-'slot_reserved')||jsonb_build_object('name',trim(p_name),'alias',trim(coalesce(p_alias,'')),'concept_id',p_concept,'species',c->>'species','gender','male','archetype',c->>'archetype','playbook',c->>'playbook','heritage',c->>'heritage','background',c->>'background','vice',c->>'vice','actions',p_actions,'abilities',jsonb_build_array(c->>'starting',c->>'ability')) where campaign_id=p_campaign and id=p_sheet and ((owner_id is null and revision=0) or (owner_id=p_user and body->>'slot_reserved'='true')) returning body into b;
if not found then raise exception 'Template already claimed or modified';end if;return b;end $$;
revoke all on function public.claim_starting_character(uuid,uuid,text,text,text,text,jsonb) from public,anon,authenticated;grant execute on function public.claim_starting_character(uuid,uuid,text,text,text,text,jsonb) to service_role;
