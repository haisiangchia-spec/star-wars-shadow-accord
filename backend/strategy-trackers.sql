-- Keep mechanical state in its existing tables. Materialize only opted-in
-- tracker snapshots and fired, player-facing consequences in reveals.
create or replace function public.tracker_sync(p_campaign uuid,p_key text,p_before integer,p_value integer,p_active boolean,p_peak integer default null)
returns void language plpgsql security invoker set search_path='' as $$
declare cfg jsonb; prior jsonb; fired jsonb; rule jsonb; rid text; threshold integer; direction text; hit boolean; results jsonb:='[]'::jsonb;
begin
select body into cfg from public.gm_records where campaign_id=p_campaign and id='tracker-config:'||p_key;
if cfg is null then return; end if;
select body into prior from public.gm_records where campaign_id=p_campaign and id='tracker-state:'||p_key for update;
fired=coalesce(prior->'fired','{}'::jsonb);
for rule in select value from jsonb_array_elements(coalesce(cfg->'rules','[]'::jsonb)) loop
 rid=rule->>'id'; threshold=(rule->>'at')::integer; direction=rule->>'direction';
 if rid is null or threshold is null or direction not in ('up','down') then continue; end if;
 hit=false;
 if p_active and p_value is not null then
  if p_before is null then
   hit=not (fired ? rid) and (case when direction='down' then p_value<=threshold else p_value>=threshold end);
  elsif direction='down' then hit=p_peak is null and p_before>threshold and p_value<=threshold;
  else hit=(p_before<threshold and greatest(p_value,coalesce(p_peak,p_value))>=threshold) or (p_peak is not null and p_peak>=(cfg->>'max')::integer and p_value>=threshold and threshold>=(cfg->>'min')::integer and p_before>=threshold); end if;
 end if;
 if hit then fired=jsonb_set(fired,array[rid],to_jsonb(coalesce((fired->>rid)::integer,0)+1)); end if;
 if fired ? rid and coalesce((rule->>'share')::boolean,false) and trim(coalesce(rule->>'text',''))<>'' then
  results=results||jsonb_build_array(jsonb_build_object('id',rid,'text',rule->>'text','count',(fired->>rid)::integer));
 end if;
end loop;
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'tracker-state:'||p_key,jsonb_build_object('value',p_value,'active',p_active,'fired',fired))
on conflict(campaign_id,id) do update set body=excluded.body;
if coalesce((cfg->>'published')::boolean,false) then
 insert into public.reveals(campaign_id,id,recipient,body) values(p_campaign,'tracker:'||p_key,null,jsonb_build_object('kind','tracker','title',cfg->>'title','text',coalesce(cfg->>'description',''),'value',p_value,'min',(cfg->>'min')::integer,'max',(cfg->>'max')::integer,'active',p_active,'consequences',results,'group',split_part(p_key,':',1),'updatedAt',now()))
 on conflict(campaign_id,id) do update set body=excluded.body,recipient=null;
else delete from public.reveals where campaign_id=p_campaign and id='tracker:'||p_key;
end if;
end $$;

create or replace function public.tracker_default(p_campaign uuid,p_key text,p_title text,p_min integer,p_max integer,p_published boolean,p_rules jsonb)
returns void language plpgsql security invoker set search_path='' as $$
begin
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'tracker-config:'||p_key,jsonb_build_object('title',p_title,'description','','min',p_min,'max',p_max,'published',p_published,'rules',p_rules))
on conflict(campaign_id,id) do nothing;
end $$;

create or replace function public.tracker_rule(p_id text,p_at integer,p_dir text,p_text text) returns jsonb language sql immutable security invoker set search_path='' as $$
 select jsonb_build_object('id',p_id,'at',p_at,'direction',p_dir,'text',p_text,'share',true)
$$;

create or replace function public.tracker_pressure_defaults(p_campaign uuid,p_system text) returns void language plpgsql security invoker set search_path='' as $$
begin
perform public.tracker_default(p_campaign,'heat:'||p_system,p_system||' · Heat',0,8,true,jsonb_build_array(public.tracker_rule('heat4',4,'up','Local attention is increasing. Authorities may scrutinize further activity.'),public.tracker_rule('heat8',8,'up','Heat has filled: Wanted increases where possible and Heat rolls over.')));
perform public.tracker_default(p_campaign,'wanted:'||p_system,p_system||' · Wanted',0,4,true,jsonb_build_array(public.tracker_rule('wanted1',1,'up','The crew is wanted in this system.'),public.tracker_rule('wanted2',2,'up','Increased enforcement attention makes operating here riskier.'),public.tracker_rule('wanted3',3,'up','The crew faces serious enforcement attention.'),public.tracker_rule('wanted4',4,'up','Maximum Wanted level: major enforcement response is possible; the GM reviews the warship consequence.')));
perform public.tracker_default(p_campaign,'reduction:'||p_system,p_system||' · Heat reduction',0,8,true,jsonb_build_array(public.tracker_rule('reduction8',8,'up','Reduction complete: Wanted decreases by one level and the reduction clock resets.')));
end $$;

create or replace function public.tracker_faction_defaults(p_campaign uuid,p_faction text,p_title text) returns void language plpgsql security invoker set search_path='' as $$
begin
perform public.tracker_default(p_campaign,'faction:'||p_faction,p_title,-3,3,false,jsonb_build_array(
 public.tracker_rule('hostile1',-1,'down','Relations are strained; cooperation may be harder.'),
 public.tracker_rule('hostile2',-2,'down','The faction is hostile and may obstruct the crew.'),
 public.tracker_rule('hostile3',-3,'down','Relations have reached open hostility; expect serious opposition.'),
 public.tracker_rule('friendly1',1,'up','Relations are improving; the faction may offer limited help.'),
 public.tracker_rule('friendly2',2,'up','The faction is friendly and may offer meaningful assistance.'),
 public.tracker_rule('friendly3',3,'up','Relations have reached strong alliance; the faction may support the crew.')));
end $$;

-- This trigger observes the authoritative clock writes, regardless of whether
-- they originate in a faction turn, episode finalization or a direct GM edit.
create or replace function public.tracker_gm_record_changed() returns trigger language plpgsql security invoker set search_path='' as $$
declare k text; v jsonb; previous jsonb; source jsonb; subtype text; obj text; pressure public.system_pressure%rowtype; faction integer;
begin
if new.id='strategy-state' then
 for k,v in select key,value from jsonb_each(coalesce(new.body->'clocks','{}'::jsonb)) loop
  previous=case when tg_op='UPDATE' then old.body->'clocks'->k else null end;
  if previous is distinct from v then perform public.tracker_sync(new.campaign_id,'campaign:'||k,case when coalesce((previous->>'active')::boolean,false) then (previous->>'ticks')::integer else null end,(v->>'ticks')::integer,coalesce((v->>'active')::boolean,false)); end if;
 end loop;
elsif new.id like 'clock:%' then
 perform public.tracker_sync(new.campaign_id,'scene:'||substring(new.id from 7),case when tg_op='UPDATE' then (old.body->>'ticks')::integer else null end,(new.body->>'ticks')::integer,new.body->>'ticks' is not null);
elsif new.id like 'tracker-config:%' then
 if jsonb_typeof(new.body->'rules') is distinct from 'array' or trim(coalesce(new.body->>'title',''))='' or (new.body->>'min')::integer >= (new.body->>'max')::integer then raise exception 'Invalid tracker configuration';end if;
 k=substring(new.id from 16);subtype=split_part(k,':',1);obj=substring(k from length(subtype)+2);
 if subtype='campaign' then
  select body->'clocks'->obj into source from public.gm_records where campaign_id=new.campaign_id and id='strategy-state';
  perform public.tracker_sync(new.campaign_id,k,null,coalesce((source->>'ticks')::integer,0),coalesce((source->>'active')::boolean,false));
 elsif subtype='scene' then
  select body into source from public.gm_records where campaign_id=new.campaign_id and id='clock:'||obj;
  perform public.tracker_sync(new.campaign_id,k,null,(source->>'ticks')::integer,source->>'ticks' is not null);
 elsif subtype='faction' then
  select status into faction from public.faction_status where campaign_id=new.campaign_id and faction_status.faction=obj;
  perform public.tracker_sync(new.campaign_id,k,null,coalesce(faction,0),true);
 elsif subtype in ('heat','wanted','reduction') then
  select * into pressure from public.system_pressure where campaign_id=new.campaign_id and system=obj;
  perform public.tracker_sync(new.campaign_id,k,null,coalesce(case subtype when 'heat' then pressure.heat when 'wanted' then pressure.wanted else pressure.reduction end,0),true);
 end if;
end if;
return new;
end $$;
drop trigger if exists tracker_gm_record_change on public.gm_records;
create trigger tracker_gm_record_change after insert or update on public.gm_records for each row when (new.id='strategy-state' or new.id like 'clock:%' or new.id like 'tracker-config:%') execute function public.tracker_gm_record_changed();

create or replace function public.tracker_faction_changed() returns trigger language plpgsql security invoker set search_path='' as $$
declare title text;
begin
select v->>'title' into title from public.gm_records r cross join lateral jsonb_array_elements(coalesce(r.body->'organizations','[]'::jsonb)) v where r.campaign_id=new.campaign_id and r.id='pack' and v->>'id'=new.faction;
perform public.tracker_faction_defaults(new.campaign_id,new.faction,coalesce(title,new.faction));
perform public.tracker_sync(new.campaign_id,'faction:'||new.faction,case when tg_op='UPDATE' then old.status else 0 end,new.status,true);
return new;
end $$;
drop trigger if exists tracker_faction_change on public.faction_status;
create trigger tracker_faction_change after insert or update on public.faction_status for each row execute function public.tracker_faction_changed();

-- The pressure RPC passes the actual pre-rollover peak. Snapshot comparison
-- alone cannot detect an eight-tick rollover at maximum Wanted.
create or replace function public.pressure_change(p_campaign uuid,p_id uuid,p_system text,p_op text,p_amount integer,p_reason text default '',p_current text default '') returns jsonb language plpgsql security invoker set search_path='' as $$
declare s public.system_pressure%rowtype; r jsonb; h integer; w integer; t integer; hp integer; tp integer;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
if length(trim(p_system)) not between 1 and 100 or p_amount is null then raise exception 'Invalid system or amount'; end if;
perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':pressure:'||p_id::text,0));
insert into public.system_pressure(campaign_id,system) values(p_campaign,trim(p_system)) on conflict do nothing;
select * into s from public.system_pressure where campaign_id=p_campaign and system=trim(p_system) for update;
select body into r from public.gm_records where campaign_id=p_campaign and id='pressure:'||p_id::text;
if found then return r; end if;
perform public.tracker_pressure_defaults(p_campaign,s.system);
h=s.heat; w=s.wanted; t=s.reduction;
case p_op
when 'heat' then
if p_amount not between 0 and 30 then raise exception 'Invalid heat'; end if;
h=h+p_amount; hp=h;
w=least(4,w+h/8); h=h%8;
when 'lay_low' then
if trim(p_current)='' or lower(trim(p_current))=lower(trim(p_system)) then raise exception 'Lay low requires a different current system'; end if;
if p_amount not in (1,2,3,5) then raise exception 'Invalid reduction progress'; end if;
h=greatest(0,h-2);
if w>0 then t=t+p_amount;tp=t;if t>=8 then w=w-1;t=0;end if;end if;
when 'clear' then
if p_amount<>0 then raise exception 'Invalid clear'; end if;h=0;w=0;t=0;
else raise exception 'Unknown pressure operation';
end case;
update public.system_pressure set heat=h,wanted=w,reduction=t where campaign_id=p_campaign and system=s.system;
perform public.tracker_sync(p_campaign,'heat:'||s.system,s.heat,h,true,hp);
perform public.tracker_sync(p_campaign,'wanted:'||s.system,s.wanted,w,true);
perform public.tracker_sync(p_campaign,'reduction:'||s.system,s.reduction,t,true,tp);
r=jsonb_build_object('system',s.system,'operation',p_op,'heat',h,'wanted',w,'reduction',t,'previous_heat',s.heat,'previous_wanted',s.wanted,'reason',p_reason,'warship_review',w=4);
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'pressure:'||p_id::text,r);
return r;
end $$;

-- Backfill existing visible pressure, preserving the player's previously
-- visible values; faction status remains private until explicitly published.
do $$ declare r record; begin
for r in select * from public.system_pressure loop perform public.tracker_pressure_defaults(r.campaign_id,r.system);end loop;
for r in select * from public.faction_status loop perform public.tracker_faction_defaults(r.campaign_id,r.faction,r.faction);end loop;
end $$;
-- Prepare all campaign and scene clocks and neutral faction standings up front.
-- Existing released scene clocks retain their public copy; their old prepared
-- GM completion is not exposed until the GM explicitly enables it.
do $$ declare p record; c jsonb; ep jsonb; sc jsonb; legacy jsonb; n integer; title text; begin
for p in select campaign_id,body from public.gm_records where id='pack' loop
 for c in select value from jsonb_array_elements(coalesce(p.body->'factions','[]'::jsonb)) loop
  n=(c->>'size')::integer;title=c->>'title';
  if n>0 then perform public.tracker_default(p.campaign_id,'campaign:'||(c->>'id'),title,0,n,false,jsonb_build_array(public.tracker_rule('completion',n,'up',coalesce(nullif(c->>'playerCompletion',''),nullif(c->>'completion',''),'The clock is complete.'))));end if;
 end loop;
 for ep in select value from jsonb_array_elements(coalesce(p.body->'episodes','[]'::jsonb)) loop
  for sc in select value from jsonb_array_elements(coalesce(ep->'scenes','[]'::jsonb)) loop
   for c in select value from jsonb_array_elements(coalesce(sc->'clocks','[]'::jsonb)||coalesce(ep->'clocks','[]'::jsonb)) loop
    n=(c->>'size')::integer;title=c->>'title';legacy=null;
    select body into legacy from public.reveals where campaign_id=p.campaign_id and id='clock:'||(c->>'id') and recipient is null;
    if n>0 then
     insert into public.gm_records(campaign_id,id,body) values(p.campaign_id,'tracker-config:scene:'||(c->>'id'),jsonb_build_object('title',coalesce(legacy->>'title',title),'description',coalesce(legacy->>'description',c->>'playerDescription',''),'min',0,'max',n,'published',legacy is not null,'rules',jsonb_build_array(public.tracker_rule('completion',n,'up',coalesce(nullif(c->>'playerCompletion',''),nullif(c->>'completion',''),'The clock is complete.'))||jsonb_build_object('share',legacy is null or c->>'playerCompletion' is not null))))
     on conflict(campaign_id,id) do nothing;
    end if;
   end loop;
  end loop;
 end loop;
 for c in select value from jsonb_array_elements(coalesce(p.body->'organizations','[]'::jsonb)) loop
  perform public.tracker_faction_defaults(p.campaign_id,c->>'id',c->>'title');
 end loop;
end loop;end $$;
-- Only published snapshots are player-readable. The live mechanical table is GM-only.
drop policy if exists pressure_read on public.system_pressure;
create policy pressure_read on public.system_pressure for select to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=system_pressure.campaign_id and m.user_id=auth.uid() and m.role='gm'));
revoke all on function public.tracker_sync(uuid,text,integer,integer,boolean,integer),public.tracker_default(uuid,text,text,integer,integer,boolean,jsonb),public.tracker_rule(text,integer,text,text),public.tracker_pressure_defaults(uuid,text),public.tracker_faction_defaults(uuid,text,text),public.tracker_gm_record_changed(),public.tracker_faction_changed() from public,anon;
grant execute on function public.tracker_sync(uuid,text,integer,integer,boolean,integer),public.tracker_default(uuid,text,text,integer,integer,boolean,jsonb),public.tracker_rule(text,integer,text,text),public.tracker_pressure_defaults(uuid,text),public.tracker_faction_defaults(uuid,text,text) to authenticated;
