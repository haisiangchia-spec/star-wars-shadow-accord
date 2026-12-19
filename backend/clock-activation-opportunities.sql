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
  if not coalesce((st->'clocks'->target->>'active')::boolean,false) then
   perform public.strategy_step(p_campaign,gen_random_uuid(),'clock',target,'activate',day,why,src);
  end if;
  result=public.strategy_step(p_campaign,gen_random_uuid(),'clock',target,delta::text,day,why,src);
  if target='FC05' then insert into public.gm_records(campaign_id,id,body) values(p_campaign,'evidence-credit:'||lower(src),jsonb_build_object('episode',p_episode,'reason',why));end if;
  end if;
 elsif kind='scene' then
  select obj into c from jsonb_array_elements(coalesce(ep->'clocks','[]')||coalesce((select jsonb_agg(obj) from jsonb_array_elements(ep->'scenes') s cross join lateral jsonb_array_elements(coalesce(s->'clocks','[]')) obj),'[]')) obj where obj->>'id'=target limit 1;
  if c is null then raise exception 'Unknown scene clock';end if;
  select body into old from public.gm_records where campaign_id=p_campaign and id='clock:'||target for update;
  before_value=coalesce((old->>'ticks')::integer,(old->>'retainedTicks')::integer,0);
  if rule->>'action'='activate' then
   if old->>'ticks' is not null then perform set_config('shadow.shift_context',old_ctx::text,true);return jsonb_build_object('activated',false,'alreadyActive',true);end if;
   after_value=before_value;
  else after_value=greatest(0,least((c->>'size')::integer,before_value+(rule->>'delta')::integer));end if;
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
