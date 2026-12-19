CREATE OR REPLACE FUNCTION public.tracker_append_shift(p_campaign uuid, p_key text, p_before integer, p_after integer, p_activated boolean DEFAULT false, p_context jsonb DEFAULT NULL::jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare ctx jsonb; entry jsonb; reveal_key text;
begin
 if (public.tracker_shift_context()->>'rollbackKey')=p_key then return;end if;
 if p_before=p_after and not p_activated then return;end if;
 if not exists(select 1 from public.gm_records where campaign_id=p_campaign and id='tracker-config:'||p_key) then return;end if;
 ctx=coalesce(p_context,public.tracker_shift_context());
 entry=jsonb_build_object('reference',coalesce(nullif(ctx->>'reference',''),'Campaign activity'),'reason',coalesce(nullif(ctx->>'reason',''),'Confirmed clock adjustment'),'before',p_before,'after',p_after,'delta',p_after-p_before,'activated',p_activated,'at',clock_timestamp());
 if ctx->>'manualKey'=p_key and ctx ? 'manualId' then
  entry=entry||jsonb_build_object('manual',true,'manualId',ctx->>'manualId','reference',coalesce(ctx->>'manualReference',''));
 end if;
 if ctx ? 'publicReference' then entry=entry||jsonb_build_object('publicReference',ctx->>'publicReference');end if;
 if ctx ? 'publicReason' then entry=entry||jsonb_build_object('publicReason',ctx->>'publicReason');end if;
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,'tracker-shifts:'||p_key,jsonb_build_array(entry)) on conflict(campaign_id,id) do update set body=public.gm_records.body||excluded.body;
 reveal_key=case when p_key='campaign:FC09' then 'personal:FC09' else p_key end;
 update public.reveals set body=body||jsonb_build_object('shifts',public.tracker_shift_public(p_campaign,p_key)) where campaign_id=p_campaign and id='tracker:'||reveal_key;
end $function$;

CREATE OR REPLACE FUNCTION public.manual_tracker_shift(p_campaign uuid, p_id uuid, p_key text, p_delta integer, p_reference text, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare ctx jsonb; r jsonb; st jsonb; day_no integer; target text; k text;
begin
 if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
 if p_id is null or p_delta is null or p_delta=0 or trim(coalesce(p_reason,''))='' then raise exception 'Shift and reason required';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
 k='manual-shift:'||p_id::text;select body into r from public.gm_records where campaign_id=p_campaign and id=k;if found then return r;end if;
 ctx=public.tracker_shift_context();perform set_config('shadow.shift_context',jsonb_build_object('reference',coalesce(nullif(trim(p_reference),''),'Manual progress'),'reason',trim(p_reason),'manualKey',p_key,'manualId',p_id::text,'manualReference',coalesce(trim(p_reference),''))::text,true);
 target=split_part(p_key,':',2);
 if p_key like 'campaign:%' then
  select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';day_no=(st->>'day')::integer;
  r=public.strategy_step(p_campaign,p_id,'clock',target,case when coalesce((st->'clocks'->target->>'active')::boolean,false) then p_delta::text else 'stage:'||p_delta::text end,day_no,p_reason,coalesce(nullif(trim(p_reference),''),'Manual progress'));
 elsif p_key like 'personal:%' then
  r=public.personal_tracker_step(p_campaign,p_id,target,p_delta,null,p_reason);
 elsif p_key like 'faction:%' then
  r=public.change_faction_status(p_campaign,p_id,target,p_delta,p_reason);
 else raise exception 'Unknown manual clock target';end if;
 if not exists(select 1 from public.gm_records g cross join lateral jsonb_array_elements(g.body) x where g.campaign_id=p_campaign and g.id='tracker-shifts:'||p_key and x->>'manualId'=p_id::text) then raise exception 'No change to clock progress'; end if;
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,k,coalesce(r,'{}'));
 perform set_config('shadow.shift_context',ctx::text,true);return r;
end $function$;

CREATE OR REPLACE FUNCTION public.tracker_shift_public(p_campaign uuid, p_key text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select coalesce(jsonb_agg(jsonb_build_object('reference',coalesce(s->>'publicReference',s->>'reference'),'reason',coalesce(s->>'publicReason',s->>'reason'),'before',s->'before','after',s->'after','delta',s->'delta','activated',s->'activated','at',s->'at','manual',coalesce(s->'manual','false'::jsonb)) order by n),'[]')
 from public.gm_records g cross join lateral jsonb_array_elements(g.body) with ordinality a(s,n)
 where g.campaign_id=p_campaign and g.id='tracker-shifts:'||p_key
$function$;

CREATE OR REPLACE FUNCTION public.tracker_sync(p_campaign uuid, p_key text, p_before integer, p_value integer, p_active boolean, p_peak integer DEFAULT NULL::integer)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare cfg jsonb; prior jsonb; fired jsonb; rule jsonb; rid text; threshold integer; direction text; hit boolean; results jsonb:='[]'::jsonb; audience text; recipient_id uuid; public_body jsonb; reveal_key text:=p_key;
begin
if p_key='campaign:FC09' then
 audience='PC03';reveal_key='personal:FC09';
 select owner_id into recipient_id from public.character_sheets where campaign_id=p_campaign and id=audience;
 delete from public.reveals where campaign_id=p_campaign and id='tracker:campaign:FC09';
elsif p_key like 'personal:%' then
 select c->>'sheet' into audience from public.gm_records p cross join lateral jsonb_array_elements(coalesce(p.body->'personalClocks','[]')) c where p.campaign_id=p_campaign and p.id='pack' and c->>'id'=substring(p_key from 10);
 if audience not in ('PC01','PC02','PC03') or audience is null then raise exception 'Personal clock requires an assigned protagonist';end if;
 select owner_id into recipient_id from public.character_sheets where campaign_id=p_campaign and id=audience;
end if;
select body into cfg from public.gm_records where campaign_id=p_campaign and id='tracker-config:'||p_key;
if cfg is null then return; end if;
select body into prior from public.gm_records where campaign_id=p_campaign and id='tracker-state:'||p_key for update;
fired=coalesce(prior->'fired','{}'::jsonb);
for rule in select value from jsonb_array_elements(coalesce(cfg->'rules','[]'::jsonb)) loop
 rid=rule->>'id'; threshold=(rule->>'at')::integer; direction=rule->>'direction';
 if rid is null or threshold is null or direction not in ('up','down') then continue; end if;
 hit=false;
 if p_active and p_value is not null and (public.tracker_shift_context()->>'rollbackKey') is distinct from p_key then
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
 public_body=jsonb_build_object('kind','tracker','title',cfg->>'title','text',coalesce(cfg->>'description',''),'value',p_value,'min',(cfg->>'min')::integer,'max',(cfg->>'max')::integer,'active',p_active,'consequences',results,'shifts',public.tracker_shift_public(p_campaign,p_key),'group',split_part(reveal_key,':',1),'updatedAt',now());
 if audience is not null then public_body=public_body||jsonb_build_object('sheet',audience);end if;
 insert into public.reveals(campaign_id,id,recipient,body) values(p_campaign,'tracker:'||reveal_key,recipient_id,public_body)
 on conflict(campaign_id,id) do update set body=excluded.body,recipient=excluded.recipient;
else delete from public.reveals where campaign_id=p_campaign and id='tracker:'||reveal_key;
end if;
end $function$;

CREATE OR REPLACE FUNCTION public.campaign_clock_effects()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare src record; cfg jsonb; rule jsonb; effect jsonb; prev jsonb; current_clock jsonb;
 target_clock jsonb; target_id text; marker text; before_ticks integer; after_ticks integer;
 threshold integer; delta integer; changed boolean; phase text; hit boolean;
begin
 if public.tracker_shift_context() ? 'rollbackKey' then return new; end if;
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
      perform public.tracker_append_shift(new.campaign_id,'campaign:'||target_id,(new.body->'clocks'->target_id->>'ticks')::integer,(target_clock->>'ticks')::integer,not coalesce((new.body->'clocks'->target_id->>'active')::boolean,false),public.tracker_link_context(new.campaign_id,'campaign:'||src.key,'campaign:'||target_id,cfg,rule));
      new.body=jsonb_set(new.body,array['clocks',target_id],target_clock);changed=true;
     end if;
     update public.gm_records set body=body||jsonb_build_object('after',target_clock) where campaign_id=new.campaign_id and id=marker;
    end loop;
   end loop;
  end loop;
  exit when not changed;
 end loop;
 return new;
end $function$;

CREATE OR REPLACE FUNCTION public.personal_clock_effects()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare source text; source_spec jsonb; cfg jsonb; rule jsonb; effect jsonb; target text; target_id text; marker text; target_spec jsonb; target_clock jsonb; st jsonb; result jsonb; before_ticks integer; after_ticks integer; threshold integer; delta integer; sheet text; score integer; next_score integer; hit boolean; day_no integer; old_ctx jsonb;
begin
 if public.tracker_shift_context() ? 'rollbackKey' then return new; end if;
 if not coalesce((new.body->>'active')::boolean,true) then return new;end if;
 source='personal:'||substring(new.id from 16);
 select c into source_spec from public.gm_records p cross join lateral jsonb_array_elements(p.body->'personalClocks') c where p.campaign_id=new.campaign_id and p.id='pack' and c->>'id'=substring(source from 10);
 if source_spec is null then return new;end if;
 sheet=source_spec->>'sheet';
 before_ticks=case when tg_op='UPDATE' and not coalesce((old.body->>'active')::boolean,true) then 0 when tg_op='UPDATE' then coalesce((old.body->>'ticks')::integer,(source_spec->>'initial')::integer) else (source_spec->>'initial')::integer end;
 after_ticks=(new.body->>'ticks')::integer;
 if before_ticks=after_ticks then return new;end if;
 select body into cfg from public.gm_records where campaign_id=new.campaign_id and id='tracker-config:'||source;
 for rule in select value from jsonb_array_elements(coalesce(cfg->'rules','[]')) loop
  threshold=(rule->>'at')::integer;
  hit=(rule->>'direction'='up' and before_ticks<threshold and after_ticks>=threshold) or (rule->>'direction'='down' and before_ticks>threshold and after_ticks<=threshold);
  if not hit then continue;end if;
  for effect in select value from jsonb_array_elements(coalesce(rule->'effects','[]')) loop
   perform public.validate_clock_cascade(new.campaign_id,source,effect);
   target=effect->>'target';delta=coalesce((effect->>'delta')::integer,0);
   select body into st from public.gm_records where campaign_id=new.campaign_id and id='strategy-state';
   day_no=(st->>'day')::integer;
   if target like 'relationship:%' then
    target_id=substring(target from 14);
    select coalesce((body->>'trust')::integer,0) into score from public.gm_records where campaign_id=new.campaign_id and id='relationship:'||sheet||':'||target_id;
    score=coalesce(score,0);next_score=greatest(-2,least(2,score+delta));
   elsif target like 'campaign:%' then
    target_id=substring(target from 10);target_clock=st->'clocks'->target_id;
    if target_id='FC13' and st->>'phase'<>'returned' then continue;end if;
    if target_id='FC12' and ((st->'clocks'->'FC01'->>'ticks')::integer<12 or st->'dependencies'->'JD02'->>'status' is distinct from 'met') then continue;end if;
   else
    target_id=substring(target from 10);
    select c into target_spec from public.gm_records p cross join lateral jsonb_array_elements(p.body->'personalClocks') c where p.campaign_id=new.campaign_id and p.id='pack' and c->>'id'=target_id;
    select body into target_clock from public.gm_records where campaign_id=new.campaign_id and id='personal-clock:'||target_id;
    target_clock=coalesce(target_clock,jsonb_build_object('ticks',target_spec->'initial','size',target_spec->'size','active',true));
   end if;
   if target not like 'relationship:%' then
    if coalesce((effect->>'unfinished')::boolean,false) and (target_clock->>'ticks')::integer >= (target_clock->>'size')::integer then continue;end if;
    if delta<0 and not coalesce((target_clock->>'active')::boolean,true) then continue;end if;
   end if;
   marker='clock-effect:'||source||':'||(rule->>'id')||':'||target;
   insert into public.gm_records(campaign_id,id,body) values(new.campaign_id,marker,jsonb_build_object('source',source,'rule',rule->>'id','target',target,'effect',effect,'triggeredAt',now())) on conflict do nothing;
   if not found then continue;end if;
   old_ctx=public.tracker_shift_context();perform set_config('shadow.shift_context',public.tracker_link_context(new.campaign_id,source,target,cfg,rule)::text,true);
   if target like 'relationship:%' then
    perform public.save_npc_relationships(new.campaign_id,target_id,jsonb_build_array(jsonb_build_object('sheet',sheet,'expected',score,'trust',next_score)));
    result=jsonb_build_object('before',score,'after',next_score);
   elsif target like 'campaign:%' then
    if not coalesce((target_clock->>'active')::boolean,false) then
     result=public.strategy_step(new.campaign_id,gen_random_uuid(),'clock',target_id,'activate',day_no,'Confirmed personal quest consequence',marker);
    end if;
    if delta<>0 then result=public.strategy_step(new.campaign_id,gen_random_uuid(),'clock',target_id,delta::text,day_no,'Confirmed personal quest consequence',marker);end if;
   else
    if not coalesce((target_clock->>'active')::boolean,true) then result=public.personal_tracker_step(new.campaign_id,gen_random_uuid(),target_id,null,true,'Confirmed personal quest consequence');end if;
    if delta<>0 then result=public.personal_tracker_step(new.campaign_id,gen_random_uuid(),target_id,delta,null,'Confirmed personal quest consequence');end if;
   end if;
   update public.gm_records set body=body||jsonb_build_object('result',result) where campaign_id=new.campaign_id and id=marker;
   perform set_config('shadow.shift_context',old_ctx::text,true);
  end loop;
 end loop;
 return new;
end $function$;

CREATE OR REPLACE FUNCTION public.manual_tracker_activate(p_campaign uuid,p_id uuid,p_key text,p_reference text,p_reason text)
RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' AS $function$
declare ctx jsonb; r jsonb; st jsonb; target text; k text;
begin
 if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
 if p_id is null or trim(coalesce(p_reason,''))='' then raise exception 'Reason required';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
 k='manual-activation:'||p_id::text;
 select body into r from public.gm_records where campaign_id=p_campaign and id=k;if found then return r;end if;
 ctx=public.tracker_shift_context();
 perform set_config('shadow.shift_context',jsonb_build_object('reference',coalesce(nullif(trim(p_reference),''),'Manual progress'),'reason',trim(p_reason),'manualKey',p_key,'manualId',p_id::text,'manualReference',coalesce(trim(p_reference),''))::text,true);
 target=split_part(p_key,':',2);
 if p_key like 'campaign:%' then
  select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';
  r=public.strategy_step(p_campaign,p_id,'clock',target,'activate',(st->>'day')::integer,p_reason,coalesce(nullif(trim(p_reference),''),'Manual progress'));
 elsif p_key like 'personal:%' then
  r=public.personal_tracker_step(p_campaign,p_id,target,null,true,p_reason);
 else raise exception 'Unknown activation target';end if;
 if not exists(select 1 from public.gm_records g cross join lateral jsonb_array_elements(g.body) x where g.campaign_id=p_campaign and g.id='tracker-shifts:'||p_key and x->>'manualId'=p_id::text) then raise exception 'Clock is already active or unavailable';end if;
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,k,coalesce(r,'{}'));
 perform set_config('shadow.shift_context',ctx::text,true);return r;
end $function$;
revoke all on function public.manual_tracker_activate(uuid,uuid,text,text,text) from public,anon;
grant execute on function public.manual_tracker_activate(uuid,uuid,text,text,text) to authenticated;

CREATE OR REPLACE FUNCTION public.rollback_manual_tracker_record(p_campaign uuid,p_key text,p_manual_id uuid)
RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' AS $function$
declare ledger jsonb; item jsonb; updated jsonb; ctx jsonb; st jsonb; target text; k text; current_value integer; before_value integer; after_value integer; activated boolean; active_now boolean; reveal_key text;
begin
 if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
 select body into ledger from public.gm_records where campaign_id=p_campaign and id='tracker-shifts:'||p_key for update;
 item=ledger->-1;
 if p_manual_id is null or item is null or not coalesce((item->>'manual')::boolean,false) or item->>'manualId' is distinct from p_manual_id::text then raise exception 'Only the most recent clock change can be rolled back. Undo newer changes first.';end if;
 before_value=(item->>'before')::integer;after_value=(item->>'after')::integer;activated=coalesce((item->>'activated')::boolean,false);
 target=split_part(p_key,':',2);
 if p_key like 'campaign:%' then
  select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state' for update;
  k='strategy-state';current_value=(st->'clocks'->target->>'ticks')::integer;active_now=(st->'clocks'->target->>'active')::boolean;
  updated=jsonb_set(st,array['clocks',target,'ticks'],to_jsonb(before_value));
  if activated then updated=jsonb_set(updated,array['clocks',target,'active'],'false');end if;
  updated=jsonb_set(updated,'{revision}',to_jsonb(coalesce((st->>'revision')::integer,0)+1));
 elsif p_key like 'personal:%' then
  k='personal-clock:'||target;
  select body into st from public.gm_records where campaign_id=p_campaign and id=k for update;
  current_value=(st->>'ticks')::integer;active_now=coalesce((st->>'active')::boolean,true);
  updated=jsonb_set(st,'{ticks}',to_jsonb(before_value));
  if activated then updated=jsonb_set(updated,'{active}','false');end if;
 elsif p_key like 'faction:%' then
  if activated then raise exception 'Invalid faction activation';end if;
  select status into current_value from public.faction_status where campaign_id=p_campaign and faction=target for update;
  active_now=true;
 else raise exception 'Unknown rollback target';end if;
 if current_value is distinct from after_value or (activated and active_now is distinct from true) then raise exception 'Clock changed after this record; rollback not safe';end if;
 ctx=public.tracker_shift_context();
 perform set_config('shadow.shift_context',jsonb_build_object('rollbackKey',p_key)::text,true);
 update public.gm_records set body=ledger-(-1) where campaign_id=p_campaign and id='tracker-shifts:'||p_key;
 if p_key like 'faction:%' then
  update public.faction_status set status=before_value where campaign_id=p_campaign and faction=target;
 else
  update public.gm_records set body=updated where campaign_id=p_campaign and id=k;
 end if;
 reveal_key=case when p_key='campaign:FC09' then 'personal:FC09' else p_key end;
 update public.reveals set body=body||jsonb_build_object('shifts',public.tracker_shift_public(p_campaign,p_key)) where campaign_id=p_campaign and id='tracker:'||reveal_key;
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,'manual-rollback:'||p_manual_id::text,jsonb_build_object('key',p_key,'record',item,'rolledBackAt',clock_timestamp()));
 perform set_config('shadow.shift_context',ctx::text,true);
 return jsonb_build_object('value',before_value,'active',case when activated then false else active_now end);
end $function$;
revoke all on function public.rollback_manual_tracker_record(uuid,text,uuid) from public,anon;
grant execute on function public.rollback_manual_tracker_record(uuid,text,uuid) to authenticated;

-- Tag only unambiguous legacy campaign manual shifts, without changing their progress.
with candidates as (
 select g.campaign_id,g.id,ord,m.id as event_id,
 count(*) over(partition by g.campaign_id,g.id,ord) as ledger_matches,
 count(*) over(partition by m.campaign_id,m.id) as event_matches
 from public.gm_records g
 cross join lateral jsonb_array_elements(case when g.id like 'tracker-shifts:campaign:%' then g.body else '[]'::jsonb end) with ordinality h(entry,ord)
 join public.gm_records m on m.campaign_id=g.campaign_id and m.id like 'manual-shift:%'
 and g.id='tracker-shifts:campaign:'||(m.body->>'target')
 and m.body->>'operation'='clock' and m.body->>'reason'=h.entry->>'reason'
 and m.body->>'source'=h.entry->>'reference'
 and case when regexp_replace(m.body->>'value','^stage:','') ~ '^-?[0-9]+$'
 then sign(regexp_replace(m.body->>'value','^stage:','')::integer)=sign((h.entry->>'delta')::integer)
 and abs(regexp_replace(m.body->>'value','^stage:','')::integer)>=abs((h.entry->>'delta')::integer) else false end
 where not coalesce((h.entry->>'manual')::boolean,false) and not coalesce((h.entry->>'activated')::boolean,false)
), matched as (select * from candidates where ledger_matches=1 and event_matches=1),
rewritten as (
 select g.campaign_id,g.id,jsonb_agg(case when m.event_id is not null then h.entry||jsonb_build_object('manual',true,'manualId',substring(m.event_id from 14)) else h.entry end order by h.ord) as body
 from public.gm_records g cross join lateral jsonb_array_elements(case when g.id like 'tracker-shifts:campaign:%' then g.body else '[]'::jsonb end) with ordinality h(entry,ord)
 left join matched m on m.campaign_id=g.campaign_id and m.id=g.id and m.ord=h.ord
 group by g.campaign_id,g.id having count(m.event_id)>0
)
update public.gm_records g set body=r.body from rewritten r where g.campaign_id=r.campaign_id and g.id=r.id;
update public.reveals r set body=r.body||jsonb_build_object('shifts',public.tracker_shift_public(r.campaign_id,case when r.id='tracker:personal:FC09' then 'campaign:FC09' else substring(r.id from 9) end))
where r.id like 'tracker:campaign:%' or r.id='tracker:personal:FC09';