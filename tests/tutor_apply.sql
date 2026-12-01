-- PonteTalk: checks for sql/tutor_apply.sql. Run in Supabase → SQL Editor after all tutor_*.sql files. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare ad uuid:=gen_random_uuid(); t uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); s uuid:=gen_random_uuid(); act uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; n int; j jsonb;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[ad,t,x,s]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[ad,t,x,s]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  insert into admins(user_id) values (ad);

  perform set_config('request.jwt.claim.sub',t::text,true);
  begin perform pt_tutor_set(null,true); msg:='on'; exception when others then msg:=sqlerrm; end;
  res:=res||format('1. Can''t switch Tutor Studio on without approval|%s|%s', msg like '%tutor_not_approved%', msg);
  begin perform pt_tutor_apply('hi',array['de']); msg:='ok'; exception when others then msg:=sqlerrm; end;
  res:=res||format('2. Too short application is refused|%s|%s', msg like '%tutor_apply_short%', msg);
  msg:=pt_tutor_apply('I have taught German to adults for 6 years, online and in groups.',array['de','es']);
  res:=res||format('3. Application sent (pending)|%s|%s', msg='pending', msg);
  select count(*) into n from notifications where user_id=ad and kind='tutor_apply';
  res:=res||format('4. Admin gets a bell|%s|%s bell', n=1, n);
  res:=res||format('5. Applicant sees pending status|%s|%s', pt_tutor_me()->'app'->>'status'='pending', pt_tutor_me()->'app'->>'status');
  begin perform pt_admin_tutor_decide(t,true); msg:='decided'; exception when others then msg:=sqlerrm; end;
  res:=res||format('6. Non-admins can''t approve (not even themselves)|%s|%s', msg like '%not_admin%', msg);
  begin perform pt_admin_tutor_apps(); msg:='listed'; exception when others then msg:=sqlerrm; end;
  res:=res||format('7. Non-admins can''t see applications|%s|%s', msg like '%not_admin%', msg);

  perform set_config('request.jwt.claim.sub',ad::text,true);
  select count(*) into n from pt_admin_tutor_apps() a where a->>'status'='pending';
  res:=res||format('8. Admin sees the application with email|%s|%s', n=1 and (select a->>'email' from pt_admin_tutor_apps() a limit 1) like 'qa-%', n);
  res:=res||format('9. Pending count for the badge|%s|%s', pt_admin_tutor_count()=1, pt_admin_tutor_count());
  perform pt_admin_tutor_decide(t,true,null);
  select tutor_on::text into msg from profiles where id=t;
  res:=res||format('10. Approving switches Tutor Studio on|%s|%s', msg='true', msg);
  select count(*) into n from notifications where user_id=t and kind='tutor_decided';
  res:=res||format('11. Applicant gets a bell with the decision|%s|%s', n=1, n);

  perform set_config('request.jwt.claim.sub',x::text,true);
  perform pt_tutor_apply('I would like to teach Spanish conversation to beginners.',array['es']);
  perform set_config('request.jwt.claim.sub',ad::text,true);
  perform pt_admin_tutor_decide(x,false,'Please host a few sessions first.');
  perform set_config('request.jwt.claim.sub',x::text,true);
  begin perform pt_tutor_apply('Trying again right away with a longer text here.',array['es']); msg:='ok'; exception when others then msg:=sqlerrm; end;
  res:=res||format('12. After a no, wait 7 days before applying again|%s|%s', msg like '%tutor_apply_wait%', msg);
  res:=res||format('13. They can read the admin''s note|%s|%s', pt_tutor_me()->'app'->>'note'='Please host a few sessions first.', pt_tutor_me()->'app'->>'note');

  -- reach: t hosted a session yesterday, s joined but didn't opt in
  insert into activities(id,host_id,title,language_a,starts_at,duration_min,seats,host_time_zone) values (act,t,'QA','de',now()-interval '1 day',60,4,'Europe/Berlin');
  insert into participants(activity_id,user_id,status) values (act,s,'joined');
  perform set_config('request.jwt.claim.sub',t::text,true);
  j:=pt_tutor_reach();
  res:=res||format('14. Prospects page: sessions, people met, people open to invitations|%s|%s', (j->>'sessions')::int=1 and (j->>'people')::int=1 and (j->>'open')::int=0, j);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "Tutor Studio · Apply", got as "what happened" from qa_results order by n;
