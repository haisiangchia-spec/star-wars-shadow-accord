-- Venture availability is scene-scoped. Catalog details and unlock conditions are GM-only.
create table if not exists public.venture_cards (
 campaign_id uuid not null references public.campaigns on delete cascade,
 id text not null, body jsonb not null, original jsonb not null,
 primary key(campaign_id,id)
);
create table if not exists public.venture_cycles (
 campaign_id uuid not null references public.campaigns on delete cascade,
 scene text not null, episode text not null, active boolean not null default true,
 created_at timestamptz not null default now(), primary key(campaign_id,scene)
);
create unique index if not exists venture_single_active_cycle on public.venture_cycles(campaign_id) where active;
create table if not exists public.venture_unlocks (
 campaign_id uuid not null, venture_id text not null, scene text not null,
 created_at timestamptz not null default now(), primary key(campaign_id,venture_id),
 foreign key(campaign_id,venture_id) references public.venture_cards on delete cascade
);
create table if not exists public.venture_offers (
 campaign_id uuid not null, scene text not null, venture_id text not null,
 audience text not null, body jsonb not null,
 primary key(campaign_id,scene,venture_id),
 foreign key(campaign_id,scene) references public.venture_cycles on delete cascade,
 foreign key(campaign_id,venture_id) references public.venture_cards on delete cascade
);
create table if not exists public.venture_attempts (
 campaign_id uuid not null, scene text not null, venture_id text not null, sheet_id text not null,
 id uuid not null default gen_random_uuid(), status text not null default 'requested' check(status in ('requested','committed','rolled','resolved')),
 pool integer check(pool between 0 and 12), value integer check(value between 1 and 6), critical boolean not null default false,
 source text, net_cred integer, outcome text, created_at timestamptz not null default now(),
 primary key(campaign_id,id), unique(campaign_id,scene,venture_id,sheet_id),
 foreign key(campaign_id,scene,venture_id) references public.venture_offers on delete cascade,
 foreign key(campaign_id,sheet_id) references public.character_sheets(campaign_id,id),
 check(not critical or (pool>=2 and value=6))
);
alter table public.venture_cards enable row level security;
alter table public.venture_cycles enable row level security;
alter table public.venture_unlocks enable row level security;
alter table public.venture_offers enable row level security;
alter table public.venture_attempts enable row level security;
revoke all on public.venture_cards,public.venture_cycles,public.venture_unlocks,public.venture_offers,public.venture_attempts from anon,authenticated;
grant select on public.venture_cards,public.venture_cycles,public.venture_unlocks,public.venture_offers,public.venture_attempts to authenticated;
do $$ declare t text; begin
 foreach t in array array['venture_cards','venture_unlocks'] loop
 execute format('create policy %I on public.%I for select to authenticated using (exists(select 1 from public.memberships m where m.campaign_id=%I.campaign_id and m.user_id=auth.uid() and m.role=''gm''))',t||'_gm_read',t,t);
 end loop;
end $$;
create policy venture_cycle_read on public.venture_cycles for select to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=venture_cycles.campaign_id and m.user_id=auth.uid() and (m.role='gm' or venture_cycles.active)));
create policy venture_offer_read on public.venture_offers for select to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=venture_offers.campaign_id and m.user_id=auth.uid() and (m.role='gm' or (exists(select 1 from public.venture_cycles c where c.campaign_id=venture_offers.campaign_id and c.scene=venture_offers.scene and c.active) and exists(select 1 from public.character_sheets s where s.campaign_id=venture_offers.campaign_id and s.owner_id=auth.uid() and (venture_offers.audience='all' or s.id=venture_offers.audience))) or exists(select 1 from public.venture_attempts a join public.character_sheets s on s.campaign_id=a.campaign_id and s.id=a.sheet_id where a.campaign_id=venture_offers.campaign_id and a.scene=venture_offers.scene and a.venture_id=venture_offers.venture_id and s.owner_id=auth.uid()))));
create policy venture_attempt_read on public.venture_attempts for select to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=venture_attempts.campaign_id and m.user_id=auth.uid() and (m.role='gm' or exists(select 1 from public.character_sheets s where s.campaign_id=venture_attempts.campaign_id and s.owner_id=auth.uid() and s.id=venture_attempts.sheet_id))));

create schema if not exists shadow_private;
create or replace function shadow_private.venture_is_gm(p_campaign uuid) returns boolean language sql stable security invoker set search_path='' as $$
select exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm')
$$;
create or replace function shadow_private.venture_public(p jsonb) returns jsonb language sql immutable security invoker set search_path='' as $$
 select jsonb_build_object('title',p->>'title','description',p->>'description','hub',p->>'hub','actions',p->>'actions','days',p->>'days','risk',p->>'risk','reward',p->>'reward','kind',p->>'kind','tier',p->'tier','audience',p->>'audience')
$$;
create or replace function shadow_private.seed_venture_cards(p_campaign uuid) returns void language plpgsql security definer set search_path='' as $$
declare pack jsonb; q jsonb; v record; b jsonb; last_scene text; condition_scene text; epnum integer; quest_id text;
begin
 if not shadow_private.venture_is_gm(p_campaign) then raise exception 'GM required';end if;
 select body into pack from public.gm_records where campaign_id=p_campaign and id='pack';
 if pack is null then return;end if;
 for v in select * from (values
 ('V05-ADP-001','Missing Cargo Pod','Adelphi',1,1,'Study / Scramble / Rig','2 days','Recover a missing shipment for the local port.',''),
 ('V04-ADP-001','Friendly Dejarik','Adelphi',1,1,'Study / Command','1 day','Take part in a friendly strategy-table contest.',''),
 ('V11-ADP-001','Patrol Speeder Repair','Adelphi',1,1,'Rig','1 day','Repair a local patrol speeder in need of servicing.',''),
 ('V01-MOS-002','Dustline Swoop Race','Mos Espa',2,2,'Helm / Rig','1–3 days','Enter a local swoop race along the dustline.',''),
 ('V03-MOS-001','Champion of the Sands','Mos Espa',2,2,'Scrap / Scramble','1–2 days','Compete in the local arena.',''),
 ('V02-MOS-001','Korda’s Gambling Table','Mos Espa',2,1,'Study / Sway / Consort','1 day','Join a local gambling table.',''),
 ('V11-MOS-001','Garage Repair Contract','Mos Espa',2,1,'Rig','2–5 days','Accept a repair job at a local garage.',''),
 ('V07-JAK-001','Wreck-field Salvage','Niima Outpost',3,1,'Study / Rig / Scramble','3–6 days','Search a wreck field for useful salvage.','Safe salvage access is established'),
 ('V10-JAK-001','Lost Separatist Vault — first lead','Niima Outpost',3,1,'Study / Skulk / Rig','4–10 days','Investigate a lead to an old vault.','The crew acquires a usable vault lead'),
 ('V08-KES-001','Frontier Supply Trade','Kestrel’s Rest',4,1,'Consort / Sway / Study','3–7 days','Arrange a local supply transaction.',''),
 ('V08-KES-002','Silverfin Market Expedition','Kestrel’s Rest',4,1,'Study / Helm / Consort','3–7 days','Visit local fishing and trade markets.',''),
 ('V11-COR-001','Shipyard Engineering Contract','Coronet City',5,2,'Rig / Study','2–5 days','Take on an engineering commission at the shipyard.',''),
 ('V08-COR-001','Surplus Component Brokerage','Coronet City',5,1,'Consort / Sway / Study','3–7 days','Broker a deal for surplus parts.',''),
 ('V11-ADP-002','Clinic Equipment Commission','Adelphi',6,1,'Rig / Doctor / Study','2–5 days','Restore equipment for a clinic.','The clinic and its port are safely accessible'),
 ('V11-KES-003','Caretaker Droid Restoration','Kestrel’s Rest',6,1,'Rig / Study','2–5 days','Restore a damaged caretaker droid.','The droid and its port are safely accessible'),
 ('V08-NSH-001','Discreet Intelligence Brokerage','Nar Shaddaa',7,2,'Study / Consort / Sway','3–7 days','Broker information discreetly.','Safe access to the brokerage is established'),
 ('V06-ADP-001','Private Courier Contract','Adelphi',7,1,'Helm / Skulk / Consort','3–5 days','Take a private courier assignment.','The courier assignment is safely accessible'),
 ('V10-JAK-002','Ancient Relic Appraisal','Niima Outpost',8,2,'Study / Consort / Attune','4–10 days','Appraise ancient relics for a buyer.','Access to the antiquities work is established'),
 ('V11-COR-002','Navigation Instrument Restoration','Coronet City',8,1,'Rig / Study','2–5 days','Restore a navigation instrument.','Access to a suitable instrument and workshop is established'),
 ('V08-NSH-002','High-stakes Freight Brokerage','Nar Shaddaa',9,3,'Consort / Study / Sway','3–7 days','Negotiate a high-value freight transaction.','The crew has safe access to this freight contract'),
 ('V11-COR-003','Specialist Drive Commission','Coronet City',9,2,'Rig / Study','2–5 days','Complete a specialist drive commission.','The crew has safe access to this commission')
 ) as x(id,title,hub,episode,tier,actions,days,description,condition) loop
  select e->'scenes'->-1->>'id' into last_scene from jsonb_array_elements(pack->'episodes') e where e->>'id'='E'||lpad(v.episode::text,2,'0');
  if last_scene is null then continue;end if;
  b=jsonb_build_object('title',v.title,'description',v.description,'hub',v.hub,'actions',v.actions,'days',v.days,'risk','Tier '||v.tier,'reward','Net Cred based on the roll','kind','contract','tier',v.tier,'audience','all','scenes',jsonb_build_array(last_scene),'condition',v.condition,'condition_scene',case when v.condition<>'' then last_scene else '' end);
  insert into public.venture_cards values(p_campaign,v.id,b,b) on conflict do nothing;
 end loop;
 for q in select value from jsonb_array_elements(coalesce(pack->'quests','[]')) loop
  quest_id=q->>'id';last_scene=null;condition_scene=null;
  -- Match only authored hooks. Unplaced quests remain in the GM catalog.
  epnum=case quest_id when 'VT01' then 1 when 'VT02' then 1 when 'VT03' then 1 when 'DF01' then 1 when 'SQ11' then 1 when 'SV03' then 2 when 'SQ01' then 2 when 'SQ02' then 2 when 'SQ03' then 2 when 'DF03' then 3 when 'SV02' then 3 when 'SQ06' then 3 when 'DF02' then 4 when 'DF05' then 4 when 'SV04' then 4 when 'SQ05' then 4 when 'SQ14' then 4 when 'DF04' then 7 else null end;
  if epnum is not null then
   select e->'scenes'->-1->>'id' into last_scene from jsonb_array_elements(pack->'episodes') e where e->>'id'='E'||lpad(epnum::text,2,'0');
   condition_scene=case quest_id when 'VT01' then 'E01-S01' when 'VT02' then 'E01-S02' when 'VT03' then 'E01-S06' when 'SV03' then 'E02-S02' when 'DF03' then 'E03-S04' when 'SV04' then 'E04-S04' else last_scene end;
  end if;
  b=jsonb_build_object('title',q->>'title','description',case quest_id when 'VT01' then 'Share a drink with a former comrade and remember those lost.' when 'VT02' then 'Investigate a collection of missing military keepsakes.' when 'VT03' then 'Consider a new contract with an old contact.' when 'VT04' then 'Seek answers about an order from the past.' when 'VT05' then 'Reconnect with former comrades and build a network of mutual support.' when 'DF01' then 'Re-establish contact with someone from your former life.' when 'DF02' then 'Trace correspondence that never reached its destination.' when 'DF03' then 'Explore a chance to help a former colleague find a new future.' when 'DF04' then 'Consider an invitation to meet a former adversary.' when 'DF05' then 'Investigate ways to support Aren and the frontier community.' when 'SV01' then 'Negotiate an outstanding personal obligation.' when 'SV02' then 'Search for a salvaged connection to your family history.' when 'SV03' then 'Meet a rival on the local racing circuit.' when 'SV04' then 'Explore a personal connection on the frontier.' when 'SV05' then 'Investigate the possibility of an independent venture of your own.' when 'SQ01' then 'Enter a competitive swoop circuit.' when 'SQ02' then 'Test your abilities in an arena competition.' when 'SQ03' then 'Pursue an invitation to a more exclusive gaming table.' when 'SQ04' then 'Test your strategy against a skilled Dejarik opponent.' when 'SQ05' then 'Take part in a local fishing festival.' when 'SQ06' then 'Investigate an old vault and its possible salvage.' when 'SQ07' then 'Trace an unexplained distress signal.' when 'SQ08' then 'Join a tracker on a remote expedition.' when 'SQ09' then 'Investigate an old navigation chart.' when 'SQ10' then 'Help an astromech with a mysterious history.' when 'SQ11' then 'Follow an unfinished courier delivery and its contacts.' when 'SQ12' then 'Meet droids seeking greater independence.' when 'SQ13' then 'Explore an opportunity to build a trading enterprise.' when 'SQ14' then 'Consider establishing a permanent home among the stars.' when 'SQ15' then 'Attend a social engagement with a local patron.' else 'Explore an optional story opportunity.' end,'hub','','actions','','days','','risk',coalesce(q->>'risk',''),'reward',coalesce(q->>'reward',''),'kind','story','tier',1,'audience',case left(quest_id,2) when 'VT' then 'PC01' when 'DF' then 'PC02' when 'SV' then 'PC03' else 'all' end,'scenes',case when last_scene is null then '[]'::jsonb else jsonb_build_array(last_scene) end,'condition',coalesce(q->>'unlock',''),'condition_scene',coalesce(condition_scene,''));
  insert into public.venture_cards values(p_campaign,quest_id,b,b) on conflict do nothing;
 end loop;
end $$;
create or replace function public.ensure_venture_cards(p_campaign uuid) returns void language sql security invoker set search_path='' as $$ select shadow_private.seed_venture_cards(p_campaign) $$;

create or replace function shadow_private.offer_scene_ventures(p_campaign uuid,p_scene text) returns void language sql security definer set search_path='' as $$
 insert into public.venture_offers(campaign_id,scene,venture_id,audience,body)
 select v.campaign_id,p_scene,v.id,v.body->>'audience',shadow_private.venture_public(v.body) from public.venture_cards v
 where v.campaign_id=p_campaign and v.body->'scenes' ? p_scene and (coalesce(v.body->>'condition','')='' or exists(select 1 from public.venture_unlocks u where u.campaign_id=v.campaign_id and u.venture_id=v.id))
 on conflict do nothing
$$;
create or replace function shadow_private.activate_scene_ventures(p_campaign uuid,p_scene text) returns jsonb language plpgsql security definer set search_path='' as $$
declare ep text; n integer; old boolean;
begin
 if not shadow_private.venture_is_gm(p_campaign) then raise exception 'GM required';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 select active into old from public.venture_cycles where campaign_id=p_campaign and scene=p_scene;
 if found then return jsonb_build_object('already',true,'active',old);end if;
 select e->>'id' into ep from public.gm_records g cross join lateral jsonb_array_elements(g.body->'episodes') e cross join lateral jsonb_array_elements(e->'scenes') s where g.campaign_id=p_campaign and g.id='pack' and s->>'id'=p_scene;
 if ep is null then raise exception 'Unknown scene';end if;
 perform shadow_private.seed_venture_cards(p_campaign);
 update public.venture_cycles set active=false where campaign_id=p_campaign and active;
 insert into public.venture_cycles(campaign_id,scene,episode) values(p_campaign,p_scene,ep);
 perform shadow_private.offer_scene_ventures(p_campaign,p_scene);
 select count(*) into n from public.venture_offers where campaign_id=p_campaign and scene=p_scene;
 return jsonb_build_object('already',false,'count',n);
end $$;
create or replace function public.activate_scene_ventures(p_campaign uuid,p_scene text) returns jsonb language sql security invoker set search_path='' as $$ select shadow_private.activate_scene_ventures(p_campaign,p_scene) $$;

create or replace function shadow_private.unlock_venture(p_campaign uuid,p_scene text,p_venture text) returns void language plpgsql security definer set search_path='' as $$
declare b jsonb;
begin
 if not shadow_private.venture_is_gm(p_campaign) then raise exception 'GM required';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 perform shadow_private.seed_venture_cards(p_campaign);
 select body into b from public.venture_cards where campaign_id=p_campaign and id=p_venture;
 if b is null or coalesce(b->>'condition','')='' or (b->>'condition_scene') is distinct from p_scene then raise exception 'Venture condition not available in this scene';end if;
 insert into public.venture_unlocks(campaign_id,venture_id,scene) values(p_campaign,p_venture,p_scene) on conflict do nothing;
 insert into public.venture_offers(campaign_id,scene,venture_id,audience,body)
 select p_campaign,c.scene,p_venture,b->>'audience',shadow_private.venture_public(b) from public.venture_cycles c where c.campaign_id=p_campaign and c.active and b->'scenes' ? c.scene
 on conflict do nothing;
end $$;
create or replace function public.unlock_venture(p_campaign uuid,p_scene text,p_venture text) returns void language sql security invoker set search_path='' as $$ select shadow_private.unlock_venture(p_campaign,p_scene,p_venture) $$;

create or replace function shadow_private.save_venture_card(p_campaign uuid,p_venture text,p_body jsonb) returns void language plpgsql security definer set search_path='' as $$
declare k text;
begin
 if not shadow_private.venture_is_gm(p_campaign) then raise exception 'GM required';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 if length(trim(coalesce(p_body->>'title',''))) not between 1 and 120 or length(trim(coalesce(p_body->>'description',''))) not between 1 and 4000 or coalesce(p_body->>'audience','') not in ('all','PC01','PC02','PC03') or coalesce(p_body->>'kind','') not in ('contract','story') or coalesce((p_body->>'tier')::integer,0) not between 1 and 3 or jsonb_typeof(p_body->'scenes') is distinct from 'array' then raise exception 'Invalid venture card';end if;
 for k in select jsonb_array_elements_text(p_body->'scenes') union select p_body->>'condition_scene' where coalesce(p_body->>'condition','')<>'' and coalesce(p_body->>'condition_scene','')<>'' loop
  if not exists(select 1 from public.gm_records g cross join lateral jsonb_array_elements(g.body->'episodes') e cross join lateral jsonb_array_elements(e->'scenes') s where g.campaign_id=p_campaign and g.id='pack' and s->>'id'=k) then raise exception 'Unknown scene';end if;
 end loop;
 update public.venture_cards set body=p_body where campaign_id=p_campaign and id=p_venture;
 if not found then raise exception 'Unknown venture';end if;
 -- Amend player-facing copy only; eligibility and mechanics are frozen for the current activation.
 update public.venture_offers o set body=o.body||jsonb_build_object('title',p_body->>'title','description',p_body->>'description','hub',p_body->>'hub','actions',p_body->>'actions','days',p_body->>'days','risk',p_body->>'risk','reward',p_body->>'reward') where o.campaign_id=p_campaign and o.venture_id=p_venture and exists(select 1 from public.venture_cycles c where c.campaign_id=o.campaign_id and c.scene=o.scene and c.active);
end $$;
create or replace function public.save_venture_card(p_campaign uuid,p_venture text,p_body jsonb) returns void language sql security invoker set search_path='' as $$ select shadow_private.save_venture_card(p_campaign,p_venture,p_body) $$;

create or replace function shadow_private.venture_attempt_step(p_campaign uuid,p_scene text,p_venture text,p_sheet text,p_op text,p_pool integer default null,p_value integer default null,p_critical boolean default false,p_source text default 'physical',p_outcome text default '') returns public.venture_attempts language plpgsql security definer set search_path='' as $$
declare r public.venture_attempts%rowtype; offer public.venture_offers%rowtype; b jsonb; gm boolean; delta integer; tier integer;
begin
 gm=shadow_private.venture_is_gm(p_campaign);
 if not gm and (p_op<>'request' or not exists(select 1 from public.memberships m join public.character_sheets s on s.campaign_id=m.campaign_id and s.owner_id=m.user_id where m.campaign_id=p_campaign and m.user_id=auth.uid() and m.role='player' and s.id=p_sheet)) then raise exception 'Not eligible';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':ventures',0));
 select * into offer from public.venture_offers where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture;
 if not found or p_sheet is null or offer.audience not in ('all',p_sheet) then raise exception 'Venture unavailable';end if;
 select * into r from public.venture_attempts where campaign_id=p_campaign and scene=p_scene and venture_id=p_venture and sheet_id=p_sheet for update;
 if p_op='request' then
  if found then return r;end if;
  if not exists(select 1 from public.venture_cycles where campaign_id=p_campaign and scene=p_scene and active) then raise exception 'Venture activation has ended';end if;
  insert into public.venture_attempts(campaign_id,scene,venture_id,sheet_id) values(p_campaign,p_scene,p_venture,p_sheet) returning * into r;return r;
 end if;
 if r.id is null then raise exception 'Request this venture first';end if;
 if p_op='commit' then
  if r.status<>'requested' then return r;end if;
  if p_pool is null or p_pool not between 0 and 12 then raise exception 'Invalid dice pool';end if;
  update public.venture_attempts set status='committed',pool=p_pool where campaign_id=p_campaign and id=r.id returning * into r;
 elsif p_op='roll' then
  if r.status<>'committed' then return r;end if;
  if p_value is null or p_value not between 1 and 6 or (p_critical and (r.pool<2 or p_value<>6)) or p_source not in ('physical','digital') then raise exception 'Invalid roll';end if;
  update public.venture_attempts set status='rolled',value=p_value,critical=p_critical,source=p_source where campaign_id=p_campaign and id=r.id returning * into r;
 elsif p_op='resolve' then
  if r.status='resolved' then return r;end if;
  if offer.body->>'kind'='story' then
   if trim(coalesce(p_outcome,''))='' then raise exception 'Record the story outcome';end if;delta=null;
  else
   if r.status<>'rolled' then raise exception 'Record roll first';end if;
   if r.value<6 and trim(coalesce(p_outcome,''))='' then raise exception 'Record complication or explicit waiver';end if;
   tier=(offer.body->>'tier')::integer;
   delta=case tier when 1 then case when r.critical then 2 when r.value=6 then 1 when r.value>=4 then 0 else -1 end when 2 then case when r.critical then 3 when r.value=6 then 2 when r.value>=4 then 1 else -1 end else case when r.critical then 5 when r.value=6 then 3 when r.value>=4 then 1 else -2 end end;
   select body into b from public.character_sheets where campaign_id=p_campaign and id=p_sheet for update;
   if coalesce((b->>'cred')::integer,0)+delta<0 then raise exception 'Insufficient Cred: settle loss first';end if;
   if coalesce((b->>'stash')::integer,0)+greatest(0,coalesce((b->>'cred')::integer,0)+delta-4)>40 then raise exception 'Stash capacity exceeded';end if;
   update public.character_sheets set body=b||jsonb_build_object('cred',least(4,coalesce((b->>'cred')::integer,0)+delta),'stash',coalesce((b->>'stash')::integer,0)+greatest(0,coalesce((b->>'cred')::integer,0)+delta-4)) where campaign_id=p_campaign and id=p_sheet;
  end if;
  update public.venture_attempts set status='resolved',net_cred=delta,outcome=left(coalesce(p_outcome,''),4000) where campaign_id=p_campaign and id=r.id returning * into r;
 else raise exception 'Unknown venture operation';end if;
 return r;
end $$;
create or replace function public.venture_attempt_step(p_campaign uuid,p_scene text,p_venture text,p_sheet text,p_op text,p_pool integer default null,p_value integer default null,p_critical boolean default false,p_source text default 'physical',p_outcome text default '') returns public.venture_attempts language sql security invoker set search_path='' as $$ select shadow_private.venture_attempt_step(p_campaign,p_scene,p_venture,p_sheet,p_op,p_pool,p_value,p_critical,p_source,p_outcome) $$;
revoke all on function shadow_private.venture_is_gm(uuid),shadow_private.venture_public(jsonb),shadow_private.seed_venture_cards(uuid),shadow_private.offer_scene_ventures(uuid,text),shadow_private.activate_scene_ventures(uuid,text),shadow_private.unlock_venture(uuid,text,text),shadow_private.save_venture_card(uuid,text,jsonb),shadow_private.venture_attempt_step(uuid,text,text,text,text,integer,integer,boolean,text,text) from public,anon,authenticated;
grant execute on function shadow_private.seed_venture_cards(uuid),shadow_private.activate_scene_ventures(uuid,text),shadow_private.unlock_venture(uuid,text,text),shadow_private.save_venture_card(uuid,text,jsonb),shadow_private.venture_attempt_step(uuid,text,text,text,text,integer,integer,boolean,text,text) to authenticated;
revoke all on function public.ensure_venture_cards(uuid),public.activate_scene_ventures(uuid,text),public.unlock_venture(uuid,text,text),public.save_venture_card(uuid,text,jsonb),public.venture_attempt_step(uuid,text,text,text,text,integer,integer,boolean,text,text) from public,anon,authenticated;
grant execute on function public.ensure_venture_cards(uuid),public.activate_scene_ventures(uuid,text),public.unlock_venture(uuid,text,text),public.save_venture_card(uuid,text,jsonb),public.venture_attempt_step(uuid,text,text,text,text,integer,integer,boolean,text,text) to authenticated;
