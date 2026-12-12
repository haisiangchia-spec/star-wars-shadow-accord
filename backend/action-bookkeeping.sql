create or replace function public.resolve_action_bookkeeping(p_campaign uuid,p_roll uuid,p_gambit boolean default false,p_push boolean default false,p_assistant text default null,p_award_gambit boolean default false,p_award_xp boolean default true) returns jsonb language plpgsql security invoker set search_path='' as $$
declare r public.roll_requests%rowtype; b jsonb; a jsonb; track text; delta integer; st integer; ast integer; result jsonb; g integer;
begin
if not exists(select 1 from public.memberships where campaign_id=p_campaign and user_id=auth.uid() and role='gm') then raise exception 'GM required'; end if;
select * into r from public.roll_requests where campaign_id=p_campaign and id=p_roll for update;
if not found or r.kind<>'action' then raise exception 'Action roll required'; end if;
select body into result from public.gm_records where campaign_id=p_campaign and id='action-event:'||p_roll::text;
if found then return result; end if;
if r.status<>'pending' then raise exception 'Roll not pending'; end if;
if p_gambit and p_award_gambit then raise exception 'Gambit-funded roll cannot generate gambit'; end if;
if p_award_gambit and (r.position<>'Risky' or r.value<>6) then raise exception 'Gambit requires risky six or critical'; end if;
if p_assistant=r.sheet_id then raise exception 'Cannot assist own action'; end if;
track=case when r.action in ('Doctor','Hack','Rig','Study') then 'Insight' when r.action in ('Helm','Scramble','Scrap','Skulk') then 'Prowess' when r.action in ('Attune','Command','Consort','Sway') then 'Resolve' else null end;
if track is null then raise exception 'Invalid action'; end if;
perform 1 from public.character_sheets where campaign_id=p_campaign and id in (r.sheet_id,p_assistant) order by id for update;
select body into b from public.character_sheets where campaign_id=p_campaign and id=r.sheet_id;
if p_assistant is not null then
select body into a from public.character_sheets where campaign_id=p_campaign and id=p_assistant;
if not found then raise exception 'Assistant missing'; end if;
ast=coalesce((a->>'stress')::integer,0)+1;
if ast>=9 then raise exception 'Assistant trauma threshold: resolve manually'; end if;
end if;
st=coalesce((b->>'stress')::integer,0)+case when p_push then 2 else 0 end;
if st>=9 then raise exception 'Actor trauma threshold: resolve manually'; end if;
delta=case when p_gambit then -1 when p_award_gambit then 1 else 0 end;
if delta<>0 then
perform public.crew_change(p_campaign,p_roll,'gambit','',delta,'Action roll '||r.action);
end if;
b=jsonb_set(b,'{stress}',to_jsonb(st));
if p_award_xp and r.position='Desperate' then
b=jsonb_set(b,'{xp_tracks}',coalesce(b->'xp_tracks','{}'::jsonb));
b=jsonb_set(b,array['xp_tracks',track],to_jsonb(coalesce((b->'xp_tracks'->>track)::integer,0)+1));
end if;
update public.character_sheets set body=b where campaign_id=p_campaign and id=r.sheet_id;
if p_assistant is not null then update public.character_sheets set body=jsonb_set(a,'{stress}',to_jsonb(ast)) where campaign_id=p_campaign and id=p_assistant; end if;
result=jsonb_build_object('roll',p_roll,'action',r.action,'push_stress',case when p_push then 2 else 0 end,'assistant',p_assistant,'assist_stress',case when p_assistant is not null then 1 else 0 end,'gambit_delta',delta,'xp_track',track,'xp_awarded',case when p_award_xp and r.position='Desperate' then 1 else 0 end);
insert into public.gm_records(campaign_id,id,body) values(p_campaign,'action-event:'||p_roll::text,result);
update public.roll_requests set status='resolved' where campaign_id=p_campaign and id=p_roll;
return result;
end $$;
revoke all on function public.resolve_action_bookkeeping(uuid,uuid,boolean,boolean,text,boolean,boolean) from public,anon,authenticated;
grant execute on function public.resolve_action_bookkeeping(uuid,uuid,boolean,boolean,text,boolean,boolean) to authenticated;
create or replace function public.prevent_roll_reopen() returns trigger language plpgsql security invoker set search_path='' as $$
begin
if old.status<>'pending' and new.status<>old.status then raise exception 'Finalized roll cannot be reopened'; end if;
return new;
end $$;
create trigger roll_no_reopen before update of status on public.roll_requests for each row execute function public.prevent_roll_reopen();