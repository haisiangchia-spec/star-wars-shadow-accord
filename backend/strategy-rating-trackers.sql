create or replace function public.tracker_gm_record_changed() returns trigger language plpgsql security invoker set search_path='' as $$
declare k text; v jsonb; previous jsonb; source jsonb; subtype text; obj text; pressure public.system_pressure%rowtype; faction integer;
begin
if new.id='strategy-state' then
 for k,v in select key,value from jsonb_each(coalesce(new.body->'clocks','{}'::jsonb)) loop
  previous=case when tg_op='UPDATE' then old.body->'clocks'->k else null end;
  if previous is distinct from v then perform public.tracker_sync(new.campaign_id,'campaign:'||k,case when coalesce((previous->>'active')::boolean,false) then (previous->>'ticks')::integer else null end,(v->>'ticks')::integer,coalesce((v->>'active')::boolean,false)); end if;
 end loop;
 for k,v in select key,value from jsonb_each(coalesce(new.body->'ratings','{}'::jsonb)) loop
  previous=case when tg_op='UPDATE' then old.body->'ratings'->k else null end;
  if previous is distinct from v then perform public.tracker_sync(new.campaign_id,'rating:'||k,(previous#>>'{}')::integer,(v#>>'{}')::integer,true);end if;
 end loop;
elsif new.id like 'clock:%' then
 perform public.tracker_sync(new.campaign_id,'scene:'||substring(new.id from 7),case when tg_op='UPDATE' then (old.body->>'ticks')::integer else null end,(new.body->>'ticks')::integer,new.body->>'ticks' is not null);
elsif new.id like 'tracker-config:%' then
 if jsonb_typeof(new.body->'rules') is distinct from 'array' or trim(coalesce(new.body->>'title',''))='' or (new.body->>'min')::integer >= (new.body->>'max')::integer then raise exception 'Invalid tracker configuration';end if;
 k=substring(new.id from 16);subtype=split_part(k,':',1);obj=substring(k from length(subtype)+2);
 if subtype='campaign' then
  select body->'clocks'->obj into source from public.gm_records where campaign_id=new.campaign_id and id='strategy-state';
  perform public.tracker_sync(new.campaign_id,k,null,coalesce((source->>'ticks')::integer,0),coalesce((source->>'active')::boolean,false));
 elsif subtype='rating' then
  select body->'ratings'->obj into source from public.gm_records where campaign_id=new.campaign_id and id='strategy-state';
  perform public.tracker_sync(new.campaign_id,k,null,coalesce((source#>>'{}')::integer,0),true);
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

do $$ declare r record; k text; v jsonb; begin
for r in select campaign_id,body from public.gm_records where id='strategy-state' loop
 for k,v in select key,value from jsonb_each(coalesce(r.body->'ratings','{}'::jsonb)) loop
  perform public.tracker_default(r.campaign_id,'rating:'||k,k,0,5,false,jsonb_build_array(public.tracker_rule('completion',5,'up','The strategic rating has reached its maximum. Review the fictional implications.')));
 end loop;
end loop;end $$;
