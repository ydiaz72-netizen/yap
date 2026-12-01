-- PonteTalk: checks for sql/tutor_assign.sql. Run in Supabase → SQL Editor after tutor_connect, tutor_board and tutor_assign. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); s uuid:=gen_random_uuid(); p uuid:=gen_random_uuid(); t2 uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; n int; ls bigint; lp bigint; tid bigint; j jsonb;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,s,p,t2]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,s,p,t2]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id in (t,t2);
  insert into tutor_students(tutor,student,status,started_by,consent_at,answered_at) values (t,s,'active','tutor',now(),now()) returning id into ls;
  insert into tutor_students(tutor,student,status,started_by) values (t,p,'pending','tutor') returning id into lp;

  perform set_config('request.jwt.claim.sub',t::text,true);
  n:=pt_tutor_assign(array[ls,lp],'sb','de',array['sb:time','sbt:time'],'Verb in slot 2',3,current_date+3,'Watch the verb!');
  res:=res||format('1. Only the active student who agreed gets the task (not the pending one)|%s|%s tasks', n=1, n);
  select count(*) into n from notifications where user_id=s and kind='tutor_task';
  res:=res||format('2. The student gets a bell|%s|%s bell', n=1, n);
  begin perform pt_tutor_assign(array[ls],'sb','de','{}','x',5,current_date-1); msg:='ok'; exception when others then msg:=sqlerrm; end;
  res:=res||format('3. Due date in the past is refused|%s|%s', msg like '%task_due%', msg);

  -- answers before the task don't count; after: 2 matching, 1 other topic, 1 other language
  insert into learn_log(user_id,at,lang,game,skill,ok) values (s,now()-interval '1 day','de','sb','sb:time',true);
  insert into learn_log(user_id,lang,game,skill,ok) values (s,'de','sb','sb:time',true),(s,'de','sb','sbt:time',false),(s,'de','sb','sb:dat',true),(s,'es','sx','sxes:x',true);
  perform set_config('request.jwt.claim.sub',s::text,true);
  select x into j from pt_my_tasks() x limit 1; tid:=(j->>'id')::bigint;
  res:=res||format('4. Progress counts only new answers on that topic and language|%s|%s of %s', (j->>'progress')::int=2, j->>'progress', j->>'goal');
  res:=res||format('5. The student sees the tutor''s name and note|%s|%s · %s', j->'tutor'->>'name' is not null and j->>'note'='Watch the verb!', j->'tutor'->>'name', j->>'note');
  insert into learn_log(user_id,lang,game,skill,ok) values (s,'de','sb','sb:time',true),(s,'de','sb','sb:time',true);
  select x into j from pt_my_tasks() x limit 1;
  res:=res||format('5b. Task shows right / wrong and the mistake|%s|%s', (j->>'n')::int=4 and (j->>'ok')::int=3 and jsonb_array_length(j->'mist')=1, j->>'ok'||' of '||(j->>'n')||' right');
  res:=res||format('6. Progress stops at the goal|%s|%s of %s', (j->>'progress')::int=3, j->>'progress', j->>'goal');
  perform pt_task_done(tid);
  select done_at is null into msg from tutor_tasks where id=tid;
  res:=res||format('7. Game tasks can''t be ticked off by hand|%s|%s', msg='true', msg);

  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_tutor_assign(array[ls],'read','es','{}','Easy read: El mercado',1,current_date+2);
  perform set_config('request.jwt.claim.sub',s::text,true);
  select (x->>'id')::bigint into tid from pt_my_tasks() x where x->>'game'='read';
  perform pt_task_done(tid);
  select (x->>'progress')::int into n from pt_my_tasks() x where (x->>'id')::bigint=tid;
  res:=res||format('8. Easy read: the student taps Done|%s|%s', n=1, n);

  perform set_config('request.jwt.claim.sub',t::text,true);
  select count(*) into n from pt_tutor_tasks();
  res:=res||format('9. The tutor sees both tasks with progress|%s|%s', n=2, n);
  perform set_config('request.jwt.claim.sub',t2::text,true);
  select count(*) into n from pt_tutor_tasks();
  res:=res||format('10. Another tutor sees nothing|%s|%s', n=0, n);
  begin perform pt_tutor_assign(array[ls],'sb','de','{}','x',5,current_date+1); msg:='ok'; exception when others then msg:=sqlerrm; end;
  res:=res||format('11. Another tutor can''t give tasks to my student|%s|%s', msg like '%task_who%', msg);
  perform pt_tutor_task_cancel(tid);
  select cancelled_at is null into msg from tutor_tasks where id=tid;
  res:=res||format('12. Another tutor can''t cancel my task|%s|%s', msg='true', msg);

  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_tutor_task_cancel(tid);
  perform set_config('request.jwt.claim.sub',s::text,true);
  select count(*) into n from pt_my_tasks();
  res:=res||format('13. A cancelled task disappears for the student|%s|%s left', n=1, n);
  perform pt_tutor_end(ls);
  select count(*) into n from pt_my_tasks();
  res:=res||format('14. When the student leaves, all tasks disappear|%s|%s', n=0, n);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "Tutor Studio · Assign practice", got as "what happened" from qa_results order by n;
