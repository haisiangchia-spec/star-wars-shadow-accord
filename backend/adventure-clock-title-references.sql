-- Append the prepared location reference to both the original and editable titles.
-- Episode-wide clocks are displayed with the episode reference, not their originating scene.
do $clock_titles$
declare rec record; ep jsonb; sc jsonb; clock jsonb; ep_list jsonb; scene_list jsonb; clock_list jsonb; refs jsonb; item record; suffix text; title text; original text; prepared jsonb; cfg jsonb;
 episode_wide constant text[] := array['E01-C01','E01-C05','E02-C02','E02-C03','E03-C02','E04-C03','E04-C05','E04-C06','E05-C02','E05-C06','E06-C01','E06-C05','E07-C02','E07-C05','E08-C04','E09-C02','E09-C06','E10-C02','E10-C08'];
begin
 for rec in select campaign_id,body from public.gm_records where id='pack' for update loop
  ep_list='[]';refs='{}';
  for ep in select elem from jsonb_array_elements(rec.body->'episodes') elem loop
   if jsonb_typeof(ep->'clocks')='array' then
    clock_list='[]';
    for clock in select elem from jsonb_array_elements(ep->'clocks') elem loop
     suffix=' ('||(ep->>'id')||')'; title=regexp_replace(clock->>'title','\s+\(E[0-9]{2}(-S[0-9]{2})?\)$','','i')||suffix;
     refs=refs||jsonb_build_object(clock->>'id',jsonb_build_object('suffix',suffix,'title',title));
     clock_list=clock_list||jsonb_build_array(jsonb_set(clock,'{title}',to_jsonb(title)));
    end loop;
    ep=jsonb_set(ep,'{clocks}',clock_list);
   end if;
   scene_list='[]';
   for sc in select elem from jsonb_array_elements(ep->'scenes') elem loop
    if jsonb_typeof(sc->'clocks')='array' then
     clock_list='[]';
     for clock in select elem from jsonb_array_elements(sc->'clocks') elem loop
      suffix=' ('||(case when (clock->>'id')=any(episode_wide) then ep->>'id' else sc->>'id' end)||')';
      title=regexp_replace(clock->>'title','\s+\(E[0-9]{2}(-S[0-9]{2})?\)$','','i')||suffix;
      refs=refs||jsonb_build_object(clock->>'id',jsonb_build_object('suffix',suffix,'title',title));
      clock_list=clock_list||jsonb_build_array(jsonb_set(clock,'{title}',to_jsonb(title)));
     end loop;
     sc=jsonb_set(sc,'{clocks}',clock_list);
    end if;
    scene_list=scene_list||jsonb_build_array(sc);
   end loop;
   ep_list=ep_list||jsonb_build_array(jsonb_set(ep,'{scenes}',scene_list));
  end loop;
  update public.gm_records set body=jsonb_set(rec.body,'{episodes}',ep_list) where campaign_id=rec.campaign_id and id='pack';
  for item in select key,value from jsonb_each(refs) loop
   suffix=item.value->>'suffix';title=item.value->>'title';
   update public.gm_records set body=jsonb_set(body,'{title}',to_jsonb(case when trim(coalesce(body->>'title',''))='' then title else regexp_replace(body->>'title','\s+\(E[0-9]{2}(-S[0-9]{2})?\)$','','i')||suffix end))
    where campaign_id=rec.campaign_id and id in ('tracker-config:scene:'||item.key,'clock:'||item.key)
      and (body->>'title' is null or body->>'title' not like '%'||suffix);
   update public.reveals set body=jsonb_set(body,'{title}',to_jsonb(case when trim(coalesce(body->>'title',''))='' then title else regexp_replace(body->>'title','\s+\(E[0-9]{2}(-S[0-9]{2})?\)$','','i')||suffix end))
    where campaign_id=rec.campaign_id and id in ('clock:'||item.key,'tracker:scene:'||item.key)
      and (body->>'title' is null or body->>'title' not like '%'||suffix);
  end loop;
 end loop;
end $clock_titles$;