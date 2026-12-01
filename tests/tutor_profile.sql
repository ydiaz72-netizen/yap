-- PonteTalk: checks for sql/tutor_profile.sql. Run in Supabase → SQL Editor after all tutor_*.sql files. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); s uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); a1 uuid:=gen_random_uuid(); a2 uuid:=gen_random_uuid(); a3 uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; j jsonb;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,s,x]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,s,x]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  -- t hosted a session last week (s joined), has a public one next week and a private one
  insert into activities(id,host_id,title,language_a,starts_at,duration_min,seats,host_time_zone) values
    (a1,t,'QA past','de',now()-interval '5 days',60,4,'Europe/Berlin'),
    (a2,t,'QA free German café','de',now()+interval '5 days',60,6,'Europe/Berlin'),
    (a3,t,'QA private','de',now()+interval '6 days',60,1,'Europe/Berlin');
  update activities set visibility='private' where id=a3;
  insert into participants(activity_id,user_id,status) values (a1,s,'joined');

  perform set_config('request.jwt.claim.sub',t::text,true);
  begin perform pt_tutor_profile_save('x','y','{de}','{A1}','{group}',true); msg:='saved'; exception when others then msg:=sqlerrm; end;
  res:=res||format('1. Only tutors (Studio on) can have a profile|%s|%s', msg like '%tutor_off%', msg);
  update profiles set tutor_on=true where id=t;
  j:=pt_tutor_profile_save('  German for daily life  ','Hi! I teach friendly German.',array['de','es','<script>'],array['A1','B1','Z9'],array['group','free','paid'],false);
  res:=res||format('2. Saved and cleaned (bad language, level and format dropped)|%s|%s', j->>'headline'='German for daily life' and j->'teaches'='["de", "es"]'::jsonb and jsonb_array_length(j->'levels')=2 and jsonb_array_length(j->'formats')=2, j);

  perform set_config('request.jwt.claim.sub',s::text,true);
  res:=res||format('3. Not public yet: others see nothing|%s|%s', pt_tutor_profile(t) is null, coalesce(pt_tutor_profile(t)::text,'null'));
  perform set_config('request.jwt.claim.sub',t::text,true);
  res:=res||format('4. The tutor can preview their own hidden profile|%s|%s', (pt_tutor_profile(t)->>'mine')::boolean, pt_tutor_profile(t)->>'mine');
  perform pt_tutor_profile_save('German for daily life','Hi!','{de}','{A1}','{group,free}',true);

  perform set_config('request.jwt.claim.sub',s::text,true);
  j:=pt_tutor_profile(t);
  res:=res||format('5. Public profile shows only upcoming public sessions|%s|%s', jsonb_array_length(j->'sessions')=1 and j->'sessions'->0->>'title'='QA free German café', j->'sessions');
  res:=res||format('6. Sessions hosted are counted|%s|%s', (j->>'hosted')::int=1, j->>'hosted');
  res:=res||format('7. Someone who joined their session can request lessons|%s|%s', (j->>'can_request')::boolean, j->>'can_request');
  perform set_config('request.jwt.claim.sub',x::text,true);
  -- (after tutor_hub.sql: strangers can request when the teacher allows Hub requests; here she switched them off)
  begin execute format('update tutor_profiles set open_requests = false where user_id = %L', t); exception when undefined_column then null; end;
  j:=pt_tutor_profile(t);
  res:=res||format('8. Someone who never joined sees the profile but can''t request (Hub requests off)|%s|%s', j is not null and not (j->>'can_request')::boolean, j->>'can_request');
  begin perform pt_block(t); exception when undefined_function then insert into user_blocks(a,b) values (x,t); end;
  res:=res||format('9. Blocked people see nothing|%s|%s', pt_tutor_profile(t) is null, coalesce(pt_tutor_profile(t)::text,'null'));
  perform set_config('request.jwt.claim.sub',t::text,true);
  update profiles set tutor_on=false where id=t;
  perform set_config('request.jwt.claim.sub',s::text,true);
  res:=res||format('10. Studio off hides the profile|%s|%s', pt_tutor_profile(t) is null, coalesce(pt_tutor_profile(t)::text,'null'));
  perform set_config('request.jwt.claim.sub','',true);
  begin perform pt_tutor_profile(t); msg:='seen'; exception when others then msg:=sqlerrm; end;
  res:=res||format('11. Signed-out can''t open profiles|%s|%s', msg like '%sign_in_required%', msg);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "Tutor Studio · Teacher profile", got as "what happened" from qa_results order by n;
