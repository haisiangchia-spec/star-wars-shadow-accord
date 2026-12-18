create or replace function public.finalize_episode(p_campaign uuid,p_id uuid,p_episode text,p_day integer,p_fields jsonb,p_checks jsonb,p_changes jsonb default '[]'::jsonb,p_reason text default '') returns jsonb language plpgsql security invoker set search_path='' as $$
declare b jsonb; spec jsonb; state jsonb; r jsonb; x jsonb; rule jsonb; key text; hist text; stepid uuid; applied jsonb:='[]'::jsonb; src text; reason text;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
if p_id is null or p_episode !~ '^E(0[1-9]|10)$' or p_day<0 or trim(coalesce(p_reason,''))='' then raise exception 'Episode, day and reason required';end if;
if jsonb_typeof(p_fields) is distinct from 'object' or jsonb_typeof(p_checks) is distinct from 'array' or jsonb_typeof(p_changes) is distinct from 'array' then raise exception 'Invalid resolution payload';end if;
perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
select body into r from public.gm_records where campaign_id=p_campaign and id='episode-final:'||p_episode;
if found then if r->>'request'=p_id::text then return r;else raise exception 'Episode already finalized';end if;end if;
select body into b from public.gm_records where campaign_id=p_campaign and id='pack';
select v into spec from jsonb_array_elements(b->'episodeResolution') v where v->>'id'=p_episode;
if spec is null then raise exception 'Episode resolution specification missing';end if;
select body into state from public.gm_records where campaign_id=p_campaign and id='strategy-state';
if state is null or p_day<(state->>'day')::integer then raise exception 'Invalid campaign chronology';end if;
for key in select jsonb_array_elements_text(spec->'fields') loop
if trim(coalesce(p_fields->>key,''))='' then raise exception 'Missing outcome: % (use unknown if appropriate)',key;end if;
end loop;
if (select count(*) from jsonb_array_elements(p_checks))<>(select count(distinct v->>'id') from jsonb_array_elements(p_checks) v) then raise exception 'Duplicate consequence selection';end if;
for x in select value from jsonb_array_elements(p_checks) loop
select v into rule from jsonb_array_elements(spec->'checks') v where v->>'id'=x->>'id';
if rule is null then raise exception 'Unknown episode consequence';end if;
if exists(select 1 from public.gm_records where campaign_id=p_campaign and id='resolution-action:'||p_episode||':'||(rule->>'id')) then raise exception 'Consequence already applied';end if;
src=trim(coalesce(x->>'source',''));reason=trim(coalesce(x->>'reason',''));
if src='' or reason='' then raise exception 'Consequence needs source and justification';end if;
if rule->>'target'='FC05' and exists(select 1 from public.gm_records where campaign_id=p_campaign and id='evidence-credit:'||lower(src)) then raise exception 'Evidence already credited: %',src;end if;
if not ((state->'clocks'->(rule->>'target')->>'active')::boolean) then
perform public.strategy_step(p_campaign,gen_random_uuid(),'clock',rule->>'target','activate',p_day,reason,src);
end if;
r=public.strategy_step(p_campaign,gen_random_uuid(),'clock',rule->>'target',rule->>'delta',p_day,reason,src);
applied=applied||jsonb_build_array(r);
if rule->>'target'='FC05' then insert into public.gm_records(campaign_id,id,body) values(p_campaign,'evidence-credit:'||lower(src),jsonb_build_object('episode',p_episode,'reason',reason));end if;
end loop;
for x in select value from jsonb_array_elements(p_changes) loop
if x->>'op'='dependency' then
if not (spec->'deps' ? (x->>'target')) then raise exception 'Dependency not available in this episode batch';end if;
elsif x->>'op'='rating' then
if not (state->'ratings' ? (x->>'target')) then raise exception 'Unknown rating';end if;
else raise exception 'Only dependency and rating changes allowed in episode batch';end if;
r=public.strategy_step(p_campaign,gen_random_uuid(),x->>'op',x->>'target',x->>'value',p_day,x->>'reason',x->>'source');applied=applied||jsonb_build_array(r);
end loop;
hist='X'||substring(p_episode from 2);
r=public.strategy_step(p_campaign,gen_random_uuid(),'history',hist,p_fields::text,p_day,p_reason,p_episode||' resolution');
select body into state from public.gm_records where campaign_id=p_campaign and id='strategy-state';
r=jsonb_build_object('request',p_id,'episode',p_episode,'day',p_day,'fields',p_fields,'consequences',applied,'history',hist,'phase',state->>'phase','revision',state->'revision','reason',p_reason);
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'episode-final:'||p_episode,r);
return r;
end $$;
revoke all on function public.finalize_episode(uuid,uuid,text,integer,jsonb,jsonb,jsonb,text) from public,anon,authenticated;
grant execute on function public.finalize_episode(uuid,uuid,text,integer,jsonb,jsonb,jsonb,text) to authenticated;