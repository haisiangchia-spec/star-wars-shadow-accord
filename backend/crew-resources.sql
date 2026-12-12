create table public.crew_state(
 campaign_id uuid primary key references public.campaigns on delete cascade,
 name text not null default 'Wayward Hound',
 engines integer not null default 2 check(engines between 0 and 4),
 hull integer not null default 1 check(hull between 0 and 4),
 comms integer not null default 2 check(comms between 0 and 4),
 weapons integer not null default 1 check(weapons between 0 and 4),
 quality integer not null default 0 check(quality between 0 and 4),
 cred integer not null default 2 check(cred>=0),
 gambits integer not null default 1 check(gambits>=0),
 xp integer not null default 0 check(xp>=0),
 unpaid integer not null default 0 check(unpaid>=0),
 damage jsonb not null default '{"engines":0,"hull":0,"comms":0,"weapons":0}',
 upkeep integer generated always as ((engines+hull+comms+weapons+quality)/4) stored,
 revision bigint not null default 0
);
create table public.crew_events(
 campaign_id uuid not null references public.crew_state on delete cascade,
 id uuid not null, actor uuid not null references auth.users,
 operation text not null, detail text not null, created_at timestamptz not null default now(),
 primary key(campaign_id,id)
);
alter table public.crew_state enable row level security;
alter table public.crew_events enable row level security;
revoke all on public.crew_state,public.crew_events from anon,authenticated;
grant select on public.crew_state,public.crew_events to authenticated;
grant update on public.crew_state to authenticated;
grant insert on public.crew_events to authenticated;
create policy crew_read on public.crew_state for select to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=crew_state.campaign_id and m.user_id=auth.uid()));
create policy crew_gm_update on public.crew_state for update to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=crew_state.campaign_id and m.user_id=auth.uid() and m.role='gm')) with check(exists(select 1 from public.memberships m where m.campaign_id=crew_state.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create policy event_read on public.crew_events for select to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=crew_events.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create policy event_insert on public.crew_events for insert to authenticated with check(actor=auth.uid() and exists(select 1 from public.memberships m where m.campaign_id=crew_events.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create index crew_events_actor_idx on public.crew_events(actor);
create function public.crew_change(p_campaign uuid,p_id uuid,p_op text,p_target text default '',p_amount integer default 1,p_reason text default '') returns public.crew_state language plpgsql security invoker set search_path='' as $$
declare s public.crew_state%rowtype; d integer; price integer;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
select * into s from public.crew_state where campaign_id=p_campaign for update;
if not found then raise exception 'Crew not found'; end if;
if exists(select 1 from public.crew_events where campaign_id=p_campaign and id=p_id) then return s; end if;
if p_amount is null or abs(p_amount::bigint)>100 then raise exception 'Invalid amount'; end if;
case p_op
when 'cred' then s.cred=s.cred+p_amount;
when 'gambit' then s.gambits=s.gambits+p_amount;
when 'reset_gambits' then if p_amount<0 then raise exception 'Invalid reset'; end if; s.gambits=p_amount;
when 'xp' then s.xp=s.xp+p_amount;
when 'pay_upkeep' then s.cred=s.cred-s.upkeep; s.unpaid=0;
when 'skip_upkeep' then s.unpaid=s.unpaid+1;
when 'damage','repair' then
 if p_target not in ('engines','hull','comms','weapons') or p_amount<>1 then raise exception 'Invalid system or amount'; end if;
 d=coalesce((s.damage->>p_target)::integer,0);
 if p_op='damage' then d=d+1; else if d<1 then raise exception 'No damage to repair'; end if; d=d-1; s.cred=s.cred-1; end if;
 s.damage=jsonb_set(s.damage,array[p_target],to_jsonb(d),true);
else raise exception 'Unknown operation';
end case;
if s.cred<0 or s.gambits<0 or s.xp<0 then raise exception 'Insufficient resources'; end if;
update public.crew_state set cred=s.cred,gambits=s.gambits,xp=s.xp,unpaid=s.unpaid,damage=s.damage,revision=revision+1 where campaign_id=p_campaign returning * into s;
insert into public.crew_events(campaign_id,id,actor,operation,detail) values(p_campaign,p_id,auth.uid(),p_op,concat(p_target,' ',p_amount,' ',left(coalesce(p_reason,''),500)));
return s;
end $$;
revoke all on function public.crew_change(uuid,uuid,text,text,integer,text) from public,anon,authenticated;
grant execute on function public.crew_change(uuid,uuid,text,text,integer,text) to authenticated;
