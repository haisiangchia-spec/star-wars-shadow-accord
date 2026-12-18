create or replace function public.validate_clock_cascade(p_campaign uuid,p_source text,p_effect jsonb)
returns void language plpgsql stable security invoker set search_path='' as $$
declare source_scope jsonb; target_scope jsonb; target text; delta integer; action text;
begin
 target=p_effect->>'target';delta=(p_effect->>'delta')::integer;action=p_effect->>'action';
 if p_source like 'campaign:%' then
  if target is null or target=p_source or target not like 'campaign:%' or not exists(select 1 from public.gm_records where campaign_id=p_campaign and id='strategy-state' and (body->'clocks') ? substring(target from 10)) then raise exception 'Invalid linked campaign clock';end if;
  if (action='activate' and delta is null) or (action is null and delta in (-3,-2,-1,1,2,3,5)) then return;end if;
  raise exception 'Invalid campaign clock effect';
 end if;
 if action is not null or coalesce((p_effect->>'unfinished')::boolean,false) then raise exception 'Only campaign clocks support activation and unfinished conditions';end if;
 if target is null or delta is null or delta not in (-3,-2,-1,1,2,3,5) then raise exception 'Invalid linked clock adjustment';end if;
 if p_source not like 'scene:%' then raise exception 'Only scene and episode clocks can trigger linked clock shifts';end if;
 source_scope=public.clock_cascade_scope(p_campaign,substring(p_source from 7));
 if source_scope->>'scope'='scene' and target like 'scene:%' then
  target_scope=public.clock_cascade_scope(p_campaign,substring(target from 7));
  if target_scope->>'scope'='episode' and target_scope->>'episode'=source_scope->>'episode' then return;end if;
 elsif source_scope->>'scope'='episode' and target like 'campaign:%' then
  if exists(select 1 from public.gm_records where campaign_id=p_campaign and id='strategy-state' and (body->'clocks') ? substring(target from 10)) then return;end if;
 end if;
 raise exception 'Linked clocks must progress from scene to episode, or episode to campaign';
end $$;


-- Apply all eligible campaign-clock effects inside the originating strategy-state
-- write, before tracker publication. The existing sync trigger sees the final
-- state only. Each consequence/target is claimed once to prevent cycles or
-- repeated effects caused by moving a clock backwards and forwards.
create or replace function public.campaign_clock_effects() returns trigger
language plpgsql security invoker set search_path='' as $$
declare src record; cfg jsonb; rule jsonb; effect jsonb; prev jsonb; current_clock jsonb;
 target_clock jsonb; target_id text; marker text; before_ticks integer; after_ticks integer;
 threshold integer; delta integer; changed boolean; phase text; hit boolean;
begin
 if new.body->'clocks' is not distinct from old.body->'clocks' then return new; end if;
 phase=new.body->>'phase';
 loop
  changed=false;
  for src in select key from jsonb_each(coalesce(new.body->'clocks','{}')) order by key loop
   prev=old.body->'clocks'->src.key; current_clock=new.body->'clocks'->src.key;
   if not coalesce((current_clock->>'active')::boolean,false) or prev is not distinct from current_clock then continue;end if;
   before_ticks=coalesce((prev->>'ticks')::integer,0);after_ticks=(current_clock->>'ticks')::integer;
   select body into cfg from public.gm_records where campaign_id=new.campaign_id and id='tracker-config:campaign:'||src.key;
   for rule in select value from jsonb_array_elements(coalesce(cfg->'rules','[]')) loop
    threshold=(rule->>'at')::integer;
    hit=case when rule->>'direction'='up' then after_ticks>=threshold and (before_ticks<threshold or not coalesce((prev->>'active')::boolean,false)) else after_ticks<=threshold and (before_ticks>threshold or not coalesce((prev->>'active')::boolean,false)) end;
    if not hit then continue;end if;
    for effect in select value from jsonb_array_elements(coalesce(rule->'effects','[]')) loop
     perform public.validate_clock_cascade(new.campaign_id,'campaign:'||src.key,effect);
     target_id=substring(effect->>'target' from 10);
     target_clock=new.body->'clocks'->target_id;
     if target_id='FC13' and phase<>'returned' then continue;end if;
     if target_id='FC12' and ((new.body->'clocks'->'FC01'->>'ticks')::integer<12 or new.body->'dependencies'->'JD02'->>'status' is distinct from 'met') then continue;end if;
     if coalesce((effect->>'unfinished')::boolean,false) and ((target_clock->>'ticks')::integer >= (target_clock->>'size')::integer or (target_id='FC01' and phase not in ('preparing','delayed'))) then continue;end if;
     delta=coalesce((effect->>'delta')::integer,0);
     if delta<0 and not coalesce((target_clock->>'active')::boolean,false) then continue;end if;
     marker='clock-effect:campaign:'||src.key||':'||(rule->>'id')||':'||(effect->>'target');
     insert into public.gm_records(campaign_id,id,body) values(new.campaign_id,marker,jsonb_build_object('source','campaign:'||src.key,'target',effect->>'target','rule',rule->>'id','effect',effect,'before',target_clock,'triggeredAt',now())) on conflict do nothing;
     if not found then continue;end if;
     target_clock=jsonb_set(target_clock,'{active}','true');
     target_clock=jsonb_set(target_clock,'{ticks}',to_jsonb(greatest(0,least((target_clock->>'size')::integer,(target_clock->>'ticks')::integer+delta))));
     if target_clock is distinct from new.body->'clocks'->target_id then
      new.body=jsonb_set(new.body,array['clocks',target_id],target_clock);changed=true;
     end if;
     update public.gm_records set body=body||jsonb_build_object('after',target_clock) where campaign_id=new.campaign_id and id=marker;
    end loop;
   end loop;
  end loop;
  exit when not changed;
 end loop;
 return new;
end $$;
drop trigger if exists campaign_clock_effects_before_update on public.gm_records;
create trigger campaign_clock_effects_before_update before update on public.gm_records for each row when(new.id='strategy-state') execute function public.campaign_clock_effects();
revoke all on function public.campaign_clock_effects() from public,anon,authenticated;
