CREATE OR REPLACE FUNCTION shadow_private.reserve_pc_slot(p_campaign uuid, p_sheet text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare uid uuid:=auth.uid(); st jsonb;
begin
 if uid is null or not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=uid and role='player') then raise exception 'Player membership required'; end if;
 if p_sheet not in ('PC01','PC02','PC03') then raise exception 'Invalid protagonist slot'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':onboarding',0));
 select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';
 if st is null or st->>'day'<>'0' then raise exception 'Character creation closed; contact GM'; end if;
 if exists(select 1 from public.character_sheets where campaign_id=p_campaign and owner_id=uid) then raise exception 'You already have a character slot'; end if;
 update public.character_sheets set owner_id=uid,body=body||jsonb_build_object('slot_reserved',true)
 where campaign_id=p_campaign and id=p_sheet and owner_id is null and (revision=0 or body->>'creation_reopened'='true');
 if not found then raise exception 'This character slot is no longer available'; end if;
end $function$;

CREATE OR REPLACE FUNCTION public.claim_starting_character(p_campaign uuid, p_user uuid, p_sheet text, p_concept text, p_name text, p_alias text, p_actions jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare c jsonb;b jsonb;st jsonb;a text;n integer;total integer:=0;f jsonb;
begin
perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':onboarding',0));
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=p_user and role='player') then raise exception 'Player membership required';end if;
select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';
if st is null or st->>'day'<>'0' then raise exception 'Character creation closed; contact GM';end if;
if exists(select 1 from public.character_sheets where campaign_id=p_campaign and owner_id=p_user and not (id=p_sheet and coalesce(body->>'slot_reserved','false')='true')) then raise exception 'You already have a character';end if;
select body into c from public.starting_concepts where id=p_concept;
if c is null or c->>'template'<>p_sheet then raise exception 'Invalid concept';end if;
if length(trim(coalesce(p_name,''))) not between 1 and 80 or length(coalesce(p_alias,''))>80 or jsonb_typeof(p_actions) is distinct from 'object' then raise exception 'Invalid character details';end if;
f=case c->>'playbook' when 'Muscle' then '{"Scrap":2,"Command":1}'::jsonb when 'Speaker' then '{"Consort":2,"Command":1}'::jsonb else '{"Helm":2,"Rig":1}'::jsonb end;
for a in select jsonb_object_keys(p_actions) loop if a not in ('Doctor','Hack','Rig','Study','Helm','Scramble','Scrap','Skulk','Attune','Command','Consort','Sway') then raise exception 'Invalid action';end if;end loop;
foreach a in array array['Doctor','Hack','Rig','Study','Helm','Scramble','Scrap','Skulk','Attune','Command','Consort','Sway'] loop
if coalesce(p_actions->>a,'0') !~ '^[012]$' then raise exception 'Invalid action rating';end if;n=coalesce((p_actions->>a)::integer,0);if n<coalesce((f->>a)::integer,0) then raise exception 'Fixed action minimum';end if;total=total+n;end loop;
if total<>7 then raise exception 'Exactly seven action dots required';end if;
update public.character_sheets set owner_id=p_user,body=(body-'slot_reserved'-'creation_reopened')||jsonb_build_object('name',trim(p_name),'alias',trim(coalesce(p_alias,'')),'concept_id',p_concept,'species',c->>'species','gender','male','archetype',c->>'archetype','playbook',c->>'playbook','heritage',c->>'heritage','background',c->>'background','vice',c->>'vice','actions',p_actions,'abilities',jsonb_build_array(c->>'starting',c->>'ability')) where campaign_id=p_campaign and id=p_sheet and ((owner_id is null and (revision=0 or body->>'creation_reopened'='true')) or (owner_id=p_user and body->>'slot_reserved'='true')) returning body into b;
if not found then raise exception 'Template already claimed or modified';end if;return b;end $function$;

create or replace function public.reopen_character_creation(p_campaign uuid,p_sheet text,p_expected bigint)
returns bigint
language plpgsql
set search_path to ''
as $function$
declare st jsonb; n bigint;
begin
 if auth.uid() is null or not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
 if p_sheet not in ('PC01','PC02','PC03') then raise exception 'Invalid protagonist slot';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':onboarding',0));
 select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';
 if st is null or st->>'day'<>'0' then raise exception 'Character creation cannot be reopened after Session 0';end if;
 update public.character_sheets set body=(body-'slot_reserved')||jsonb_build_object('creation_reopened',true)||case when owner_id is not null then jsonb_build_object('slot_reserved',true) else '{}'::jsonb end
 where campaign_id=p_campaign and id=p_sheet and revision=p_expected and nullif(body->>'concept_id','') is not null and coalesce(body->>'creation_reopened','false')<>'true'
 returning revision into n;
 if not found then raise exception 'Character is not confirmed or the sheet changed. Refresh and try again.';end if;
 return n;
end $function$;
revoke all on function public.reopen_character_creation(uuid,text,bigint) from public,anon;
grant execute on function public.reopen_character_creation(uuid,text,bigint) to authenticated;