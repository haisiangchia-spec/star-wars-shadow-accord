alter table public.crew_state add column if not exists disabled_modules jsonb not null default '{}'::jsonb, add column if not exists upgrade_boxes integer not null default 0 check(upgrade_boxes>=0), add column if not exists abilities jsonb not null default '["Snatch ’n’ Grab"]'::jsonb;
create or replace function public.ship_upgrade(p_campaign uuid,p_id uuid,p_op text,p_target text default '',p_module text default '',p_boxes integer default 1,p_reason text default '') returns jsonb language plpgsql security invoker set search_path='' as $$
declare s public.crew_state%rowtype; r jsonb; q integer; cap integer; price integer:=0; advance boolean:=false; stash_reward integer:=0; slots integer; item text;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
if p_id is null or length(trim(coalesce(p_reason,'')))=0 then raise exception 'Transaction ID and reason required';end if;
-- Match existing downtime lock order (characters before crew).
perform 1 from public.character_sheets where campaign_id=p_campaign order by id for update;
select * into s from public.crew_state where campaign_id=p_campaign for update;
if not found then raise exception 'Crew missing';end if;
select body into r from public.gm_records where campaign_id=p_campaign and id='ship-upgrade:'||p_id::text;
if found then return r;end if;
q=case p_target when 'engines' then s.engines when 'hull' then s.hull when 'comms' then s.comms when 'weapons' then s.weapons else null end;
cap=case p_target when 'engines' then 4 when 'hull' then 2 when 'comms' then 4 when 'weapons' then 3 else null end;
item=trim(coalesce(p_module,''));
case p_op
when 'advance_system' then
if q is null or q>=cap then raise exception 'Invalid system or maximum reached';end if;
advance=true;
case p_target when 'engines' then s.engines=q+1;when 'hull' then s.hull=q+1;when 'comms' then s.comms=q+1;when 'weapons' then s.weapons=q+1;end case;
when 'advance_quality' then
if s.quality>=3 then raise exception 'Maximum crew quality';end if;
s.quality=s.quality+1;price=4*s.quality;advance=true;
when 'advance_boxes' then s.upgrade_boxes=s.upgrade_boxes+2;advance=true;
when 'advance_ability' then
if item='' or length(item)>100 or s.abilities ? item then raise exception 'Invalid or duplicate ability';end if;
s.abilities=s.abilities||jsonb_build_array(item);advance=true;
when 'buy_module','install_module' then
if q is null or item='' or length(item)>100 or p_boxes is null or p_boxes not between 1 and 2 then raise exception 'Invalid module';end if;
if exists(select 1 from jsonb_each(s.modules) m where m.value ? item) then raise exception 'Module already installed';end if;
slots=jsonb_array_length(coalesce(s.modules->p_target,'[]'::jsonb));
if slots+p_boxes>q then raise exception 'Insufficient system capacity';end if;
if p_op='buy_module' then price=3*q*p_boxes;else if s.upgrade_boxes<p_boxes then raise exception 'Insufficient upgrade boxes';end if;s.upgrade_boxes=s.upgrade_boxes-p_boxes;end if;
s.modules=jsonb_set(s.modules,array[p_target],coalesce(s.modules->p_target,'[]'::jsonb)||jsonb_build_array(item)||case when p_boxes=2 then jsonb_build_array(item||' [second box]') else '[]'::jsonb end);
when 'buy_upgrade','install_upgrade' then
if item='' or length(item)>100 or p_boxes is null or p_boxes not between 1 and 2 or s.upgrades ? item then raise exception 'Invalid or duplicate upgrade';end if;
if p_op='buy_upgrade' then price=6*p_boxes;else if s.upgrade_boxes<p_boxes then raise exception 'Insufficient upgrade boxes';end if;s.upgrade_boxes=s.upgrade_boxes-p_boxes;end if;
s.upgrades=s.upgrades||jsonb_build_array(item);
when 'disable','temporary_restore','restore' then
if q is null or not (coalesce(s.modules->p_target,'[]'::jsonb) ? item) then raise exception 'Installed module required';end if;
if p_op='disable' then s.disabled_modules=jsonb_set(s.disabled_modules,array[item],'"disabled"'::jsonb,true);
elsif p_op='temporary_restore' then if s.disabled_modules->>item is distinct from 'disabled' then raise exception 'Module is not disabled';end if;s.disabled_modules=jsonb_set(s.disabled_modules,array[item],'"temporary"'::jsonb,true);
else if not (s.disabled_modules ? item) then raise exception 'Module is already operational';end if;s.disabled_modules=s.disabled_modules-item;end if;
when 'expire_temporary' then
select coalesce(jsonb_object_agg(key,case when value='"temporary"'::jsonb then '"disabled"'::jsonb else value end),'{}'::jsonb) into s.disabled_modules from jsonb_each(s.disabled_modules);
else raise exception 'Unknown operation';
end case;
if advance then
if s.xp<8 then raise exception 'Requires 8 crew XP';end if;
s.xp=s.xp-8;stash_reward=s.quality+2;
if exists(select 1 from public.character_sheets where campaign_id=p_campaign and coalesce((body->>'stash')::integer,0)+stash_reward>40) then raise exception 'Resolve stash capacity before advancement';end if;
update public.character_sheets set body=jsonb_set(body,'{stash}',to_jsonb(coalesce((body->>'stash')::integer,0)+stash_reward),true) where campaign_id=p_campaign;
end if;
if s.cred<price then raise exception 'Insufficient crew Cred';end if;
update public.crew_state set engines=s.engines,hull=s.hull,comms=s.comms,weapons=s.weapons,quality=s.quality,xp=s.xp,cred=s.cred-price,modules=s.modules,upgrades=s.upgrades,abilities=s.abilities,upgrade_boxes=s.upgrade_boxes,disabled_modules=s.disabled_modules,revision=revision+1 where campaign_id=p_campaign returning * into s;
r=jsonb_build_object('operation',p_op,'price',price,'stash_per_pc',stash_reward,'state',to_jsonb(s),'reason',p_reason);
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'ship-upgrade:'||p_id::text,r);
insert into public.crew_events(campaign_id,id,actor,operation,detail) values(p_campaign,p_id,auth.uid(),p_op,left(concat(p_target,' ',item,' ',p_reason),500));
return r;
end $$;
revoke all on function public.ship_upgrade(uuid,uuid,text,text,text,integer,text) from public,anon,authenticated;
grant execute on function public.ship_upgrade(uuid,uuid,text,text,text,integer,text) to authenticated;