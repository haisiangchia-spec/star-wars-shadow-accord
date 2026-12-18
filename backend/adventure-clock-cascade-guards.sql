create or replace function public.validate_clock_cascade(p_campaign uuid,p_source text,p_effect jsonb)
returns void language plpgsql stable security invoker set search_path='' as $$
declare source_scope jsonb; target_scope jsonb; target text; delta integer; action text; source_sheet text; target_sheet text;
begin
 target=p_effect->>'target';delta=(p_effect->>'delta')::integer;action=p_effect->>'action';
 if p_source like 'personal:%' then
  select c->>'sheet' into source_sheet from public.gm_records p cross join lateral jsonb_array_elements(p.body->'personalClocks') c where p.campaign_id=p_campaign and p.id='pack' and c->>'id'=substring(p_source from 10);
  if source_sheet is null or target is null or target=p_source then raise exception 'Invalid personal quest effect';end if;
  if target like 'relationship:%' then
   if action is null and delta in (-2,-1,1,2) and not coalesce((p_effect->>'unfinished')::boolean,false) and exists(select 1 from public.gm_records p cross join lateral jsonb_array_elements(p.body->'npcs') n where p.campaign_id=p_campaign and p.id='pack' and n->>'id'=substring(target from 14)) then return;end if;
   raise exception 'Invalid personal relationship effect';
  elsif target like 'personal:%' then
   select c->>'sheet' into target_sheet from public.gm_records p cross join lateral jsonb_array_elements(p.body->'personalClocks') c where p.campaign_id=p_campaign and p.id='pack' and c->>'id'=substring(target from 10);
   if target_sheet is distinct from source_sheet then raise exception 'Personal clock effect must belong to the same character';end if;
  elsif target like 'campaign:%' then
   if target='campaign:FC09' and source_sheet<>'PC03' then raise exception 'Private strategic clock belongs to another character';end if;
   if not exists(select 1 from public.gm_records where campaign_id=p_campaign and id='strategy-state' and (body->'clocks') ? substring(target from 10)) then raise exception 'Unknown campaign clock';end if;
  else raise exception 'Invalid personal quest effect target';end if;
  if (action='activate' and delta is null) or (action is null and delta in (-3,-2,-1,1,2,3,5)) then return;end if;
  raise exception 'Invalid clock effect adjustment';
 end if;
 if p_source like 'campaign:%' then
  if target is null or target=p_source or target not like 'campaign:%' or not exists(select 1 from public.gm_records where campaign_id=p_campaign and id='strategy-state' and (body->'clocks') ? substring(target from 10)) then raise exception 'Invalid linked campaign clock';end if;
  if (action='activate' and delta is null) or (action is null and delta in (-3,-2,-1,1,2,3,5)) then return;end if;
  raise exception 'Invalid campaign clock effect';
 end if;
 if action is not null then raise exception 'Only campaign or personal clocks support activation effects';end if;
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
   -- A reduction must never activate a dormant clock. An unfinished-only
   -- effect must not rewrite a completed milestone. Preserve hard phase gates.
   if target like 'scene:%' then
    target_id=substring(target from 7);
    select body into target_cfg from public.gm_records where campaign_id=new.campaign_id and id='tracker-config:'||target;
    select body into target_old from public.gm_records where campaign_id=new.campaign_id and id='clock:'||target_id for update;
    if delta<0 and target_old->>'ticks' is null then continue;end if;
    if coalesce((effect->>'unfinished')::boolean,false) and coalesce((target_old->>'ticks')::integer,(target_old->>'retainedTicks')::integer,0)>=(target_cfg->>'max')::integer then continue;end if;
   else
    target_id=substring(target from 10);
    select body into st from public.gm_records where campaign_id=new.campaign_id and id='strategy-state';
    if delta<0 and not coalesce((st->'clocks'->target_id->>'active')::boolean,false) then continue;end if;
    if coalesce((effect->>'unfinished')::boolean,false) and (st->'clocks'->target_id->>'ticks')::integer>=(st->'clocks'->target_id->>'size')::integer then continue;end if;
    if target_id='FC13' and st->>'phase'<>'returned' then continue;end if;
    if target_id='FC12' and ((st->'clocks'->'FC01'->>'ticks')::integer<12 or st->'dependencies'->'JD02'->>'status' is distinct from 'met') then continue;end if;
   end if;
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
