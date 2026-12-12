create or replace function public.character_change(p_campaign uuid,p_sheet text,p_id uuid,p_op text,p_target text default '',p_amount integer default 1) returns jsonb language plpgsql security invoker set search_path='' as $$
declare b jsonb; h jsonb; item jsonb; lvl integer; tr text; n integer; cap integer; prior jsonb; a text;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
select body into b from public.character_sheets where campaign_id=p_campaign and id=p_sheet for update;
if not found then raise exception 'Character missing'; end if;
select body into prior from public.gm_records where campaign_id=p_campaign and id='char-event:'||p_id::text;
if found then return prior->'result'; end if;
if p_op in ('harm','heal') then
if exists(select 1 from jsonb_array_elements(coalesce(b->'harm','[]')) x where jsonb_typeof(x)<>'object' or not (x ? 'level') or not (x ? 'name')) then raise exception 'Convert legacy harm entries before continuing'; end if;
end if;
case p_op
when 'harm' then
if p_amount not between 1 and 3 or length(trim(p_target)) not between 1 and 120 then raise exception 'Invalid harm'; end if;
h=coalesce(b->'harm','[]'); lvl=p_amount;
loop
cap=case when lvl=3 then 1 else 2 end;
select count(*) into n from jsonb_array_elements(h) x where (x->>'level')::integer=lvl;
exit when n<cap; lvl=lvl+1; if lvl>3 then raise exception 'Fatal harm threshold: GM must resolve'; end if;
end loop;
b=jsonb_set(b,'{harm}',h||jsonb_build_array(jsonb_build_object('level',lvl,'name',trim(p_target))));
when 'heal' then
n=coalesce((b->>'healing')::integer,0);
if n<6 then raise exception 'Healing clock not complete (6 ticks)'; end if;
h='[]'; for item in select value from jsonb_array_elements(coalesce(b->'harm','[]')) loop
lvl=(item->>'level')::integer-1; if lvl>0 then h=h||jsonb_build_array(jsonb_set(item,'{level}',to_jsonb(lvl))); end if;
end loop;
b=jsonb_set(jsonb_set(b,'{harm}',h),'{healing}',to_jsonb(n-6));
when 'trauma' then
n=coalesce((b->>'trauma')::integer,0);
if n>=4 or length(trim(p_target)) not between 1 and 100 then raise exception 'Invalid trauma'; end if;
b=b||jsonb_build_object('stress',0,'trauma',n+1,'trauma_conditions',coalesce(b->'trauma_conditions','[]')||jsonb_build_array(trim(p_target)),'retirement_required',n+1>=4);
when 'award_xp','advance_action','advance_ability' then
b=jsonb_set(b,'{xp_tracks}',coalesce(b->'xp_tracks','{}'));
if p_op='advance_action' then
tr=case when p_target in ('Doctor','Hack','Rig','Study') then 'Insight' when p_target in ('Helm','Scramble','Scrap','Skulk') then 'Prowess' when p_target in ('Attune','Command','Consort','Sway') then 'Resolve' else null end;
elsif p_op='advance_ability' then tr='Playbook'; else tr=p_target; end if;
if tr is null or tr not in ('Insight','Prowess','Resolve','Playbook') then raise exception 'Invalid XP track'; end if;
n=coalesce((b->'xp_tracks'->>tr)::integer,0);
if p_op='award_xp' then if p_amount not between 1 and 8 then raise exception 'Invalid XP award'; end if; n=n+p_amount;
else
if n<(case when tr='Playbook' then 8 else 6 end) then raise exception 'Insufficient XP'; end if;
if p_op='advance_action' then
a=p_target; cap=coalesce((b->'actions'->>a)::integer,0);
if cap>=3 then raise exception 'Action cap reached; mastery not yet supported'; end if;
b=jsonb_set(b,array['actions',a],to_jsonb(cap+1));
else
if length(trim(p_target)) not between 1 and 100 or coalesce(b->'abilities','[]') ? trim(p_target) then raise exception 'Invalid or duplicate ability'; end if;
b=jsonb_set(b,'{abilities}',coalesce(b->'abilities','[]')||jsonb_build_array(trim(p_target)));
end if; n=n-(case when tr='Playbook' then 8 else 6 end);
end if;
b=jsonb_set(b,array['xp_tracks',tr],to_jsonb(n));
else raise exception 'Unknown operation';
end case;
update public.character_sheets set body=b where campaign_id=p_campaign and id=p_sheet;
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'char-event:'||p_id::text,jsonb_build_object('sheet',p_sheet,'operation',p_op,'target',p_target,'result',b));
return b;
end $$;
revoke all on function public.character_change(uuid,text,uuid,text,text,integer) from public,anon,authenticated;
grant execute on function public.character_change(uuid,text,uuid,text,text,integer) to authenticated;
create or replace function public.resolve_downtime(p_campaign uuid,p_episode text,p_id uuid,p_sheet text,p_activity text,p_target text default '',p_roll integer default null,p_critical boolean default false,p_paid boolean default false) returns jsonb language plpgsql security invoker set search_path='' as $$
declare b jsonb; n integer; cost integer; result jsonb; ticks integer; old integer; key text; st text;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
select status into st from public.downtime_intervals where campaign_id=p_campaign and episode=p_episode for update;
if not found then raise exception 'Interval not found'; end if;
select e.result into result from public.downtime_events e where campaign_id=p_campaign and id=p_id;
if found then return result; end if;
if st<>'open' then raise exception 'Interval closed'; end if;
select body into b from public.character_sheets where campaign_id=p_campaign and id=p_sheet for update;
if not found then raise exception 'Character missing'; end if;
select count(*) into n from public.downtime_events where campaign_id=p_campaign and episode=p_episode and sheet_id=p_sheet and not paid;
if n>=2 and not p_paid then raise exception 'Free activities exhausted'; end if;
cost=case when p_paid then 1 else 0 end;
if coalesce((b->>'cred')::integer,0)<cost then raise exception 'Insufficient personal Cred'; end if;
b=jsonb_set(b,'{cred}',to_jsonb(coalesce((b->>'cred')::integer,0)-cost));
if p_activity in ('vice','recover','project') and (p_roll is null or p_roll not between 1 and 6 or (p_critical and p_roll<>6)) then raise exception 'Valid physical roll required'; end if;
ticks=case when p_critical then 5 when p_roll=6 then 3 when p_roll>=4 then 2 else 1 end;
result=jsonb_build_object('activity',p_activity,'paid',p_paid,'cost',cost);
case p_activity
when 'vice' then
old=coalesce((b->>'stress')::integer,0);
b=jsonb_set(b,'{stress}',to_jsonb(greatest(0,old-p_roll)));
result=result||jsonb_build_object('stress_recovered',least(old,p_roll),'overindulgence',p_roll>old);
when 'train' then
if p_target not in ('Insight','Prowess','Resolve','Playbook') then raise exception 'Invalid XP track'; end if;
if exists(select 1 from public.downtime_events where campaign_id=p_campaign and episode=p_episode and sheet_id=p_sheet and activity='train' and target=p_target) then raise exception 'Track already trained this interval'; end if;
b=jsonb_set(b,'{xp_tracks}',coalesce(b->'xp_tracks','{}'::jsonb));
old=coalesce((b->'xp_tracks'->>p_target)::integer,0);
b=jsonb_set(b,array['xp_tracks',p_target],to_jsonb(old+1));
result=result||jsonb_build_object('track',p_target,'xp',old+1);
when 'recover' then
old=coalesce((b->>'healing')::integer,0);
b=jsonb_set(b,'{healing}',to_jsonb(old+ticks));
result=result||jsonb_build_object('ticks',ticks,'healing_total',old+ticks,'gm_review',old+ticks>=6);
when 'project' then
if length(trim(p_target)) not between 1 and 100 then raise exception 'Project name required'; end if;
b=jsonb_set(b,'{projects}',coalesce(b->'projects','{}'::jsonb));
old=coalesce((b->'projects'->>p_target)::integer,0);
b=jsonb_set(b,array['projects',p_target],to_jsonb(old+ticks));
result=result||jsonb_build_object('ticks',ticks,'project_total',old+ticks);
when 'repair' then
perform public.crew_change(p_campaign,p_id,'repair',p_target,1,'Downtime '||p_episode||' '||p_sheet);
result=result||jsonb_build_object('system',p_target,'crew_cred_cost',1);
else raise exception 'Unsupported activity';
end case;
update public.character_sheets set body=b where campaign_id=p_campaign and id=p_sheet;
insert into public.downtime_events(campaign_id,episode,id,sheet_id,activity,target,roll,critical,paid,result) values(p_campaign,p_episode,p_id,p_sheet,p_activity,p_target,p_roll,p_critical,p_paid,result);
return result;
end $$;
revoke all on function public.resolve_downtime(uuid,text,uuid,text,text,text,integer,boolean,boolean) from public,anon,authenticated;
grant execute on function public.resolve_downtime(uuid,text,uuid,text,text,text,integer,boolean,boolean) to authenticated;