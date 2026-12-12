create table public.venture_runs(
 campaign_id uuid not null, episode text not null, sheet_id text not null,
 id uuid not null, opportunity text not null, tier integer not null check(tier between 1 and 3),
 status text not null default 'committed' check(status in ('committed','rolled','resolved')),
 pool integer not null check(pool between 0 and 12), value integer check(value between 1 and 6), critical boolean not null default false,
 source text check(source in ('physical','digital')), net_cred integer, complication text, created_at timestamptz not null default now(),
 primary key(campaign_id,id), unique(campaign_id,episode,sheet_id),
 foreign key(campaign_id,episode) references public.downtime_intervals,
 foreign key(campaign_id,sheet_id) references public.character_sheets(campaign_id,id),
 check(not critical or (pool>=2 and value=6))
);
alter table public.venture_runs enable row level security;
revoke all on public.venture_runs from anon,authenticated;
grant select,insert,update on public.venture_runs to authenticated;
create policy venture_read on public.venture_runs for select to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=venture_runs.campaign_id and m.user_id=auth.uid() and (m.role='gm' or exists(select 1 from public.character_sheets s where s.campaign_id=venture_runs.campaign_id and s.id=venture_runs.sheet_id and s.owner_id=auth.uid()))));
create policy venture_insert on public.venture_runs for insert to authenticated with check(exists(select 1 from public.memberships m where m.campaign_id=venture_runs.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create policy venture_update on public.venture_runs for update to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=venture_runs.campaign_id and m.user_id=auth.uid() and m.role='gm')) with check(exists(select 1 from public.memberships m where m.campaign_id=venture_runs.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create function public.venture_step(p_campaign uuid,p_id uuid,p_op text,p_episode text default '',p_sheet text default '',p_opportunity text default '',p_tier integer default 1,p_pool integer default 0,p_value integer default null,p_critical boolean default false,p_source text default 'physical',p_complication text default '') returns public.venture_runs language plpgsql security invoker set search_path='' as $$
declare r public.venture_runs%rowtype; b jsonb; delta integer; st text;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
if p_op='commit' then
select status into st from public.downtime_intervals where campaign_id=p_campaign and episode=p_episode for update;
if not found or st<>'open' then raise exception 'Open interval required'; end if;
select * into r from public.venture_runs where campaign_id=p_campaign and id=p_id;
if found then return r; end if;
if length(trim(p_opportunity)) not between 1 and 120 then raise exception 'Opportunity required'; end if;
select body into b from public.character_sheets where campaign_id=p_campaign and id=p_sheet for update;
if not found then raise exception 'Character missing'; end if;
insert into public.venture_runs(campaign_id,episode,sheet_id,id,opportunity,tier,pool) values(p_campaign,p_episode,p_sheet,p_id,p_opportunity,p_tier,p_pool) returning * into r;
return r;
end if;
select * into r from public.venture_runs where campaign_id=p_campaign and id=p_id for update;
if not found then raise exception 'Venture missing'; end if;
if p_op='roll' then
if r.status<>'committed' then return r; end if;
if p_value is null or p_value not between 1 and 6 or (p_critical and (r.pool<2 or p_value<>6)) then raise exception 'Invalid result'; end if;
update public.venture_runs set status='rolled',value=p_value,critical=p_critical,source=p_source where campaign_id=p_campaign and id=p_id returning * into r;
elsif p_op='resolve' then
if r.status='resolved' then return r; end if;
if r.status<>'rolled' then raise exception 'Record roll first'; end if;
if r.value<6 and length(trim(coalesce(p_complication,'')))=0 then raise exception 'Record GM complication or explicit waived consequence'; end if;
delta=case r.tier when 1 then case when r.critical then 2 when r.value=6 then 1 when r.value>=4 then 0 else -1 end when 2 then case when r.critical then 3 when r.value=6 then 2 when r.value>=4 then 1 else -1 end else case when r.critical then 5 when r.value=6 then 3 when r.value>=4 then 1 else -2 end end;
select body into b from public.character_sheets where campaign_id=p_campaign and id=r.sheet_id for update;
if coalesce((b->>'cred')::integer,0)+delta<0 then raise exception 'Insufficient Cred: GM must settle loss before resolution'; end if;
if coalesce((b->>'stash')::integer,0)+greatest(0,coalesce((b->>'cred')::integer,0)+delta-4)>40 then raise exception 'Stash capacity exceeded; GM allocate reward manually'; end if;
b=b||jsonb_build_object('cred',least(4,coalesce((b->>'cred')::integer,0)+delta),'stash',coalesce((b->>'stash')::integer,0)+greatest(0,coalesce((b->>'cred')::integer,0)+delta-4));
update public.character_sheets set body=b where campaign_id=p_campaign and id=r.sheet_id;
update public.venture_runs set status='resolved',net_cred=delta,complication=left(coalesce(p_complication,''),1000) where campaign_id=p_campaign and id=p_id returning * into r;
else raise exception 'Unknown operation'; end if;
return r;
end; $$;
revoke all on function public.venture_step(uuid,uuid,text,text,text,text,integer,integer,integer,boolean,text,text) from public,anon,authenticated;
grant execute on function public.venture_step(uuid,uuid,text,text,text,text,integer,integer,integer,boolean,text,text) to authenticated;