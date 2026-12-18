
-- Auditable, confirmed clock progress. GM-only history contains full provenance;
-- the reveal receives only the explicitly player-safe projection.
create or replace function public.tracker_shift_context() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(nullif(current_setting('shadow.shift_context',true),'')::jsonb,'{}'::jsonb)
$$;
create or replace function public.tracker_shift_public(p_campaign uuid,p_key text) returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('reference',coalesce(s->>'publicReference',s->>'reference'),'reason',coalesce(s->>'publicReason',s->>'reason'),'before',s->'before','after',s->'after','delta',s->'delta','activated',s->'activated','at',s->'at') order by n),'[]')
 from public.gm_records g cross join lateral jsonb_array_elements(g.body) with ordinality a(s,n)
 where g.campaign_id=p_campaign and g.id='tracker-shifts:'||p_key
$$;
create or replace function public.tracker_append_shift(p_campaign uuid,p_key text,p_before integer,p_after integer,p_activated boolean default false,p_context jsonb default null)
returns void language plpgsql security invoker set search_path='' as $$
declare ctx jsonb; entry jsonb; reveal_key text;
begin
 if p_before=p_after and not p_activated then return;end if;
 if not exists(select 1 from public.gm_records where campaign_id=p_campaign and id='tracker-config:'||p_key) then return;end if;
 ctx=coalesce(p_context,public.tracker_shift_context());
 entry=jsonb_build_object('reference',coalesce(nullif(ctx->>'reference',''),'Campaign activity'),'reason',coalesce(nullif(ctx->>'reason',''),'Confirmed clock adjustment'),'before',p_before,'after',p_after,'delta',p_after-p_before,'activated',p_activated,'at',clock_timestamp());
 if ctx ? 'publicReference' then entry=entry||jsonb_build_object('publicReference',ctx->>'publicReference');end if;
 if ctx ? 'publicReason' then entry=entry||jsonb_build_object('publicReason',ctx->>'publicReason');end if;
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,'tracker-shifts:'||p_key,jsonb_build_array(entry)) on conflict(campaign_id,id) do update set body=public.gm_records.body||excluded.body;
 reveal_key=case when p_key='campaign:FC09' then 'personal:FC09' else p_key end;
 update public.reveals set body=body||jsonb_build_object('shifts',public.tracker_shift_public(p_campaign,p_key)) where campaign_id=p_campaign and id='tracker:'||reveal_key;
end $$;
-- Context for a cascade inherits the confirmed scene but never exposes an
-- unpublished or personal source's private consequence on a public clock.
create or replace function public.tracker_link_context(p_campaign uuid,p_source text,p_target text,p_cfg jsonb,p_rule jsonb)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare ctx jsonb; private_source boolean; private_target boolean; why text;
begin
 ctx=public.tracker_shift_context();
 private_source=p_source like 'personal:%' or p_source='campaign:FC09';
 private_target=p_target like 'personal:%' or p_target='campaign:FC09';
 why=coalesce(p_cfg->>'title',p_source)||': '||coalesce(p_rule->>'text','Threshold reached');
 ctx=ctx||jsonb_build_object('reference',coalesce(nullif(ctx->>'reference',''),'Clock consequence'),'reason',why);
 if (private_source and not private_target) or not coalesce((p_cfg->>'published')::boolean,false) or not coalesce((p_rule->>'share')::boolean,false) then
  ctx=ctx||jsonb_build_object('publicReason','Confirmed linked clock consequence');
  if private_source and not private_target then ctx=ctx||jsonb_build_object('publicReference','Private quest resolution');end if;
 else
  if not (ctx ? 'publicReason') then ctx=ctx||jsonb_build_object('publicReason',why);end if;
 end if;
 return ctx;
end $$;
create or replace function public.tracker_log_record_shift() returns trigger language plpgsql security invoker set search_path='' as $$
declare ctx jsonb; k text; a integer; b integer; init integer; oldclock jsonb; newclock jsonb; src record; active_before boolean; active_after boolean;
begin
 ctx=public.tracker_shift_context();
 if new.id='strategy-state' then
  if tg_op='INSERT' then return new;end if;
  for src in select key,value from jsonb_each(coalesce(new.body->'clocks','{}')) loop
   oldclock=old.body->'clocks'->src.key; newclock=src.value;
   if oldclock is null then continue;end if;
   a=(oldclock->>'ticks')::integer;b=(newclock->>'ticks')::integer;
   perform public.tracker_append_shift(new.campaign_id,'campaign:'||src.key,a,b,not coalesce((oldclock->>'active')::boolean,false) and coalesce((newclock->>'active')::boolean,false) and ctx<>'{}',ctx);
  end loop;
 elsif new.id like 'clock:%' or new.id like 'personal-clock:%' then
  if new.id like 'clock:%' then k='scene:'||substring(new.id from 7);init=0;
   if tg_op='INSERT' or new.body->'shiftNonce' is distinct from old.body->'shiftNonce' then
    if new.body ? 'shiftReference' and new.body ? 'shiftReason' then ctx=jsonb_build_object('reference',new.body->>'shiftReference','reason',new.body->>'shiftReason');end if;
   end if;
   active_after=new.body->>'ticks' is not null;
   active_before=tg_op='UPDATE' and old.body->>'ticks' is not null;
  else k='personal:'||substring(new.id from 16);
   select (c->>'initial')::integer into init from public.gm_records p cross join lateral jsonb_array_elements(p.body->'personalClocks') c where p.campaign_id=new.campaign_id and p.id='pack' and c->>'id'=substring(k from 10);
   active_after=coalesce((new.body->>'active')::boolean,true);
   active_before=case when tg_op='UPDATE' then coalesce((old.body->>'active')::boolean,true) else true end;
  end if;
  a=case when tg_op='UPDATE' then coalesce((old.body->>'ticks')::integer,(old.body->>'retainedTicks')::integer,init,0) else coalesce(init,0) end;
  b=coalesce((new.body->>'ticks')::integer,(new.body->>'retainedTicks')::integer,a);
  perform public.tracker_append_shift(new.campaign_id,k,a,b,not active_before and active_after and ctx<>'{}',ctx);
  -- Persist the reference for a cascade initiated by a direct Adventure card edit.
  if new.id like 'clock:%' and new.body ? 'shiftNonce' and (tg_op='INSERT' or new.body->'shiftNonce' is distinct from old.body->'shiftNonce') then
   perform set_config('shadow.shift_context',ctx::text,true);
  end if;
 end if;
 return new;
end $$;
drop trigger if exists aa_tracker_log_record_shift on public.gm_records;
create trigger aa_tracker_log_record_shift before insert or update on public.gm_records for each row when(new.id='strategy-state' or new.id like 'clock:%' or new.id like 'personal-clock:%') execute function public.tracker_log_record_shift();
create or replace function public.tracker_log_faction_shift() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if tg_op='UPDATE' or public.tracker_shift_context()<>'{}' then
 perform public.tracker_append_shift(new.campaign_id,'faction:'||new.faction,case when tg_op='UPDATE' then old.status else 0 end,new.status,false,null);
 end if;return new;
end $$;
drop trigger if exists aa_tracker_log_faction_shift on public.faction_status;
create trigger aa_tracker_log_faction_shift before insert or update on public.faction_status for each row execute function public.tracker_log_faction_shift();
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
 public_body=jsonb_build_object('kind','tracker','title',cfg->>'title','text',coalesce(cfg->>'description',''),'value',p_value,'min',(cfg->>'min')::integer,'max',(cfg->>'max')::integer,'active',p_active,'consequences',results,'shifts',public.tracker_shift_public(p_campaign,p_key),'group',split_part(reveal_key,':',1),'updatedAt',now());
 if audience is not null then public_body=public_body||jsonb_build_object('sheet',audience);end if;
 insert into public.reveals(campaign_id,id,recipient,body) values(p_campaign,'tracker:'||reveal_key,recipient_id,public_body)
 on conflict(campaign_id,id) do update set body=excluded.body,recipient=excluded.recipient;
else delete from public.reveals where campaign_id=p_campaign and id='tracker:'||reveal_key;
end if;
end $function$
;
create or replace function public.strategy_step(p_campaign uuid,p_id uuid,p_op text,p_target text default '',p_value text default '',p_day integer default 0,p_reason text default '',p_source text default '') returns jsonb language plpgsql security invoker set search_path='' as $$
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
end $$;
-- An explicitly fulfilled condition is a one-time, transactional GM action.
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
 if kind='campaign' then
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
 if kind='campaign' and coalesce(jsonb_array_length(rule->'scenes'),0)>0 and (scene_ref is null or not (rule->'scenes') ? (p_rule->>'scene')) then raise exception 'Select the scene where the condition occurred';end if;
 perform set_config('shadow.shift_context',jsonb_build_object('reference',coalesce(scene_ref,p_episode||' · Episode resolution'),'reason',why)::text,true);
 if kind='campaign' then
  if exists(select 1 from public.gm_records where campaign_id=p_campaign and id='episode-final:'||p_episode) then raise exception 'Episode already finalized';end if;
  if target='FC05' then
   if trim(coalesce(p_source,''))='' then raise exception 'Unique evidence source required';end if;
   if exists(select 1 from public.gm_records where campaign_id=p_campaign and id='evidence-credit:'||lower(src)) then raise exception 'Evidence already credited: %',src;end if;
  end if;
  delta=(rule->>'delta')::integer;
  if not coalesce((st->'clocks'->target->>'active')::boolean,false) then
   perform public.strategy_step(p_campaign,gen_random_uuid(),'clock',target,'activate',day,why,src);
  end if;
  result=public.strategy_step(p_campaign,gen_random_uuid(),'clock',target,delta::text,day,why,src);
  if target='FC05' then insert into public.gm_records(campaign_id,id,body) values(p_campaign,'evidence-credit:'||lower(src),jsonb_build_object('episode',p_episode,'reason',why));end if;
 elsif kind='scene' then
  select obj into c from jsonb_array_elements(coalesce(ep->'clocks','[]')||coalesce((select jsonb_agg(obj) from jsonb_array_elements(ep->'scenes') s cross join lateral jsonb_array_elements(coalesce(s->'clocks','[]')) obj),'[]')) obj where obj->>'id'=target limit 1;
  if c is null then raise exception 'Unknown scene clock';end if;
  select body into old from public.gm_records where campaign_id=p_campaign and id='clock:'||target for update;
  before_value=coalesce((old->>'ticks')::integer,(old->>'retainedTicks')::integer,0);
  after_value=greatest(0,least((c->>'size')::integer,before_value+(rule->>'delta')::integer));
  insert into public.gm_records(campaign_id,id,body) values(p_campaign,'clock:'||target,coalesce(old,'{}')||jsonb_build_object('ticks',after_value,'retainedTicks',after_value)) on conflict(campaign_id,id) do update set body=excluded.body;
  update public.reveals set body=body||jsonb_build_object('text',after_value::text||'/'||(c->>'size'),'active',true,'updatedAt',now()) where campaign_id=p_campaign and id='clock:'||target and recipient is null;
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
end $$;
create or replace function public.clock_cascade_on_tick() returns trigger language plpgsql security invoker set search_path='' as $$
declare cfg jsonb; rule jsonb; effect jsonb; target text; source text; marker text; source_scope jsonb; target_id text; target_cfg jsonb; target_old jsonb; st jsonb; result jsonb; prior integer; current integer; threshold integer; delta integer; target_prior integer; target_new integer; why text; hit boolean; old_ctx jsonb;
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
end $$;
create or replace function public.personal_clock_effects() returns trigger
language plpgsql security invoker set search_path='' as $$
declare source text; source_spec jsonb; cfg jsonb; rule jsonb; effect jsonb; target text; target_id text; marker text; target_spec jsonb; target_clock jsonb; st jsonb; result jsonb; before_ticks integer; after_ticks integer; threshold integer; delta integer; sheet text; score integer; next_score integer; hit boolean; day_no integer; old_ctx jsonb;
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
end $$;

-- One authenticated, idempotent manual adjustment path for all Campaign cards.
create or replace function public.manual_tracker_shift(p_campaign uuid,p_id uuid,p_key text,p_delta integer,p_reference text,p_reason text)
returns jsonb language plpgsql security invoker set search_path='' as $$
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
  r=public.strategy_step(p_campaign,p_id,'clock',target,p_delta::text,day_no,p_reason,p_reference);
 elsif p_key like 'personal:%' then
  r=public.personal_tracker_step(p_campaign,p_id,target,p_delta,null,p_reason);
 elsif p_key like 'faction:%' then
  r=public.change_faction_status(p_campaign,p_id,target,p_delta,p_reason);
 else raise exception 'Unknown manual clock target';end if;
 insert into public.gm_records(campaign_id,id,body) values(p_campaign,k,coalesce(r,'{}'));
 perform set_config('shadow.shift_context',ctx::text,true);return r;
end $$;
revoke all on function public.manual_tracker_shift(uuid,uuid,text,integer,text,text) from public,anon,authenticated;
grant execute on function public.manual_tracker_shift(uuid,uuid,text,integer,text,text) to authenticated;
-- Helpers operate under existing GM-record and reveal RLS. Invocations are
-- restricted to authenticated roles; the append operation requires GM rights.
revoke all on function public.tracker_shift_context(),public.tracker_shift_public(uuid,text),public.tracker_append_shift(uuid,text,integer,integer,boolean,jsonb),public.tracker_link_context(uuid,text,text,jsonb,jsonb),public.tracker_log_record_shift(),public.tracker_log_faction_shift() from public,anon,authenticated;
grant execute on function public.tracker_shift_context(),public.tracker_shift_public(uuid,text),public.tracker_append_shift(uuid,text,integer,integer,boolean,jsonb),public.tracker_link_context(uuid,text,text,jsonb,jsonb) to authenticated;
