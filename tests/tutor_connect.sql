-- PonteTalk: checks for sql/tutor_connect.sql. Safe to run in Supabase → SQL Editor after tutor_connect.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); s uuid:=gen_random_uuid(); o uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); act uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; n int; lid bigint; lid2 bigint; j jsonb;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,s,o,x]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,s,o,x]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  -- t hosted a session yesterday; s and o joined it. x never met t.
  insert into activities(id,host_id,title,language_a,starts_at,duration_min,seats,host_time_zone) values (act,t,'QA tutor session','de',now()-interval '1 day',60,4,'Europe/Berlin');
  insert into participants(activity_id,user_id,status) values (act,s,'joined'),(act,o,'joined');

  perform set_config('request.jwt.claim.sub',t::text,true);
  begin perform pt_tutor_prospects(); msg:='listed'; exception when others then msg:=sqlerrm; end;
  res:=res||format('1. Prospects need Tutor Studio switched on|%s|%s', msg like '%tutor_off%', msg);
  begin insert into tutor_applications(user_id,about,status) values (t,'QA approved tutor for the connect checks.','approved'); exception when undefined_table then null; end;
  perform pt_tutor_set(null,true);
  select count(*) into n from pt_tutor_prospects();
  res:=res||format('2. Nobody shows before they opt in|%s|%s prospects', n=0, n);

  perform set_config('request.jwt.claim.sub',s::text,true); perform pt_tutor_set(true,null);
  perform set_config('request.jwt.claim.sub',x::text,true); perform pt_tutor_set(true,null);
  perform set_config('request.jwt.claim.sub',t::text,true);
  select count(*) into n from pt_tutor_prospects();
  res:=res||format('3. Only people from my sessions who opted in show (s yes, o no, x never met)|%s|%s prospects', n=1, n);
  begin perform pt_tutor_invite(x); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('4. Can''t invite someone who never joined my session|%s|%s', msg like '%tutor_not_prospect%', msg);
  begin perform pt_tutor_invite(o); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('5. Can''t invite someone who didn''t opt in|%s|%s', msg like '%tutor_not_prospect%', msg);
  lid:=pt_tutor_invite(s);
  select count(*) into n from notifications where user_id=s and kind='tutor_invite';
  res:=res||format('6. Invite works and the student gets a bell|%s|%s bell', n=1, n);
  begin perform pt_tutor_invite(s); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('7. Only one invitation per person|%s|%s', msg like '%tutor_already%', msg);
  begin perform pt_tutor_answer(lid,true); msg:='answered'; exception when others then msg:=sqlerrm; end;
  res:=res||format('8. The tutor can''t accept their own invitation|%s|%s', msg like '%tutor_not_pending%', msg);
  select status into msg from tutor_students where id=lid;
  res:=res||format('9. Nothing is active before the student agrees|%s|%s', msg='pending', msg);

  perform set_config('request.jwt.claim.sub',s::text,true);
  select count(*) into n from pt_tutor_links() l where l->>'status'='pending' and l->>'role'='student';
  res:=res||format('10. The student sees the invitation|%s|%s', n=1, n);
  perform pt_tutor_answer(lid,true);
  select status||' / consent '||(consent_at is not null) into msg from tutor_students where id=lid;
  res:=res||format('11. Accepting makes it active and records consent|%s|%s', msg='active / consent true', msg);
  select count(*) into n from notifications where user_id=t and kind='tutor_yes';
  res:=res||format('12. The tutor gets a bell when the student joins|%s|%s bell', n=1, n);
  perform pt_tutor_end(lid);
  select status into msg from tutor_students where id=lid;
  res:=res||format('13. The student can leave anytime|%s|%s', msg='ended', msg);
  select count(*) into n from pt_tutor_hosts_met();
  res:=res||format('14. After leaving, the tutor shows again under Tutors you''ve met|%s|%s', n=1, n);
  lid2:=pt_tutor_request(t);
  select status||' / '||started_by||' / consent '||(consent_at is not null) into msg from tutor_students where id=lid2;
  res:=res||format('15. The student can ask for lessons again (agreeing at the same time)|%s|%s', msg='pending / student / consent true', msg);
  begin perform pt_tutor_answer(lid2,true); msg:='answered'; exception when others then msg:=sqlerrm; end;
  res:=res||format('16. The student can''t accept their own request|%s|%s', msg like '%tutor_not_pending%', msg);

  perform set_config('request.jwt.claim.sub',o::text,true);
  begin perform pt_tutor_request(t); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('17. Any attendee can ask the tutor for lessons|%s|%s', msg='sent', msg);
  perform set_config('request.jwt.claim.sub',x::text,true);
  begin perform pt_tutor_request(t); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('18. Someone who never joined their session can''t|%s|%s', msg like '%tutor_not_available%', msg);

  perform set_config('request.jwt.claim.sub',t::text,true);
  select count(*) into n from pt_tutor_links() l where l->>'status'='pending' and l->>'started_by'='student';
  res:=res||format('19. The tutor sees both lesson requests|%s|%s', n=2, n);
  perform pt_tutor_answer(lid2,true);
  select status into msg from tutor_students where id=lid2;
  res:=res||format('20. The tutor accepts the request|%s|%s', msg='active', msg);

  perform set_config('request.jwt.claim.sub',s::text,true);
  begin perform pt_block(t); exception when undefined_function then insert into user_blocks(a,b) values (s,t); end;
  perform set_config('request.jwt.claim.sub',t::text,true);
  select count(*) into n from pt_tutor_links() l where (l->>'user_id')::uuid=s;
  res:=res||format('21. After a block, the link is hidden|%s|%s', n=0, n);

  perform set_config('request.jwt.claim.sub','',true);
  begin perform pt_tutor_links(); select count(*) into n from pt_tutor_links(); msg:=n::text; exception when others then msg:=sqlerrm; end;
  res:=res||format('22. Signed-out sees nothing|%s|%s', msg='0', msg);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "Tutor Studio · Connect", got as "what happened" from qa_results order by n;
