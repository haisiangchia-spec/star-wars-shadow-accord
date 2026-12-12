create table public.roll_requests(
campaign_id uuid not null references public.campaigns(id) on delete cascade,
id uuid not null default gen_random_uuid(),
sheet_id text not null,
submitted_by uuid not null default auth.uid() references auth.users(id),
kind text not null check(kind in ('action','resistance')),
action text not null,
pool integer not null check(pool between 0 and 12),
value integer not null check(value between 1 and 6),
critical boolean not null default false,
source text not null check(source in ('physical','digital')),
position text not null check(position in ('Controlled','Risky','Desperate')),
effect text not null check(effect in ('Limited','Standard','Great')),
status text not null default 'pending' check(status in ('pending','resolved','dismissed')),
created_at timestamptz not null default now(),
primary key(campaign_id,id),
foreign key(campaign_id,sheet_id) references public.character_sheets(campaign_id,id) on delete cascade,
check(not critical or (pool>=2 and value=6))
);
alter table public.roll_requests enable row level security;
revoke all on public.roll_requests from anon,authenticated;
grant select,insert on public.roll_requests to authenticated;
grant update(status) on public.roll_requests to authenticated;
create policy read_roll on public.roll_requests for select to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=roll_requests.campaign_id and m.user_id=auth.uid() and (m.role='gm' or roll_requests.submitted_by=auth.uid())));
create policy submit_roll on public.roll_requests for insert to authenticated with check(submitted_by=auth.uid() and status='pending' and exists(select 1 from public.memberships m where m.campaign_id=roll_requests.campaign_id and m.user_id=auth.uid() and (m.role='gm' or exists(select 1 from public.character_sheets s where s.campaign_id=roll_requests.campaign_id and s.id=roll_requests.sheet_id and s.owner_id=auth.uid()))));
create policy gm_resolve_roll on public.roll_requests for update to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=roll_requests.campaign_id and m.user_id=auth.uid() and m.role='gm')) with check(exists(select 1 from public.memberships m where m.campaign_id=roll_requests.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create index roll_requests_submitter_idx on public.roll_requests(submitted_by);
create index roll_requests_sheet_idx on public.roll_requests(campaign_id,sheet_id);
create function public.resolve_campaign_roll(p_campaign uuid,p_roll uuid,p_apply_stress boolean default false) returns void language plpgsql security invoker set search_path='' as $$
declare r public.roll_requests%rowtype; b jsonb; next_stress integer;
begin
if not exists(select 1 from public.memberships m where m.campaign_id=p_campaign and m.user_id=auth.uid() and m.role='gm') then raise exception 'GM required'; end if;
select * into r from public.roll_requests where campaign_id=p_campaign and id=p_roll for update;
if not found or r.status<>'pending' then raise exception 'Roll not pending'; end if;
if p_apply_stress then
if r.kind<>'resistance' then raise exception 'Not resistance'; end if;
select body into b from public.character_sheets where campaign_id=p_campaign and id=r.sheet_id for update;
next_stress=greatest(0,coalesce((b->>'stress')::integer,0)+case when r.critical then -1 else 6-r.value end);
if next_stress>=9 then raise exception 'Trauma threshold: resolve manually and close roll without automatic stress'; end if;
update public.character_sheets set body=jsonb_set(b,'{stress}',to_jsonb(next_stress),true) where campaign_id=p_campaign and id=r.sheet_id;
end if;
update public.roll_requests set status='resolved' where campaign_id=p_campaign and id=p_roll;
end $$;
revoke all on function public.resolve_campaign_roll(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.resolve_campaign_roll(uuid,uuid,boolean) to authenticated;