-- Shorten the dormant post-return consolidation clock. Preserve custom text and threshold IDs.
do $migration$
declare rec record; config jsonb; state jsonb; current_clock jsonb; new_factions jsonb; new_rules jsonb; old_size integer;
begin
 for rec in select campaign_id,body from public.gm_records where id='pack' and exists (select 1 from jsonb_array_elements(body->'factions') c where c->>'id'='FC13' and (c->>'size')::int=12) for update loop
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(rec.campaign_id::text||':strategy',0));
  select body into state from public.gm_records where campaign_id=rec.campaign_id and id='strategy-state' for update;
  current_clock=state->'clocks'->'FC13';
  if current_clock is not null and (coalesce((current_clock->>'ticks')::int,0)<>0 or coalesce((current_clock->>'active')::boolean,false)) then
   raise exception 'FC13 already has live progress or is active; review conversion before resizing';
  end if;
  select jsonb_agg(case when c->>'id'='FC13' then jsonb_set(jsonb_set(c,'{size}','4'),'{rules}',coalesce((select jsonb_agg(jsonb_set(r,'{at}',to_jsonb(ceil((r->>'at')::numeric/3)::int)) order by rn) from jsonb_array_elements(coalesce(c->'rules','[]')) with ordinality rr(r,rn)),'[]')) else c end order by n) into new_factions
   from jsonb_array_elements(rec.body->'factions') with ordinality cc(c,n);
  update public.gm_records set body=jsonb_set(rec.body,'{factions}',new_factions) where campaign_id=rec.campaign_id and id='pack';
  select body into config from public.gm_records where campaign_id=rec.campaign_id and id='tracker-config:campaign:FC13' for update;
  if config is not null and (config->>'max')::int=12 then
   select coalesce(jsonb_agg(jsonb_set(r,'{at}',to_jsonb(ceil((r->>'at')::numeric/3)::int)) order by n),'[]') into new_rules from jsonb_array_elements(config->'rules') with ordinality rr(r,n);
   update public.gm_records set body=jsonb_set(jsonb_set(config,'{max}','4'),'{rules}',new_rules) where campaign_id=rec.campaign_id and id='tracker-config:campaign:FC13';
  end if;
  if current_clock is not null and (current_clock->>'size')::int=12 then
   update public.gm_records set body=jsonb_set(state,'{clocks,FC13,size}','4') where campaign_id=rec.campaign_id and id='strategy-state';
  end if;
 end loop;
end $migration$;