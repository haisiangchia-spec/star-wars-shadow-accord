create function public.character_change(p_campaign uuid,p_sheet text,p_id uuid,p_op text,p_target text default '',p_amount integer default 1) returns jsonb language plpgsql security invoker set search_path='' as $$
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
if n<4 then raise exception 'Healing clock not complete (4 ticks; provisional setting)'; end if;
h='[]'; for item in select value from jsonb_array_elements(coalesce(b->'harm','[]')) loop
lvl=(item->>'level')::integer-1; if lvl>0 then h=h||jsonb_build_array(jsonb_set(item,'{level}',to_jsonb(lvl))); end if;
end loop;
b=jsonb_set(jsonb_set(b,'{harm}',h),'{healing}',to_jsonb(n-4));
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
if n<8 then raise exception 'Insufficient XP (8 required; provisional track size)'; end if;
if p_op='advance_action' then
a=p_target; cap=coalesce((b->'actions'->>a)::integer,0);
if cap>=3 then raise exception 'Action cap reached; mastery not yet supported'; end if;
b=jsonb_set(b,array['actions',a],to_jsonb(cap+1));
else
if length(trim(p_target)) not between 1 and 100 or coalesce(b->'abilities','[]') ? trim(p_target) then raise exception 'Invalid or duplicate ability'; end if;
b=jsonb_set(b,'{abilities}',coalesce(b->'abilities','[]')||jsonb_build_array(trim(p_target)));
end if; n=n-8;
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