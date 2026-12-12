create table public.downtime_intervals(
 campaign_id uuid not null references public.campaigns on delete cascade,
 episode text not null check(episode ~ '^E(0[1-9]|10)$'),
 status text not null default 'open' check(status in ('open','closed')),
 primary key(campaign_id,episode)
);
create unique index downtime_one_open on public.downtime_intervals(campaign_id) where status='open';
create table public.downtime_events(
 campaign_id uuid not null, episode text not null, id uuid not null,
 sheet_id text not null, activity text not null, target text not null default '',
 roll integer, critical boolean not null default false, paid boolean not null default false,
 result jsonb not null, created_at timestamptz not null default now(),
 primary key(campaign_id,id),
 foreign key(campaign_id,episode) references public.downtime_intervals,
 foreign key(campaign_id,sheet_id) references public.character_sheets(campaign_id,id)
);
alter table public.downtime_intervals enable row level security;
alter table public.downtime_events enable row level security;
revoke all on public.downtime_intervals,public.downtime_events from anon,authenticated;
grant select,insert,update on public.downtime_intervals to authenticated;
grant select,insert on public.downtime_events to authenticated;
create policy dt_gm on public.downtime_intervals for all to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=downtime_intervals.campaign_id and m.user_id=auth.uid() and m.role='gm')) with check(exists(select 1 from public.memberships m where m.campaign_id=downtime_intervals.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create policy dt_events_gm on public.downtime_events for all to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=downtime_events.campaign_id and m.user_id=auth.uid() and m.role='gm')) with check(exists(select 1 from public.memberships m where m.campaign_id=downtime_events.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create index dt_events_sheet on public.downtime_events(campaign_id,sheet_id,episode);
create function public.resolve_downtime(p_campaign uuid,p_episode text,p_id uuid,p_sheet text,p_activity text,p_target text default '',p_roll integer default null,p_critical boolean default false,p_paid boolean default false) returns jsonb language plpgsql security invoker set search_path='' as $$
declare b jsonb; n integer; cost integer; result jsonb; ticks integer; old integer; key text; st text;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
select status into st from public.downtime_intervals where campaign_id=p_campaign and episode=p_episode for update;
if not found then raise exception 'Interval not found'; end if;
select e.result into result from public.downtime_events e where campaign_id=p_campaign and id=p_id;
if found then return result; end if;
if st<>'open' then raise exception 'Interval closed'; end if;
select body into b from public.character_sheets where campaign_id=p_campaign and id=p_sheet for update;
if not found then raise exception 'Character missing'; end if;
select count(*) into n from public.downtime_events where campaign_id=p_campaign and episode=p_episode and sheet_id=p_sheet and not paid;
if n>=2 and not p_paid then raise exception 'Free activities exhausted'; end if;
cost=case when p_paid then 1 else 0 end;
if coalesce((b->>'cred')::integer,0)<cost then raise exception 'Insufficient personal Cred'; end if;
b=jsonb_set(b,'{cred}',to_jsonb(coalesce((b->>'cred')::integer,0)-cost));
if p_activity in ('vice','recover','project') and (p_roll is null or p_roll not between 1 and 6 or (p_critical and p_roll<>6)) then raise exception 'Valid physical roll required'; end if;
ticks=case when p_critical then 5 when p_roll=6 then 3 when p_roll>=4 then 2 else 1 end;
result=jsonb_build_object('activity',p_activity,'paid',p_paid,'cost',cost);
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
b=jsonb_set(b,array['xp_tracks',p_target],to_jsonb(old+1));
result=result||jsonb_build_object('track',p_target,'xp',old+1);
when 'recover' then
old=coalesce((b->>'healing')::integer,0);
b=jsonb_set(b,'{healing}',to_jsonb(old+ticks));
result=result||jsonb_build_object('ticks',ticks,'healing_total',old+ticks,'gm_review',old+ticks>=4);
when 'project' then
if length(trim(p_target)) not between 1 and 100 then raise exception 'Project name required'; end if;
b=jsonb_set(b,'{projects}',coalesce(b->'projects','{}'::jsonb));
old=coalesce((b->'projects'->>p_target)::integer,0);
b=jsonb_set(b,array['projects',p_target],to_jsonb(old+ticks));
result=result||jsonb_build_object('ticks',ticks,'project_total',old+ticks);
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