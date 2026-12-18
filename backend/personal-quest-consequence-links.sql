-- Private personal quests use current character ownership, never party-wide publication.
drop policy if exists read_reveals on public.reveals;
create policy read_reveals on public.reveals for select to authenticated using (
 exists(select 1 from public.memberships m where m.campaign_id=reveals.campaign_id and m.user_id=auth.uid()
 and (m.role='gm' or (case when reveals.id like 'tracker:personal:%' then exists(
 select 1 from public.character_sheets s where s.campaign_id=reveals.campaign_id and s.id=reveals.body->>'sheet' and s.owner_id=auth.uid() and not coalesce((s.body->>'slot_reserved')::boolean,false))
 else reveals.id<>'tracker:campaign:FC09' and (reveals.recipient is null or reveals.recipient=auth.uid()) end)))
);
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
 public_body=jsonb_build_object('kind','tracker','title',cfg->>'title','text',coalesce(cfg->>'description',''),'value',p_value,'min',(cfg->>'min')::integer,'max',(cfg->>'max')::integer,'active',p_active,'consequences',results,'group',split_part(reveal_key,':',1),'updatedAt',now());
 if audience is not null then public_body=public_body||jsonb_build_object('sheet',audience);end if;
 insert into public.reveals(campaign_id,id,recipient,body) values(p_campaign,'tracker:'||reveal_key,recipient_id,public_body)
 on conflict(campaign_id,id) do update set body=excluded.body,recipient=excluded.recipient;
else delete from public.reveals where campaign_id=p_campaign and id='tracker:'||reveal_key;
end if;
end $function$
;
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



-- A private quest can affect its owner's relationship, another quest owned by
-- that PC, or a campaign clock. No private source metadata enters reveals.
create or replace function public.personal_clock_effects() returns trigger
language plpgsql security invoker set search_path='' as $$
declare source text; source_spec jsonb; cfg jsonb; rule jsonb; effect jsonb; target text; target_id text; marker text; target_spec jsonb; target_clock jsonb; st jsonb; result jsonb; before_ticks integer; after_ticks integer; threshold integer; delta integer; sheet text; score integer; next_score integer; hit boolean; day_no integer;
begin
 if not coalesce((new.body->>'active')::boolean,true) then return new;end if;
 source='personal:'||substring(new.id from 16);
 select c into source_spec from public.gm_records p cross join lateral jsonb_array_elements(p.body->'personalClocks') c where p.campaign_id=new.campaign_id and p.id='pack' and c->>'id'=substring(source from 10);
 if source_spec is null then return new;end if;
 sheet=source_spec->>'sheet';
 before_ticks=case when tg_op='UPDATE' then coalesce((old.body->>'ticks')::integer,(source_spec->>'initial')::integer) else (source_spec->>'initial')::integer end;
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
  end loop;
 end loop;
 return new;
end $$;
drop trigger if exists personal_clock_effects_after_write on public.gm_records;
create trigger personal_clock_effects_after_write after insert or update on public.gm_records for each row when(new.id like 'personal-clock:%') execute function public.personal_clock_effects();
revoke all on function public.personal_clock_effects() from public,anon,authenticated;
-- Existing FC09 config/progress remains canonical so older scene and faction
-- references still operate. Its reveal is now strictly owned by the Survivor.
delete from public.reveals where id='tracker:campaign:FC09';
update public.gm_records set body=body where id='tracker-config:campaign:FC09';
