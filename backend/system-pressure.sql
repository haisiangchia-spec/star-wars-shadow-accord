create table public.system_pressure(campaign_id uuid references public.campaigns on delete cascade, system text not null check(length(trim(system)) between 1 and 100), heat integer not null default 0 check(heat between 0 and 7), wanted integer not null default 0 check(wanted between 0 and 4), reduction integer not null default 0 check(reduction between 0 and 7), primary key(campaign_id,system));
alter table public.system_pressure enable row level security;
grant select,insert,update on public.system_pressure to authenticated;
create policy pressure_read on public.system_pressure for select to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=system_pressure.campaign_id and m.user_id=auth.uid()));
create policy pressure_insert on public.system_pressure for insert to authenticated with check(exists(select 1 from public.memberships m where m.campaign_id=system_pressure.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create policy pressure_update on public.system_pressure for update to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=system_pressure.campaign_id and m.user_id=auth.uid() and m.role='gm')) with check(exists(select 1 from public.memberships m where m.campaign_id=system_pressure.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create or replace function public.pressure_change(p_campaign uuid,p_id uuid,p_system text,p_op text,p_amount integer,p_reason text default '',p_current text default '') returns jsonb language plpgsql security invoker set search_path='' as $$
declare s public.system_pressure%rowtype; r jsonb; h integer; w integer; t integer;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
if length(trim(p_system)) not between 1 and 100 or p_amount is null then raise exception 'Invalid system or amount'; end if;
perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':pressure:'||p_id::text,0));
insert into public.system_pressure(campaign_id,system) values(p_campaign,trim(p_system)) on conflict do nothing;
select * into s from public.system_pressure where campaign_id=p_campaign and system=trim(p_system) for update;
select body into r from public.gm_records where campaign_id=p_campaign and id='pressure:'||p_id::text;
if found then return r; end if;
h=s.heat; w=s.wanted; t=s.reduction;
case p_op
when 'heat' then
if p_amount not between 0 and 30 then raise exception 'Invalid heat'; end if;
h=h+p_amount;
w=least(4,w+h/8); h=h%8;
when 'lay_low' then
if trim(p_current)='' or lower(trim(p_current))=lower(trim(p_system)) then raise exception 'Lay low requires a different current system'; end if;
if p_amount not in (1,2,3,5) then raise exception 'Invalid reduction progress'; end if;
h=greatest(0,h-2);
if w>0 then t=t+p_amount;if t>=8 then w=w-1;t=0;end if;end if;
when 'clear' then
if p_amount<>0 then raise exception 'Invalid clear'; end if;h=0;w=0;t=0;
else raise exception 'Unknown pressure operation';
end case;
update public.system_pressure set heat=h,wanted=w,reduction=t where campaign_id=p_campaign and system=s.system;
r=jsonb_build_object('system',s.system,'operation',p_op,'heat',h,'wanted',w,'reduction',t,'previous_heat',s.heat,'previous_wanted',s.wanted,'reason',p_reason,'warship_review',w=4);
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'pressure:'||p_id::text,r);
return r;
end $$;
revoke all on function public.pressure_change(uuid,uuid,text,text,integer,text,text) from public,anon,authenticated;
grant execute on function public.pressure_change(uuid,uuid,text,text,integer,text,text) to authenticated;
create table public.faction_status(campaign_id uuid references public.campaigns on delete cascade,faction text not null,status integer not null default 0 check(status between -3 and 3),primary key(campaign_id,faction));
alter table public.faction_status enable row level security;
grant select,insert,update on public.faction_status to authenticated;
create policy faction_gm on public.faction_status for all to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=faction_status.campaign_id and m.user_id=auth.uid() and m.role='gm')) with check(exists(select 1 from public.memberships m where m.campaign_id=faction_status.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create or replace function public.change_faction_status(p_campaign uuid,p_id uuid,p_faction text,p_delta integer,p_reason text) returns jsonb language plpgsql security invoker set search_path='' as $$
declare n integer; r jsonb;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
if p_delta not in (-2,-1,1,2) or length(trim(p_faction)) not between 1 and 100 or length(trim(p_reason))=0 then raise exception 'Faction, delta and reason required'; end if;
insert into public.faction_status(campaign_id,faction) values(p_campaign,trim(p_faction)) on conflict do nothing;
select status into n from public.faction_status where campaign_id=p_campaign and faction=trim(p_faction) for update;
select body into r from public.gm_records where campaign_id=p_campaign and id='faction-event:'||p_id::text;if found then return r;end if;
r=jsonb_build_object('faction',trim(p_faction),'previous',n,'status',greatest(-3,least(3,n+p_delta)),'reason',p_reason);
update public.faction_status set status=(r->>'status')::integer where campaign_id=p_campaign and faction=trim(p_faction);
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'faction-event:'||p_id::text,r);return r;
end $$;
revoke all on function public.change_faction_status(uuid,uuid,text,integer,text) from public,anon,authenticated;
grant execute on function public.change_faction_status(uuid,uuid,text,integer,text) to authenticated;
create or replace function public.resolve_downtime(p_campaign uuid,p_episode text,p_id uuid,p_sheet text,p_activity text,p_target text default '',p_roll integer default null,p_critical boolean default false,p_paid boolean default false) returns jsonb language plpgsql security invoker set search_path='' as $$
declare b jsonb; n integer; cost integer; result jsonb; ticks integer; old integer; key text; st text; restricted boolean:=false;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
select status into st from public.downtime_intervals where campaign_id=p_campaign and episode=p_episode for update;
if not found then raise exception 'Interval not found'; end if;
select e.result into result from public.downtime_events e where campaign_id=p_campaign and id=p_id;
if found then return result; end if;
if st<>'open' then raise exception 'Interval closed'; end if;
select body into b from public.character_sheets where campaign_id=p_campaign and id=p_sheet for update;
if not found then raise exception 'Character missing'; end if;
select count(*) into n from public.downtime_events where campaign_id=p_campaign and episode=p_episode and sheet_id=p_sheet and not paid and not coalesce((downtime_events.result->>'restricted')::boolean,false);
if n>=2 and not p_paid then
if p_activity not in ('acquire_asset','lay_low') or not (coalesce(b->'abilities','[]'::jsonb) ? 'Air of Respectability') or exists(select 1 from public.downtime_events e where e.campaign_id=p_campaign and e.episode=p_episode and e.sheet_id=p_sheet and coalesce((e.result->>'restricted')::boolean,false)) then raise exception 'Free activities exhausted'; end if;
restricted:=true;
end if;
cost=case when p_paid then 1 else 0 end;
if coalesce((b->>'cred')::integer,0)<cost then raise exception 'Insufficient personal Cred'; end if;
b=jsonb_set(b,'{cred}',to_jsonb(coalesce((b->>'cred')::integer,0)-cost));
if p_activity in ('vice','recover','project','acquire_asset','lay_low') and (p_roll is null or p_roll not between 1 and 6 or (p_critical and p_roll<>6)) then raise exception 'Valid physical roll required'; end if;
ticks=case when p_critical then 5 when p_roll=6 then 3 when p_roll>=4 then 2 else 1 end;
result=jsonb_build_object('activity',p_activity,'paid',p_paid,'cost',cost,'restricted',restricted);
case p_activity
when 'vice' then
old=coalesce((b->>'stress')::integer,0);
b=jsonb_set(b,'{stress}',to_jsonb(greatest(0,old-p_roll)));
result=result||jsonb_build_object('stress_recovered',least(old,p_roll),'overindulgence',p_roll>old);
when 'train' then
if p_target not in ('Insight','Prowess','Resolve','Playbook') then raise exception 'Invalid XP track'; end if;
if exists(select 1 from public.downtime_events where campaign_id=p_campaign and episode=p_episode and sheet_id=p_sheet and activity='train' and target=p_target) then raise exception 'Track already trained this interval'; end if;
b=jsonb_set(b,'{xp_tracks}',coalesce(b->'xp_tracks','{}'::jsonb));
old=coalesce((b->'xp_tracks'->>p_target)::integer,0);
b=jsonb_set(b,array['xp_tracks',p_target],to_jsonb(old+case when p_target='Prowess' then 2 else 1 end));
result=result||jsonb_build_object('track',p_target,'xp',old+case when p_target='Prowess' then 2 else 1 end);
when 'recover' then
if exists(select 1 from jsonb_array_elements(coalesce(b->'harm','[]'::jsonb)) h where jsonb_typeof(h)<>'object') then raise exception 'Convert legacy harm to structured harm first'; end if;
b=jsonb_set(b,'{harm}',(select coalesce(jsonb_agg(h),'[]'::jsonb) from jsonb_array_elements(coalesce(b->'harm','[]'::jsonb)) h where (h->>'level')::integer<>1));
old=coalesce((b->>'healing')::integer,0);
b=jsonb_set(b,'{healing}',to_jsonb(old+ticks));
result=result||jsonb_build_object('ticks',ticks,'healing_total',old+ticks,'gm_review',old+ticks>=6);
when 'project' then
if length(trim(p_target)) not between 1 and 100 then raise exception 'Project name required'; end if;
b=jsonb_set(b,'{projects}',coalesce(b->'projects','{}'::jsonb));
old=coalesce((b->'projects'->>p_target)::integer,0);
b=jsonb_set(b,array['projects',p_target],to_jsonb(old+ticks));
result=result||jsonb_build_object('ticks',ticks,'project_total',old+ticks);
when 'acquire_asset' then
if length(trim(p_target)) not between 1 and 100 then raise exception 'Asset description required'; end if;
result=result||jsonb_build_object('asset',p_target,'quality_relative_to_crew',case when p_critical then 2 when p_roll=6 then 1 when p_roll>=4 then 0 else -1 end,'gm_review',true,'favors_owed',coalesce(b->'abilities','[]'::jsonb) ? 'Favors Owed');
when 'lay_low' then
if length(trim(p_target)) not between 1 and 100 then raise exception 'Target system required'; end if;
if position('|' in p_target)=0 then raise exception 'Enter target system | current system'; end if;
result=result||public.pressure_change(p_campaign,p_id,trim(split_part(p_target,'|',1)),'lay_low',ticks,'Downtime '||p_episode,trim(split_part(p_target,'|',2)))||jsonb_build_object('favors_owed',coalesce(b->'abilities','[]'::jsonb) ? 'Favors Owed');
when 'side_job' then
if not (coalesce(b->'abilities','[]'::jsonb) ? 'Side Job') then raise exception 'Side Job ability required'; end if;
if coalesce((b->>'cred')::integer,0)>=4 then raise exception 'Personal Cred full; allocate existing Cred first'; end if;
b=jsonb_set(b,'{cred}',to_jsonb(coalesce((b->>'cred')::integer,0)+1));
result=result||jsonb_build_object('cred_earned',1);
when 'repair' then
perform public.crew_change(p_campaign,p_id,'repair',p_target,1,'Downtime '||p_episode||' '||p_sheet);
result=result||jsonb_build_object('system',p_target,'crew_cred_cost',1);
else raise exception 'Unsupported activity';
end case;
update public.character_sheets set body=b where campaign_id=p_campaign and id=p_sheet;
insert into public.downtime_events(campaign_id,episode,id,sheet_id,activity,target,roll,critical,paid,result) values(p_campaign,p_episode,p_id,p_sheet,p_activity,p_target,p_roll,p_critical,p_paid,result);
return result;
end $$;
revoke all on function public.resolve_downtime(uuid,text,uuid,text,text,text,integer,boolean,boolean) from public,anon,authenticated;
grant execute on function public.resolve_downtime(uuid,text,uuid,text,text,text,integer,boolean,boolean) to authenticated;