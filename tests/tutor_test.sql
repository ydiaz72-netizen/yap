-- PonteTalk: checks for sql/tutor_test.sql. Run in Supabase → SQL Editor after tutor_test.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); x uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; gid bigint; tq bigint; asg bigint; j jsonb; Q jsonb; att bigint;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,a,b,x]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,a,b,x]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id=t;
  insert into tutor_groups(tutor,name) values (t,'QA B1') returning id into gid;
  insert into tutor_students(tutor,student,status,started_by,consent_at,group_id) values (t,a,'active','tutor',now(),gid),(t,b,'active','tutor',now(),gid);
  Q:='[{"t":"mc","q":"Ich ___ gegangen.","o":["habe","bin"],"a":1,"pts":2},
       {"t":"gap","q":"Wir ___ gespielt.","a":["haben"]},
       {"t":"write","q":"Beschreibe dein Wochenende (3 Sätze).","pts":5,"model":"Am Samstag bin ich…"}]'::jsonb;
  perform set_config('request.jwt.claim.sub',t::text,true);
  begin perform pt_tq_save(null,'Quiz with essay','de','B1',null,Q,'quiz',null); msg:='saved'; exception when others then msg:=sqlerrm; end;
  res:=res||format('1. Written answers only in tests (quizzes stay auto-checked)|%s|%s', msg like '%quiz_write_test_only%', msg);
  tq:=pt_tq_save(null,'B1 Test Perfekt','de','B1',null,Q,'test',300);
  res:=res||format('2. Test saved: time limit capped at 180 min, points kept|%s|%s', (select kind='test' and mins=180 from tutor_quizzes where id=tq) and (select (questions->2->>'pts')::int=5 from tutor_quizzes where id=tq), (select mins from tutor_quizzes where id=tq));
  update tutor_quizzes set mins=30 where id=tq;
  begin perform pt_tq_live_start(null,tq,0); msg:='live'; exception when others then msg:=sqlerrm; end;
  asg:=pt_tq_assign(tq,gid,null,null);
  perform set_config('request.jwt.claim.sub',a::text,true);
  j:=pt_tq_take(asg);
  res:=res||format('3. Before starting: only an intro (questions, points, time), no questions yet|%s|%s', j->>'state'='new' and (j->>'n')::int=3 and (j->>'points')::int=8 and not (j ? 'questions'), j);
  j:=pt_tq_test_start(asg);
  res:=res||format('4. Start: the clock runs, questions without answers or model answer|%s|%s', j->'deadline' is not null and jsonb_array_length(j->'questions')=3 and not (j::text like '%Samstag%' or j::text like '%"a"%'), j->>'deadline');
  perform pt_tq_test_save(asg,'[1,"haben","Am Samstag habe ich gespielt."]'::jsonb);
  res:=res||format('5. Answers auto-save|%s|%s', (select answers->>2 from tutor_quiz_attempts where assign_id=asg and user_id=a)='Am Samstag habe ich gespielt.', 'ok');
  j:=pt_tq_submit(asg,'[1,"haben","Am Samstag habe ich Fußball gespielt."]'::jsonb,600);
  res:=res||format('6. Hand in: no score, no answers until the tutor releases|%s|%s', j->>'sent'='true' and not (j ? 'score') and not (j ? 'questions'), j);
  begin perform pt_tq_submit(asg,'[0,"x","y"]'::jsonb,1); msg:='again'; exception when others then msg:=sqlerrm; end;
  res:=res||format('7. One attempt only|%s|%s', msg like '%test_done%', msg);
  begin perform pt_tq_test_start(asg); msg:='restarted'; exception when others then msg:=sqlerrm; end;
  res:=res||format('8. Can''t restart a finished test|%s|%s', msg like '%test_done%', msg);
  j:=(select e from jsonb_array_elements(pt_my_quizzes()) e where (e->>'id')::bigint=asg);
  res:=res||format('9. Student list: "handed in", no score yet, nothing in history/review|%s|%s', j->>'state'='submitted' and j->'best'='null'::jsonb
     and jsonb_array_length(pt_tq_my_attempts(asg)->'attempts')=0 and not exists(select 1 from jsonb_array_elements(pt_tq_review()) e where (e->>'assign')::bigint=asg), j->>'state');
  -- b starts, saves, then runs out of time
  perform set_config('request.jwt.claim.sub',b::text,true);
  perform pt_tq_test_start(asg); perform pt_tq_test_save(asg,'[0,"sind",""]'::jsonb);
  update tutor_quiz_attempts set started_at=now()-interval '40 minutes' where assign_id=asg and user_id=b;
  begin perform pt_tq_test_save(asg,'[1,"haben","late"]'::jsonb); msg:='ok'; exception when others then msg:=sqlerrm; end;
  res:=res||format('10. After the time limit (+2 min grace) nothing more is saved|%s|%s', (select answers->>0 from tutor_quiz_attempts where assign_id=asg and user_id=b)='0', (select answers from tutor_quiz_attempts where assign_id=asg and user_id=b));
  perform set_config('request.jwt.claim.sub',t::text,true);
  j:=pt_tq_grade_list(asg);
  res:=res||format('11. Time''s up = handed in automatically with what was saved|%s|%s', (select status from tutor_quiz_attempts where assign_id=asg and user_id=b)='submitted' and jsonb_array_length(j->'attempts')=2, (select status from tutor_quiz_attempts where assign_id=asg and user_id=b));
  select (e->>'id')::bigint into att from jsonb_array_elements(j->'attempts') e where (e->'answers'->>2) like 'Am Samstag%';
  res:=res||format('12. Tutor sees auto points + the written answer waiting to be graded|%s|%s', (select score=3 and total=8 and (details->2->>'pending')::boolean from tutor_quiz_attempts where id=att), (select score||'/'||total from tutor_quiz_attempts where id=att));
  j:=pt_tq_grade(att,'{"2":4,"0":0,"9":5}'::jsonb,'Sehr gut! Watch word order.');
  res:=res||format('13. Grading: only written questions take points (3 + 4 = 7/8)|%s|%s', (j->>'score')::int=7 and (j->>'total')::int=8, j);
  perform set_config('request.jwt.claim.sub',a::text,true);
  begin perform pt_tq_grade(att,'{"2":5}'::jsonb,null); msg:='graded'; exception when others then msg:=sqlerrm; end;
  res:=res||format('14. Students can''t grade|%s|%s', msg like '%not_found%', msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  msg:=pt_tq_release(asg)::text;
  res:=res||format('15. Release results: students get a bell|%s|%s', msg='2' and (select count(*) from notifications where kind='test_result' and user_id in (a,b))=2, msg||' released, bells: '||(select count(*) from notifications where kind='test_result' and user_id in (a,b)));
  perform set_config('request.jwt.claim.sub',a::text,true);
  j:=(select e from jsonb_array_elements(pt_my_quizzes()) e where (e->>'id')::bigint=asg);
  res:=res||format('16. After release: score, answers, model answer, feedback|%s|%s', (j->>'best')::int=87 and pt_tq_my_attempts(asg)->'attempts'->0->>'feedback'='Sehr gut! Watch word order.'
     and pt_tq_my_attempts(asg)->'questions'->2->>'model' is not null, j->>'best');
  perform set_config('request.jwt.claim.sub',x::text,true);
  begin perform pt_tq_test_start(asg); msg:='started'; exception when others then msg:=sqlerrm; end;
  res:=res||format('17. Outsiders can''t start it|%s|%s', msg like '%not_found%', msg);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "📋 Tests", got as "what happened" from qa_results order by n;
