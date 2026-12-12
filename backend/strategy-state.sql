create or replace function public.strategy_step(p_campaign uuid,p_id uuid,p_op text,p_target text default '',p_value text default '',p_day integer default 0,p_reason text default '',p_source text default '') returns jsonb language plpgsql security invoker set search_path='' as $$
declare b jsonb; pack jsonb; r jsonb; d jsonb; n integer; lim integer; oldday integer; k text; phase text; missing text[]; ready boolean;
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
update public.gm_records set body=b where campaign_id=p_campaign and id='strategy-state';
r=jsonb_build_object('operation',p_op,'target',p_target,'value',p_value,'day',p_day,'reason',p_reason,'source',p_source,'revision',b->'revision','phase',b->'phase');
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'strategy-event:'||p_id::text,r);return r;
end $$;
revoke all on function public.strategy_step(uuid,uuid,text,text,text,integer,text,text) from public,anon,authenticated;
grant execute on function public.strategy_step(uuid,uuid,text,text,text,integer,text,text) to authenticated;