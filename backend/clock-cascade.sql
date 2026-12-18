-- Consequence links are private and travel only up the clock hierarchy.
-- All linked writes are in the same transaction as the originating clock write.
create or replace function public.clock_cascade_scope(p_campaign uuid,p_clock text)
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('episode',e->>'id','scope',case when exists(select 1 from jsonb_array_elements(coalesce(e->'clocks','[]')) c where c->>'id'=p_clock)
 or p_clock=any(array['E01-C01','E01-C05','E02-C02','E02-C03','E03-C02','E04-C03','E04-C05','E04-C06','E05-C02','E05-C06','E06-C01','E06-C05','E07-C02','E07-C05','E08-C04','E09-C02','E09-C06','E10-C02','E10-C08']) then 'episode' else 'scene' end)
 from public.gm_records p cross join lateral jsonb_array_elements(p.body->'episodes') e
 where p.campaign_id=p_campaign and p.id='pack' and (exists(select 1 from jsonb_array_elements(coalesce(e->'clocks','[]')) c where c->>'id'=p_clock)
 or exists(select 1 from jsonb_array_elements(e->'scenes') s cross join lateral jsonb_array_elements(coalesce(s->'clocks','[]')) c where c->>'id'=p_clock))
 limit 1
$$;

create or replace function public.validate_clock_cascade(p_campaign uuid,p_source text,p_effect jsonb)
returns void language plpgsql stable security invoker set search_path='' as $$
declare source_scope jsonb; target_scope jsonb; target text; delta integer;
begin
 target=p_effect->>'target';delta=(p_effect->>'delta')::integer;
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

create or replace function public.clock_cascade_validate_config() returns trigger language plpgsql security invoker set search_path='' as $$
declare rule jsonb; effect jsonb; seen text[];
begin
 for rule in select value from jsonb_array_elements(coalesce(new.body->'rules','[]')) loop
  seen='{}';
  for effect in select value from jsonb_array_elements(coalesce(rule->'effects','[]')) loop
   perform public.validate_clock_cascade(new.campaign_id,substring(new.id from 16),effect);
   if effect->>'target'=any(seen) then raise exception 'Duplicate linked clock in one consequence';end if;
   seen=array_append(seen,effect->>'target');
  end loop;
 end loop;
 return new;
end $$;
drop trigger if exists clock_cascade_validate on public.gm_records;
create trigger clock_cascade_validate before insert or update on public.gm_records for each row when(new.id like 'tracker-config:%') execute function public.clock_cascade_validate_config();

create or replace function public.clock_cascade_on_tick() returns trigger language plpgsql security invoker set search_path='' as $$
declare cfg jsonb; rule jsonb; effect jsonb; target text; source text; marker text; source_scope jsonb; target_id text; target_cfg jsonb; target_old jsonb; st jsonb; result jsonb; prior integer; current integer; threshold integer; delta integer; target_prior integer; target_new integer; why text; hit boolean;
begin
 if new.body->>'ticks' is null then return new;end if;
 source='scene:'||substring(new.id from 7);
 current=(new.body->>'ticks')::integer;
 prior=case when tg_op='UPDATE' then coalesce((old.body->>'ticks')::integer,(old.body->>'retainedTicks')::integer,0) else 0 end;
 if prior=current then return new;end if;
 select body into cfg from public.gm_records where campaign_id=new.campaign_id and id='tracker-config:'||source;
 if cfg is null then return new;end if;
 for rule in select value from jsonb_array_elements(coalesce(cfg->'rules','[]')) loop
  threshold=(rule->>'at')::integer;
  hit=(rule->>'direction'='up' and prior<threshold and current>=threshold) or (rule->>'direction'='down' and prior>threshold and current<=threshold);
  if not hit then continue;end if;
  for effect in select value from jsonb_array_elements(coalesce(rule->'effects','[]')) loop
   target=effect->>'target';delta=(effect->>'delta')::integer;
   marker='clock-effect:'||source||':'||(rule->>'id')||':'||target;
   perform public.validate_clock_cascade(new.campaign_id,source,effect);
   -- Claim once before any downstream write. Rollback removes the claim on failure.
   insert into public.gm_records(campaign_id,id,body) values(new.campaign_id,marker,jsonb_build_object('source',source,'target',target,'rule',rule->>'id','delta',delta,'triggeredAt',now())) on conflict do nothing;
   if not found then continue; end if;
   why=coalesce(cfg->>'title',source)||': '||coalesce(rule->>'text','Threshold reached');
   if target like 'scene:%' then
    target_id=substring(target from 7);
    select body into target_cfg from public.gm_records where campaign_id=new.campaign_id and id='tracker-config:'||target;
    if target_cfg is null then raise exception 'Linked episode clock is not configured';end if;
    select body into target_old from public.gm_records where campaign_id=new.campaign_id and id='clock:'||target_id for update;
    target_prior=coalesce((target_old->>'ticks')::integer,(target_old->>'retainedTicks')::integer,0);
    target_new=greatest((target_cfg->>'min')::integer,least((target_cfg->>'max')::integer,target_prior+delta));
    insert into public.gm_records(campaign_id,id,body) values(new.campaign_id,'clock:'||target_id,coalesce(target_old,'{}')||jsonb_build_object('ticks',target_new,'retainedTicks',target_new)) on conflict(campaign_id,id) do update set body=excluded.body;
    update public.reveals set body=body||jsonb_build_object('text',target_new::text||'/'||(target_cfg->>'max'),'active',true,'updatedAt',now()) where campaign_id=new.campaign_id and id='clock:'||target_id and recipient is null;
    result=jsonb_build_object('before',target_prior,'after',target_new);
   else
    target_id=substring(target from 10);
    select body into st from public.gm_records where campaign_id=new.campaign_id and id='strategy-state';
    if not coalesce((st->'clocks'->target_id->>'active')::boolean,false) then
     perform public.strategy_step(new.campaign_id,gen_random_uuid(),'clock',target_id,'activate',(st->>'day')::integer,why,marker);
    end if;
    result=public.strategy_step(new.campaign_id,gen_random_uuid(),'clock',target_id,delta::text,(st->>'day')::integer,why,marker);
   end if;
   update public.gm_records set body=body||jsonb_build_object('result',result) where campaign_id=new.campaign_id and id=marker;
  end loop;
 end loop;
 return new;
end $$;
drop trigger if exists tracker_linked_clock_change on public.gm_records;
create trigger tracker_linked_clock_change after insert or update on public.gm_records for each row when(new.id like 'clock:%') execute function public.clock_cascade_on_tick();
revoke all on function public.clock_cascade_scope(uuid,text),public.validate_clock_cascade(uuid,text,jsonb),public.clock_cascade_validate_config(),public.clock_cascade_on_tick() from public,anon,authenticated;
grant execute on function public.clock_cascade_scope(uuid,text),public.validate_clock_cascade(uuid,text,jsonb) to authenticated;
