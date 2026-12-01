-- PonteTalk: checks for sql/tutor_hub.sql. Run in Supabase → SQL Editor after tutor_hub.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t1 uuid:=gen_random_uuid(); t2 uuid:=gen_random_uuid(); t3 uuid:=gen_random_uuid(); t4 uuid:=gen_random_uuid(); t5 uuid:=gen_random_uuid();
  s uuid:=gen_random_uuid(); res text[]:='{}'; msg text; j jsonb; ids text; aw bigint;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t1,t2,t3,t4,t5,s]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t1,t2,t3,t4,t5,s]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id in (t1,t2,t3,t4,t5);
  insert into tutor_profiles(user_id,headline,teaches,levels,formats,visible) values
    (t1,'German B1 groups','{de}','{B1,B2}','{group,conversation}',true),
    (t2,'Spanish 1-to-1','{es}','{A1}','{one2one}',true),
    (t3,'Hidden teacher','{de}','{B1}','{group}',false),
    (t4,'Away teacher','{de}','{B1}','{group}',true),
    (t5,'Another German','{de}','{A2}','{one2one}',true);
  perform set_config('request.jwt.claim.sub',s::text,true);
  begin perform pt_tutor_hours_save(array['1e'],'Europe/Berlin',true); msg:='saved'; exception when others then msg:=sqlerrm; end;
  res:=res||format('1. Students can''t set a teacher schedule|%s|%s', msg like '%tutor_off%', msg);
  perform set_config('request.jwt.claim.sub',t1::text,true);
  j:=pt_tutor_hours_save(array['1e','2e','3e','4e','5e','6m','7m','9x','1z'],'Mars/Nowhere',true);
  res:=res||format('2. Schedule saves, bad slots and time zones are cleaned up|%s|%s', cardinality(array(select jsonb_array_elements_text(j->'slots')))=7 and j->>'tz'='Europe/Berlin', j->'slots');
  perform set_config('request.jwt.claim.sub',t2::text,true); perform pt_tutor_hours_save(array['1m','2m','3m','4m','5m'],'America/Mexico_City',false);
  perform set_config('request.jwt.claim.sub',t3::text,true); perform pt_tutor_hours_save(array['1e','2e','3e','4e','5e','6e','7e'],'Europe/Berlin',true);
  perform set_config('request.jwt.claim.sub',t5::text,true); perform pt_tutor_hours_save(array['1a','2a','3a','4a','5a','6a','7a'],'Europe/Berlin',true);
  perform pt_tutor_away_add(current_date, current_date+3, array['a'], 'Doctor');
  perform set_config('request.jwt.claim.sub',t4::text,true); perform pt_tutor_hours_save(array['1e','2e','3e','4e','5e','6e','7e'],'Europe/Berlin',true);
  aw:=pt_tutor_away_add(current_date-1, current_date+10, '{}', 'Holiday');
  begin perform pt_tutor_away_add(current_date+5, current_date+1, '{}', null); msg:='added'; exception when others then msg:=sqlerrm; end;
  res:=res||format('3. Blocked-out dates: end before start is refused|%s|%s', msg like '%away_dates%', msg);
  perform set_config('request.jwt.claim.sub',s::text,true);
  j:=pt_tutor_hub();
  select string_agg(x->>'headline', ', ' order by x->>'headline') into ids from jsonb_array_elements(j) x;
  res:=res||format('4. Hub lists only visible teachers|%s|%s', ids='Another German, Away teacher, German B1 groups, Spanish 1-to-1', ids);
  select string_agg(x->>'headline', ', ' order by x->>'headline') into ids from jsonb_array_elements(pt_tutor_hub('de','B1','group')) x;
  res:=res||format('5. Filters: language + level + lesson type|%s|%s', ids='Away teacher, German B1 groups', ids);
  select string_agg(x->>'headline', ', ' order by x->>'headline') into ids from jsonb_array_elements(pt_tutor_hub(null,null,null,6,'m')) x;
  res:=res||format('6. Filter by day + time of day (Sat mornings)|%s|%s', ids='German B1 groups', ids);
  select string_agg(x->>'headline', ', ' order by x->>'headline') into ids from jsonb_array_elements(pt_tutor_hub(null,null,null,null,null,true)) x;
  res:=res||format('7. "Free this week" leaves out teachers who blocked the whole week|%s|%s', ids='Another German, German B1 groups, Spanish 1-to-1', ids);
  select x->'week' into j from jsonb_array_elements(pt_tutor_hub()) x where x->>'headline'='Another German';
  res:=res||format('8. Blocked afternoons are taken out of "this week"|%s|%s', jsonb_array_length(j)=3, jsonb_array_length(j));
  j:=pt_tutor_profile(t5);
  res:=res||format('9. Profile shows schedule, blocked dates and Request (never met)|%s|%s', jsonb_array_length(j->'slots')=7 and jsonb_array_length(j->'away')=1 and (j->>'can_request')::boolean, j->>'can_request');
  res:=res||format('10. Teacher with Hub requests off: no Request button|%s|%s', not (pt_tutor_profile(t2)->>'can_request')::boolean, pt_tutor_profile(t2)->>'can_request');
  begin perform pt_tutor_request(t2); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('11. …and the request is refused|%s|%s', msg like '%tutor_not_available%', msg);
  perform pt_tutor_request(t5);
  res:=res||format('12. Request from the Hub reaches the teacher|%s|%s', exists(select 1 from tutor_students where tutor=t5 and student=s and status='pending') and exists(select 1 from notifications where user_id=t5 and kind='tutor_request'), 'ok');
  begin perform pt_tutor_request(t3); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('13. Hidden teachers can''t be requested|%s|%s', msg like '%tutor_not_available%', msg);
  perform pt_tutor_request(t1); perform pt_tutor_request(t4);
  update tutor_profiles set open_requests=true where user_id=t2;
  begin perform pt_tutor_request(t2); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('14. Max 3 open requests per student|%s|%s', msg like '%slow_down%', msg);
  perform set_config('request.jwt.claim.sub',t1::text,true);
  begin perform pt_tutor_away_delete(aw); exception when others then null; end;
  res:=res||format('15. Teachers can''t delete each other''s blocked dates|%s|%s', exists(select 1 from tutor_away where id=aw), 'ok');
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "🎓 Teacher Hub", got as "what happened" from qa_results order by n;
