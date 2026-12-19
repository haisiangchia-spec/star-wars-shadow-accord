create or replace function public.apply_resolution_action(p_campaign uuid,p_episode text,p_rule jsonb,p_source text default '',p_public jsonb default null)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare pack jsonb; ep jsonb; st jsonb; rule jsonb; sc jsonb; c jsonb; old jsonb; result jsonb; marker text; target text; kind text; rid text; src text; why text; delta integer; before_value integer; after_value integer; day integer; slot text; ref text; reveal_key text; old_ctx jsonb; scene_ref text;
begin
 if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
 rid=p_rule->>'id'; kind=p_rule->>'kind'; target=p_rule->>'target';
 if rid is null or rid !~ '^[A-Za-z0-9:_-]{1,150}$' then raise exception 'Invalid consequence ID'; end if;
 marker='resolution-action:'||p_episode||':'||rid;
 select body into result from public.gm_records where campaign_id=p_campaign and id=marker;
 if found then return result; end if;
 if exists(select 1 from public.gm_records where campaign_id=p_campaign and id='episode-final:'||p_episode) then raise exception 'Episode already finalized';end if;
 select body into pack from public.gm_records where campaign_id=p_campaign and id='pack';
 select e into ep from jsonb_array_elements(pack->'episodes') e where e->>'id'=p_episode;
 if ep is null then raise exception 'Unknown episode'; end if;
 select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';
 day=(st->>'day')::integer;
 if kind in ('campaign','personal') then
  select r into rule from jsonb_array_elements(pack->'episodeResolution') e cross join lateral jsonb_array_elements(e->'checks') r where e->>'id'=p_episode and r->>'id'=rid;
 elsif kind='scene' then
  select s into sc from jsonb_array_elements(ep->'scenes') s where s->>'id'=p_rule->>'scene';
  select r into rule from jsonb_array_elements(coalesce(sc->'consequences','[]')) with ordinality x(r,n) where rid=(sc->>'id')||':rule:'||(n-1)::text;
  if rule is not null then rule=rule||jsonb_build_object('target',rule->>'clock');
  else select body into rule from public.gm_records where campaign_id=p_campaign and id='resolution-rule:'||p_episode||':'||rid and body->>'kind'='scene' and body->>'scene'=p_rule->>'scene'; end if;
 elsif kind='relationship' then
  select body into rule from public.gm_records where campaign_id=p_campaign and id='resolution-rule:'||p_episode||':'||rid;
 elsif kind='plot' then
  if rid<>'plot:'||target then raise exception 'Invalid plot consequence';end if;
  rule=p_rule;
 else raise exception 'Unsupported consequence'; end if;
 if rule is null or rule->>'target' is distinct from target then raise exception 'Unknown consequence';end if;
 why=coalesce(nullif(rule->>'condition',''),rule->>'label','Fulfilled scene condition');
 src=coalesce(nullif(trim(p_source),''),p_episode||':'||rid);
 old_ctx=public.tracker_shift_context();
 select (s->>'id')||' · '||(s->>'title') into scene_ref from jsonb_array_elements(ep->'scenes') s where s->>'id'=p_rule->>'scene';
 if kind in ('campaign','personal') and coalesce(jsonb_array_length(rule->'scenes'),0)>0 and (scene_ref is null or not (rule->'scenes') ? (p_rule->>'scene')) then raise exception 'Select the scene where the condition occurred';end if;
 perform set_config('shadow.shift_context',jsonb_build_object('reference',coalesce(scene_ref,p_episode||' · Episode resolution'),'reason',why)::text,true);
 if kind='campaign' then
  if exists(select 1 from public.gm_records where campaign_id=p_campaign and id='episode-final:'||p_episode) then raise exception 'Episode already finalized';end if;
  if target='FC05' and rule->>'action' is distinct from 'activate' then
   if trim(coalesce(p_source,''))='' then raise exception 'Unique evidence source required';end if;
   if exists(select 1 from public.gm_records where campaign_id=p_campaign and id='evidence-credit:'||lower(src)) then raise exception 'Evidence already credited: %',src;end if;
  end if;
  if rule->>'action'='activate' then
   if not coalesce((st->'clocks'->target->>'active')::boolean,false) then
    result=public.strategy_step(p_campaign,gen_random_uuid(),'clock',target,'activate',day,why,src);
   else perform set_config('shadow.shift_context',old_ctx::text,true);return jsonb_build_object('activated',false,'alreadyActive',true); end if;
  else
  delta=(rule->>'delta')::integer;
  if coalesce((rule->>'preActivation')::boolean,false) and not coalesce((st->'clocks'->target->>'active')::boolean,false) then
   result=public.strategy_step(p_campaign,gen_random_uuid(),'clock',target,'stage:'||delta::text,day,why,src);
  else
  if not coalesce((st->'clocks'->target->>'active')::boolean,false) then
   perform public.strategy_step(p_campaign,gen_random_uuid(),'clock',target,'activate',day,why,src);
  end if;
  result=public.strategy_step(p_campaign,gen_random_uuid(),'clock',target,delta::text,day,why,src);
  end if;
  if target='FC05' then insert into public.gm_records(campaign_id,id,body) values(p_campaign,'evidence-credit:'||lower(src),jsonb_build_object('episode',p_episode,'reason',why));end if;
  end if;
 elsif kind='personal' then
  delta=(rule->>'delta')::integer;
  result=public.personal_tracker_step(p_campaign,gen_random_uuid(),target,delta,null,why);
 elsif kind='scene' then
  select obj into c from jsonb_array_elements(coalesce(ep->'clocks','[]')||coalesce((select jsonb_agg(obj) from jsonb_array_elements(ep->'scenes') s cross join lateral jsonb_array_elements(coalesce(s->'clocks','[]')) obj),'[]')) obj where obj->>'id'=target limit 1;
  if c is null then raise exception 'Unknown scene clock';end if;
  select body into old from public.gm_records where campaign_id=p_campaign and id='clock:'||target for update;
  before_value=coalesce((old->>'ticks')::integer,(old->>'retainedTicks')::integer,0);
  if rule->>'action'='activate' then
   if old->>'ticks' is not null then perform set_config('shadow.shift_context',old_ctx::text,true);return jsonb_build_object('activated',false,'alreadyActive',true);end if;
   after_value=before_value;
  else after_value=greatest(0,least((c->>'size')::integer,before_value+(rule->>'delta')::integer));end if;
  insert into public.gm_records(campaign_id,id,body) values(p_campaign,'clock:'||target,coalesce(old,'{}')||jsonb_build_object('ticks',case when coalesce((rule->>'preActivation')::boolean,false) and old->>'ticks' is null then null else after_value end,'retainedTicks',after_value)) on conflict(campaign_id,id) do update set body=excluded.body;
  update public.reveals set body=body||jsonb_build_object('text',after_value::text||'/'||(c->>'size'),'active',not (coalesce((rule->>'preActivation')::boolean,false) and old->>'ticks' is null),'updatedAt',now()) where campaign_id=p_campaign and id='clock:'||target and recipient is null;
  result=jsonb_build_object('before',before_value,'after',after_value);
 elsif kind='relationship' then
  slot=rule->>'sheet';delta=(rule->>'delta')::integer;
  if delta not in (-2,-1,1,2) then raise exception 'Invalid relationship adjustment';end if;
  select body into old from public.gm_records where campaign_id=p_campaign and id='relationship:'||slot||':'||target;
  before_value=coalesce((old->>'trust')::integer,0);after_value=greatest(-2,least(2,before_value+delta));
  perform public.save_npc_relationships(p_campaign,target,jsonb_build_array(jsonb_build_object('sheet',slot,'expected',before_value,'trust',after_value)));
  result=jsonb_build_object('before',before_value,'after',after_value);
 elsif kind='plot' then
  if target is null or trim(coalesce(p_public->>'title',''))='' or trim(coalesce(p_public->>'text',''))='' then raise exception 'Player-facing title and description required';end if;
  select body#>>'{}' into ref from public.gm_records where campaign_id=p_campaign and id='plot-ref:'||target;
  if ref is null then ref=gen_random_uuid()::text;insert into public.gm_records(campaign_id,id,body) values(p_campaign,'plot-ref:'||target,to_jsonb(ref));end if;
  reveal_key='plot:strategy:'||ref;
  if not exists(select 1 from public.reveals where campaign_id=p_campaign and recipient is null and body->>'plotRef'=ref and body->>'kind'='plot') then
   insert into public.reveals(campaign_id,id,recipient,body) values(p_campaign,reveal_key,null,jsonb_build_object('kind','plot','title',p_public->>'title','text',p_public->>'text','plotRef',ref,'episode',p_episode,'order',null,'updatedAt',now()));
  end if;
  result=jsonb_build_object('published',true);
 end if;
 result=jsonb_build_object('id',rid,'target',target,'kind',kind,'source',src,'condition',why,'result',result,'day',day);
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,marker,result);
 perform set_config('shadow.shift_context',old_ctx::text,true);
 return result;
end $$;
CREATE OR REPLACE FUNCTION public.strategy_step(p_campaign uuid, p_id uuid, p_op text, p_target text DEFAULT ''::text, p_value text DEFAULT ''::text, p_day integer DEFAULT 0, p_reason text DEFAULT ''::text, p_source text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b jsonb; pack jsonb; r jsonb; d jsonb; n integer; lim integer; oldday integer; k text; phase text; missing text[]; ready boolean; old_ctx jsonb; ctx jsonb;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
if p_id is null or p_day<0 or length(trim(coalesce(p_reason,'')))=0 or length(trim(coalesce(p_source,'')))=0 then raise exception 'ID, day, reason and provenance required';end if;
perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
select body into r from public.gm_records where campaign_id=p_campaign and id='strategy-event:'||p_id::text;
if found then return r;end if;
select body into b from public.gm_records where campaign_id=p_campaign and id='strategy-state' for update;
if not found then raise exception 'Strategy not initialized';end if;
oldday=(b->>'day')::integer;
if p_day<oldday then raise exception 'Cannot move campaign chronology backwards';end if;
phase=b->>'phase';
case p_op
when 'dependency' then
if not (b->'dependencies' ? p_target) or p_value not in ('unknown','unmet','contested','met') then raise exception 'Invalid dependency';end if;
b=jsonb_set(b,array['dependencies',p_target],jsonb_build_object('status',p_value,'day',p_day,'source',p_source,'reason',p_reason));
when 'clock' then
d=b->'clocks'->p_target;
if d is null then raise exception 'Unknown clock';end if;
if p_target='FC13' and phase<>'returned' then raise exception 'Consolidation requires confirmed return';end if;
if p_target='FC12' and ((b->'clocks'->'FC01'->>'ticks')::integer<12 or b->'dependencies'->'JD02'->>'status'<>'met') then raise exception 'Departure window requires readiness and verified route';end if;
if p_value='activate' then d=jsonb_set(d,'{active}','true');
elsif p_value='suspend' then d=jsonb_set(d,'{active}','false');
elsif left(p_value,6)='stage:' then
 n=substring(p_value from 7)::integer;if n not in (-3,-2,-1,1,2,3,5) then raise exception 'Invalid tick adjustment';end if;lim=(d->>'size')::integer;
 d=jsonb_set(d,'{ticks}',to_jsonb(greatest(0,least(lim,(d->>'ticks')::integer+n))));
else
if not (d->>'active')::boolean then raise exception 'Activate clock first';end if;
n=p_value::integer;if n not in (-3,-2,-1,1,2,3,5) then raise exception 'Invalid tick adjustment';end if;
lim=(d->>'size')::integer;d=jsonb_set(d,'{ticks}',to_jsonb(greatest(0,least(lim,(d->>'ticks')::integer+n))));
end if;
b=jsonb_set(b,array['clocks',p_target],d);
when 'rating' then
if not (b->'ratings' ? p_target) then raise exception 'Unknown strategic rating';end if;
n=p_value::integer;if n not between 0 and 5 then raise exception 'Rating must be 0–5';end if;
b=jsonb_set(b,array['ratings',p_target],to_jsonb(n));
when 'phase' then
select array_agg(x) into missing from unnest(array['JD01','JD02','JD03','JD04']) x where b->'dependencies'->x->>'status' is distinct from 'met';
ready=missing is null and (b->'clocks'->'FC01'->>'ticks')::integer=12 and (b->'clocks'->'FC12'->>'ticks')::integer=4 and (b->'clocks'->'FC12'->>'active')::boolean;
case p_value
when 'delayed','cancelled' then if phase not in ('preparing','delayed','cancelled') then raise exception 'Departure already historical';end if;
when 'preparing' then if phase not in ('delayed','preparing') then raise exception 'Cancelled expedition requires separate replacement authorization';end if;
when 'departed' then if phase not in ('preparing','delayed') or not ready then raise exception 'Departure blocked: prerequisites not fulfilled';end if;
when 'retrieved' then if phase<>'departed' then raise exception 'Retrieval requires confirmed departure';end if;
when 'returned' then if phase<>'retrieved' then raise exception 'Return requires confirmed retrieval';end if;
when 'return_prevented' then if phase not in ('departed','retrieved') then raise exception 'Return prevention requires expedition underway';end if;
else raise exception 'Unknown phase';
end case;
b=jsonb_set(b,'{phase}',to_jsonb(p_value));
b=jsonb_set(b,'{milestones}',coalesce(b->'milestones','[]'::jsonb)||jsonb_build_array(jsonb_build_object('phase',p_value,'day',p_day,'reason',p_reason,'source',p_source)));
when 'history' then
if not (b->'history' ? p_target) or trim(p_value)='' then raise exception 'Historical record and outcome required';end if;
if b->'history'->p_target<>'null'::jsonb then raise exception 'Historical outcome already recorded; append clarification instead';end if;
b=jsonb_set(b,array['history',p_target],jsonb_build_object('outcome',p_value,'day',p_day,'reason',p_reason,'source',p_source,'phase',b->>'phase'));
when 'clarification' then
if not (b->'history' ? p_target) or b->'history'->p_target='null'::jsonb then raise exception 'Record actual outcome first';end if;
b=jsonb_set(b,'{clarifications}',coalesce(b->'clarifications','[]'::jsonb)||jsonb_build_array(jsonb_build_object('target',p_target,'text',p_value,'day',p_day,'reason',p_reason,'source',p_source)));
else raise exception 'Unknown strategic operation';
end case;
b=jsonb_set(b,'{day}',to_jsonb(p_day));b=jsonb_set(b,'{revision}',to_jsonb(coalesce((b->>'revision')::integer,0)+1));
old_ctx=public.tracker_shift_context();ctx=old_ctx;
if p_op='clock' then
 ctx=ctx||jsonb_build_object('reference',coalesce(nullif(ctx->>'reference',''),p_source),'reason',coalesce(nullif(ctx->>'reason',''),p_reason));
 perform set_config('shadow.shift_context',ctx::text,true);
end if;
update public.gm_records set body=b where campaign_id=p_campaign and id='strategy-state';
perform set_config('shadow.shift_context',old_ctx::text,true);
r=jsonb_build_object('operation',p_op,'target',p_target,'value',p_value,'day',p_day,'reason',p_reason,'source',p_source,'revision',b->'revision','phase',b->'phase');
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'strategy-event:'||p_id::text,r);return r;
end $function$
;
CREATE OR REPLACE FUNCTION public.tracker_gm_record_changed()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
 perform public.tracker_sync(new.campaign_id,'scene:'||substring(new.id from 7),case when tg_op='UPDATE' then (old.body->>'ticks')::integer else null end,coalesce((new.body->>'ticks')::integer,(new.body->>'retainedTicks')::integer,0),new.body->>'ticks' is not null);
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
  perform public.tracker_sync(new.campaign_id,k,null,coalesce((source->>'ticks')::integer,(source->>'retainedTicks')::integer,0),source->>'ticks' is not null);
 elsif subtype='faction' then
  select status into faction from public.faction_status where campaign_id=new.campaign_id and faction_status.faction=obj;
  perform public.tracker_sync(new.campaign_id,k,null,coalesce(faction,0),true);
 elsif subtype in ('heat','wanted','reduction') then
  select * into pressure from public.system_pressure where campaign_id=new.campaign_id and system=obj;
  perform public.tracker_sync(new.campaign_id,k,null,coalesce(case subtype when 'heat' then pressure.heat when 'wanted' then pressure.wanted else pressure.reduction end,0),true);
 end if;
end if;
return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.clock_cascade_on_tick()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare cfg jsonb; rule jsonb; effect jsonb; target text; source text; marker text; source_scope jsonb; target_id text; target_cfg jsonb; target_old jsonb; st jsonb; result jsonb; prior integer; current integer; threshold integer; delta integer; target_prior integer; target_new integer; why text; hit boolean; old_ctx jsonb;
begin
 if new.body->>'ticks' is null then return new;end if;
 source='scene:'||substring(new.id from 7);
 current=(new.body->>'ticks')::integer;
 prior=case when tg_op='UPDATE' then coalesce((old.body->>'ticks')::integer,0) else 0 end;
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
   old_ctx=public.tracker_shift_context();perform set_config('shadow.shift_context',public.tracker_link_context(new.campaign_id,source,target,cfg,rule)::text,true);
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
   perform set_config('shadow.shift_context',old_ctx::text,true);
  end loop;
 end loop;
 return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.personal_tracker_step(p_campaign uuid, p_id uuid, p_target text, p_delta integer DEFAULT NULL::integer, p_active boolean DEFAULT NULL::boolean, p_reason text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare spec jsonb; b jsonb; prior jsonb; day_no integer; k text;
begin
 if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
 if p_id is null or trim(coalesce(p_reason,''))='' or ((p_delta is null)=(p_active is null)) then raise exception 'Provide a single adjustment and reason';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
 select body into prior from public.gm_records where campaign_id=p_campaign and id='personal-event:'||p_id::text;if found then return prior;end if;
 select c into spec from public.gm_records p cross join lateral jsonb_array_elements(coalesce(p.body->'personalClocks','[]')) c where p.campaign_id=p_campaign and p.id='pack' and c->>'id'=p_target;
 if spec is null or spec->>'sheet' is null then raise exception 'Unknown personal clock';end if;
 select (body->>'day')::integer into day_no from public.gm_records where campaign_id=p_campaign and id='strategy-state';
 k='personal-clock:'||p_target;select body into b from public.gm_records where campaign_id=p_campaign and id=k for update;
 b=coalesce(b,jsonb_build_object('id',p_target,'ticks',spec->'initial','size',spec->'size','active',true,'history','[]'::jsonb));
 if p_delta is not null then
  if p_delta not between -5 and 5 or p_delta=0 then raise exception 'Invalid adjustment or inactive clock';end if;
  b=jsonb_set(b,'{ticks}',to_jsonb(greatest(0,least((spec->>'size')::integer,(b->>'ticks')::integer+p_delta))));
 else b=jsonb_set(b,'{active}',to_jsonb(p_active));end if;
 b=b||jsonb_build_object('sheet',spec->>'sheet','day',day_no,'history',coalesce(b->'history','[]'::jsonb)||jsonb_build_array(jsonb_build_object('day',day_no,'delta',p_delta,'active',p_active,'reason',p_reason)));
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,k,b) on conflict(campaign_id,id) do update set body=excluded.body;
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,'personal-event:'||p_id::text,b);
 return b;
end $function$
;
CREATE OR REPLACE FUNCTION public.personal_clock_effects()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare source text; source_spec jsonb; cfg jsonb; rule jsonb; effect jsonb; target text; target_id text; marker text; target_spec jsonb; target_clock jsonb; st jsonb; result jsonb; before_ticks integer; after_ticks integer; threshold integer; delta integer; sheet text; score integer; next_score integer; hit boolean; day_no integer; old_ctx jsonb;
begin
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
end $function$
;
CREATE OR REPLACE FUNCTION public.manual_tracker_shift(p_campaign uuid, p_id uuid, p_key text, p_delta integer, p_reference text, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare ctx jsonb; r jsonb; st jsonb; day_no integer; target text; k text;
begin
 if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
 if p_id is null or p_delta is null or p_delta=0 or trim(coalesce(p_reference,''))='' or trim(coalesce(p_reason,''))='' then raise exception 'Shift, scene reference and reason required';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
 k='manual-shift:'||p_id::text;select body into r from public.gm_records where campaign_id=p_campaign and id=k;if found then return r;end if;
 ctx=public.tracker_shift_context();perform set_config('shadow.shift_context',jsonb_build_object('reference',trim(p_reference),'reason',trim(p_reason))::text,true);
 target=split_part(p_key,':',2);
 if p_key like 'campaign:%' then
  select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';day_no=(st->>'day')::integer;
  r=public.strategy_step(p_campaign,p_id,'clock',target,case when coalesce((st->'clocks'->target->>'active')::boolean,false) then p_delta::text else 'stage:'||p_delta::text end,day_no,p_reason,p_reference);
 elsif p_key like 'personal:%' then
  r=public.personal_tracker_step(p_campaign,p_id,target,p_delta,null,p_reason);
 elsif p_key like 'faction:%' then
  r=public.change_faction_status(p_campaign,p_id,target,p_delta,p_reason);
 else raise exception 'Unknown manual clock target';end if;
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,k,coalesce(r,'{}'));
 perform set_config('shadow.shift_context',ctx::text,true);return r;
end $function$
;
