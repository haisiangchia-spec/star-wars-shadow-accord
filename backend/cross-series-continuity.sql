create or replace function public.continuity_step(p_campaign uuid,p_id uuid,p_op text,p_series text,p_anchor text,p_day integer,p_data jsonb,p_reason text) returns jsonb language plpgsql security invoker set search_path='' as $$
declare pk jsonb; st jsonb; b jsonb; r jsonb; spec jsonb; k text; anchor jsonb; prev jsonb; fact text; classification text; linked jsonb; issue text; series_row jsonb;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required';end if;
if p_id is null or p_series is null or p_series not in ('I','II','III','IV','V','Convergence') or p_day is null or p_day<0 or trim(coalesce(p_reason,''))='' or jsonb_typeof(p_data) is distinct from 'object' then raise exception 'Series, fictional day, data and justification required';end if;
perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_campaign::text||':strategy',0));
select body into r from public.gm_records where campaign_id=p_campaign and id='continuity-event:'||p_id::text;if found then return r;end if;
select body into pk from public.gm_records where campaign_id=p_campaign and id='pack';
select body into st from public.gm_records where campaign_id=p_campaign and id='strategy-state';
if st is null then raise exception 'Strategic state missing';end if;
select body into series_row from public.gm_records where campaign_id=p_campaign and id='continuity-series:'||p_series;
if series_row is null then raise exception 'Series not registered';end if;
if p_op='cursor' then
if p_series='I' and p_day<>(st->>'day')::integer then raise exception 'Series I follows live strategic chronology';end if;
if p_series<>'I' and p_series<>'Convergence' and p_day>180 then raise exception 'Overlapping series limited to campaign window';end if;
if p_day<(series_row->>'cursor')::integer then raise exception 'Series cursor cannot move backwards';end if;
b=series_row||jsonb_build_object('cursor',p_day,'source',p_reason);
k='continuity-series:'||p_series;
elsif p_op in ('fixed','question','resolve','clarify','proposal') then
if p_anchor is null or p_anchor !~ '^X(0[1-9]|10)$' then raise exception 'Unknown anchor';end if;
select x into spec from jsonb_array_elements(pk->'continuity') x where x->>'id'=p_anchor;
if spec is null then raise exception 'Unknown anchor';end if;
anchor=st->'history'->p_anchor;
if p_series<>'I' and p_series<>'Convergence' and not (p_series=any(string_to_array(spec->>'later',','))) then raise exception 'Anchor not assigned to this series';end if;
if p_series='I' and p_day>(st->>'day')::integer then raise exception 'Cannot establish future event';end if;
if p_series<>'I' and p_day>(series_row->>'cursor')::integer then raise exception 'Event beyond series cursor';end if;
fact=trim(coalesce(p_data->>'text',''));if fact='' then raise exception 'Actual text required';end if;
if p_op='fixed' then
if anchor is null or anchor='null'::jsonb then raise exception 'Record original historical outcome first';end if;
if p_series<>'I' then raise exception 'Only original series may register fixed anchor facts';end if;
if p_day<>(anchor->>'day')::integer then raise exception 'Fixed fact must use historical outcome day';end if;
k='continuity-fact:'||p_id::text;
b=jsonb_build_object('id',p_id,'anchor',p_anchor,'series',p_series,'day',p_day,'kind','fixed','text',fact,'source',p_reason,'original',anchor);
elsif p_op='question' then
k='continuity-question:'||p_id::text;
b=jsonb_build_object('id',p_id,'anchor',p_anchor,'series',p_series,'day',p_day,'kind','question','text',fact,'status','open','source',p_reason);
elsif p_op='resolve' then
issue=coalesce(p_data->>'question','');if issue !~ '^[0-9a-f-]{36}$' then raise exception 'Question ID required';end if;
k='continuity-question:'||issue;
select body into prev from public.gm_records where campaign_id=p_campaign and id=k;
if prev is null or prev->>'anchor'<>p_anchor or prev->>'status'<>'open' then raise exception 'Open question required';end if;
if anchor is null or anchor='null'::jsonb then raise exception 'Original outcome not established';end if;
if p_data->>'review' is distinct from 'consistent' then raise exception 'Explicit continuity review required';end if;
b=prev||jsonb_build_object('status','resolved','resolution',fact,'resolved_by',p_series,'resolved_day',p_day,'resolution_source',p_reason);
elsif p_op='clarify' then
if anchor is null or anchor='null'::jsonb then raise exception 'Original outcome not established';end if;
if p_data->>'review' is distinct from 'consistent' then raise exception 'Explicit continuity review required';end if;
k='continuity-clarification:'||p_id::text;
b=jsonb_build_object('id',p_id,'anchor',p_anchor,'series',p_series,'day',p_day,'kind','clarification','text',fact,'source',p_reason,'review','consistent');
else
k='continuity-proposal:'||p_id::text;
b=jsonb_build_object('id',p_id,'anchor',p_anchor,'series',p_series,'day',p_day,'kind','proposal','text',fact,'status','pending','source',p_reason);
end if;
else raise exception 'Unknown continuity operation';end if;
insert into public.gm_records(campaign_id,id,body) values(p_campaign,k,b) on conflict(campaign_id,id) do update set body=excluded.body;
r=jsonb_build_object('operation',p_op,'key',k,'record',b,'series',p_series,'day',p_day,'reason',p_reason,'strategic_revision',st->'revision');
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'continuity-event:'||p_id::text,r);return r;
end $$;
revoke all on function public.continuity_step(uuid,uuid,text,text,text,integer,jsonb,text) from public,anon,authenticated;
grant execute on function public.continuity_step(uuid,uuid,text,text,text,integer,jsonb,text) to authenticated;