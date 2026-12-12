alter table public.crew_state add column modules jsonb not null default '{"engines":["Jump Drive"],"hull":[],"comms":["Long-Range Scanner"],"weapons":["Grappler Arm"]}'::jsonb, add column upgrades jsonb not null default '["Brig","Prowess Training","Medical Bay","Stun Weapons"]'::jsonb, add constraint cerberus_limits check(hull<=2 and weapons<=3 and quality<=3);
create table public.ship_faults(campaign_id uuid not null references public.crew_state on delete cascade, id uuid not null, period text not null, pool integer not null check(pool>0), result integer not null check(result between 1 and 6), critical boolean not null default false, severity text not null check(severity in ('wear','minor','major')), system text check(system in ('engines','hull','comms','weapons')), status text not null check(status in ('pending','manifested','resolved')), description text not null default '', primary key(campaign_id,id),unique(campaign_id,period),check(not critical or (pool>=2 and result=6)));
alter table public.ship_faults enable row level security;
grant select,insert,update on public.ship_faults to authenticated;
create policy ship_fault_gm on public.ship_faults for all to authenticated using(exists(select 1 from public.memberships m where m.campaign_id=ship_faults.campaign_id and m.user_id=auth.uid() and m.role='gm')) with check(exists(select 1 from public.memberships m where m.campaign_id=ship_faults.campaign_id and m.user_id=auth.uid() and m.role='gm'));
create or replace function public.ship_maintenance(p_campaign uuid,p_id uuid,p_period text,p_pay boolean,p_value integer default null,p_critical boolean default false) returns jsonb language plpgsql security invoker set search_path='' as $$
declare s public.crew_state%rowtype; r jsonb; n integer; sev text;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
if length(trim(p_period)) not between 1 and 100 then raise exception 'Period required'; end if;
select * into s from public.crew_state where campaign_id=p_campaign for update;
if not found then raise exception 'Crew missing'; end if;
select body into r from public.gm_records where campaign_id=p_campaign and id='maintenance:'||trim(p_period);
if found then return r; end if;
if p_pay then
perform public.crew_change(p_campaign,p_id,'pay_upkeep','','1','Upkeep '||p_period);
r=jsonb_build_object('paid',true,'cost',s.upkeep,'unpaid',0);
else
n=s.unpaid+1;
if p_value is null or p_value not between 1 and 6 or (p_critical and (n<2 or p_value<>6)) then raise exception 'Valid physical result required'; end if;
sev=case when p_value=6 then 'major' when p_value>=4 then 'minor' else 'wear' end;
perform public.crew_change(p_campaign,p_id,'skip_upkeep','',1,'Upkeep '||p_period);
insert into public.ship_faults(campaign_id,id,period,pool,result,critical,severity,status) values(p_campaign,p_id,trim(p_period),n,p_value,p_critical,sev,case when sev='wear' then 'resolved' else 'pending' end);
r=jsonb_build_object('paid',false,'pool',n,'severity',sev,'fault',p_id,'unpaid',n);
end if;
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'maintenance:'||trim(p_period),r);return r;
end $$;
revoke all on function public.ship_maintenance(uuid,uuid,text,boolean,integer,boolean) from public,anon,authenticated;
grant execute on function public.ship_maintenance(uuid,uuid,text,boolean,integer,boolean) to authenticated;
create or replace function public.ship_fault_step(p_campaign uuid,p_fault uuid,p_op text,p_system text default null,p_description text default '') returns jsonb language plpgsql security invoker set search_path='' as $$
declare f public.ship_faults%rowtype;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
select * into f from public.ship_faults where campaign_id=p_campaign and id=p_fault for update;
if not found then raise exception 'Fault missing'; end if;
if p_op='manifest' then
if f.status<>'pending' then return to_jsonb(f); end if;
if p_system is null or p_system not in ('engines','hull','comms','weapons') or trim(p_description)='' then raise exception 'System and description required'; end if;
if f.severity='major' then perform public.crew_change(p_campaign,gen_random_uuid(),'damage',p_system,1,p_description); end if;
update public.ship_faults set status=case when f.severity='major' then 'resolved' else 'manifested' end,system=p_system,description=p_description where campaign_id=p_campaign and id=p_fault returning * into f;
elsif p_op='field_repair' then
if f.status='resolved' then return to_jsonb(f); end if;
if f.status<>'manifested' or f.severity<>'minor' then raise exception 'Only manifested minor faults support field repair'; end if;
update public.ship_faults set status='resolved',description=description||' | Field repair: '||p_description where campaign_id=p_campaign and id=p_fault returning * into f;
else raise exception 'Unknown fault operation'; end if;
return to_jsonb(f);
end $$;
revoke all on function public.ship_fault_step(uuid,uuid,text,text,text) from public,anon,authenticated;
grant execute on function public.ship_fault_step(uuid,uuid,text,text,text) to authenticated;
update public.gm_records set body=jsonb_set(body,'{ship}',(body->'ship')||'{"comms":2,"quality":0,"status":"Verified Cerberus starting ratings; engines and hull +1 each","modules":{"engines":["Jump Drive"],"hull":[],"comms":["Long-Range Scanner"],"weapons":["Grappler Arm"]},"upgrades":["Brig","Prowess Training","Medical Bay","Stun Weapons"],"maximum":{"engines":4,"hull":2,"comms":4,"weapons":3,"quality":3}}'::jsonb) where campaign_id='771ab98a-9916-4ad1-8f05-683f15ed2ba5' and id='pack';