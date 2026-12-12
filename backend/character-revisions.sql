alter table public.character_sheets add column revision bigint not null default 0;
create or replace function public.bump_sheet_revision() returns trigger language plpgsql security invoker set search_path='' as $$ begin new.revision=old.revision+1;return new;end $$;
create trigger sheet_revision before update on public.character_sheets for each row execute function public.bump_sheet_revision();
create or replace function public.save_character_revision(p_campaign uuid,p_sheet text,p_expected bigint,p_body jsonb,p_owner uuid default null) returns bigint language plpgsql security invoker set search_path='' as $$
declare n bigint;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
if jsonb_typeof(p_body)<>'object' then raise exception 'Invalid sheet';end if;
if p_owner is not null and not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=p_owner and role='player') then raise exception 'Owner must be a campaign player';end if;
update public.character_sheets set body=p_body,owner_id=p_owner where campaign_id=p_campaign and id=p_sheet and revision=p_expected returning revision into n;
if not found then raise exception 'Sheet changed since loading. Refresh and reapply edits; nothing saved.';end if;
return n;
end $$;
revoke all on function public.save_character_revision(uuid,text,bigint,jsonb,uuid) from public,anon,authenticated;
grant execute on function public.save_character_revision(uuid,text,bigint,jsonb,uuid) to authenticated;