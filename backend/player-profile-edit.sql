create or replace function shadow_private.save_player_profile(p_campaign uuid,p_sheet text,p_expected bigint,p_name text,p_alias text,p_notes text)
returns bigint
language plpgsql
security definer
set search_path to ''
as $function$
declare uid uuid:=auth.uid(); n bigint;
begin
 if uid is null or not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=uid and role='player') then raise exception 'Player membership required';end if;
 if p_sheet not in ('PC01','PC02','PC03') or length(trim(coalesce(p_name,''))) not between 1 and 80 or length(coalesce(p_alias,''))>80 or length(coalesce(p_notes,''))>4000 then raise exception 'Invalid profile details';end if;
 update public.character_sheets set body=body||jsonb_build_object('name',trim(p_name),'alias',trim(coalesce(p_alias,'')),'profile_notes',trim(coalesce(p_notes,'')))
 where campaign_id=p_campaign and id=p_sheet and owner_id=uid and revision=p_expected and coalesce(body->>'slot_reserved','false')<>'true' and coalesce(body->>'creation_reopened','false')<>'true'
 returning revision into n;
 if not found then raise exception 'Only your own confirmed character can be edited, or the sheet changed. Refresh before saving.';end if;
 return n;
end $function$;
revoke all on function shadow_private.save_player_profile(uuid,text,bigint,text,text,text) from public,anon;
grant execute on function shadow_private.save_player_profile(uuid,text,bigint,text,text,text) to authenticated;
create or replace function public.save_player_profile(p_campaign uuid,p_sheet text,p_expected bigint,p_name text,p_alias text,p_notes text)
returns bigint
language sql
set search_path to ''
as $function$ select shadow_private.save_player_profile(p_campaign,p_sheet,p_expected,p_name,p_alias,p_notes) $function$;
revoke all on function public.save_player_profile(uuid,text,bigint,text,text,text) from public,anon;
grant execute on function public.save_player_profile(uuid,text,bigint,text,text,text) to authenticated;