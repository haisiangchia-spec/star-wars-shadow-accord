-- Draft Supabase schema. Run as project owner; manually provision memberships.
-- Frontend integration and adversarial access tests are pending.
create table public.campaigns (id uuid primary key default gen_random_uuid(), title text not null);
create table public.memberships (campaign_id uuid references public.campaigns on delete cascade, user_id uuid references auth.users on delete cascade, role text not null check(role in ('gm','player')), primary key(campaign_id,user_id));
create table public.gm_records (campaign_id uuid references public.campaigns on delete cascade, id text, body jsonb not null, primary key(campaign_id,id));
create table public.reveals (campaign_id uuid references public.campaigns on delete cascade, id text, recipient uuid references auth.users, body jsonb not null, primary key(campaign_id,id));
create table public.character_sheets (campaign_id uuid references public.campaigns on delete cascade, id text, owner_id uuid references auth.users, body jsonb not null, primary key(campaign_id,id));
alter table public.campaigns enable row level security;
alter table public.memberships enable row level security;
alter table public.gm_records enable row level security;
alter table public.reveals enable row level security;
alter table public.character_sheets enable row level security;
create policy own_membership on public.memberships for select to authenticated using (user_id=auth.uid());
create policy member_campaign on public.campaigns for select to authenticated using (exists(select 1 from public.memberships m where m.campaign_id=id and m.user_id=auth.uid()));
create policy gm_private on public.gm_records for all to authenticated using (exists(select 1 from public.memberships m where m.campaign_id=gm_records.campaign_id and m.user_id=auth.uid() and m.role='gm')) with check (exists(select 1 from public.memberships m where m.campaign_id=gm_records.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create policy read_reveals on public.reveals for select to authenticated using (exists(select 1 from public.memberships m where m.campaign_id=reveals.campaign_id and m.user_id=auth.uid() and (m.role='gm' or reveals.recipient is null or reveals.recipient=auth.uid())));
create policy gm_reveals on public.reveals for all to authenticated using (exists(select 1 from public.memberships m where m.campaign_id=reveals.campaign_id and m.user_id=auth.uid() and m.role='gm')) with check (exists(select 1 from public.memberships m where m.campaign_id=reveals.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create policy read_sheets on public.character_sheets for select to authenticated using (exists(select 1 from public.memberships m where m.campaign_id=character_sheets.campaign_id and m.user_id=auth.uid() and (m.role='gm' or character_sheets.owner_id=auth.uid())));
create policy gm_sheets on public.character_sheets for all to authenticated using (exists(select 1 from public.memberships m where m.campaign_id=character_sheets.campaign_id and m.user_id=auth.uid() and m.role='gm')) with check (exists(select 1 from public.memberships m where m.campaign_id=character_sheets.campaign_id and m.user_id=auth.uid() and m.role='gm'));
-- Players cannot write raw sheet JSON. Future validated RPCs will handle player actions.
-- No anonymous policies or client-side membership writes. Keep service keys server-side.
