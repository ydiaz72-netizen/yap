-- PonteTalk: checks for sql/tutor_quiz.sql. Run in Supabase → SQL Editor after tutor_quiz.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); t2 uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); c uuid:=gen_random_uuid();
  d uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); res text[]:='{}'; msg text; gid bigint; lc bigint; qid bigint; asg bigint; asg2 bigint; j jsonb; Q jsonb;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,t2,a,b,c,d,x]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,t2,a,b,c,d,x]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id in (t,t2);
  insert into tutor_groups(tutor,name) values (t,'QA Tuesday B1') returning id into gid;
  insert into tutor_students(tutor,student,status,started_by,consent_at,group_id) values (t,a,'active','tutor',now(),gid),(t,b,'active','tutor',now(),gid),(t,d,'pending','tutor',null,gid);
  insert into tutor_students(tutor,student,status,started_by,consent_at) values (t,c,'active','tutor',now()) returning id into lc;
  Q:='[{"t":"mc","q":"Ich ___ müde.","o":["bin","bist","ist"],"a":0,"why":"ich → bin"},
       {"t":"tf","q":"„Hund“ is a masculine noun.","a":true},
       {"t":"gap","q":"Wir ___ ins Kino gegangen.","a":["sind"]},
       {"t":"gap","q":"Das Essen ist ___ (beautiful).","a":["schön"]},
       {"t":"mc","q":"bad","o":["only one"],"a":0}]'::jsonb;
  perform set_config('request.jwt.claim.sub',a::text,true);
  begin perform pt_tq_save(null,'Hack','de',null,null,Q); msg:='saved'; exception when others then msg:=sqlerrm; end;
  res:=res||format('1. Students can''t create quizzes|%s|%s', msg like '%tutor_off%', msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  begin perform pt_tq_save(null,'Perfekt quiz','de','B1','Perfekt',Q); msg:='saved'; exception when others then msg:=sqlerrm; end;
  res:=res||format('2. A broken question (multiple choice with 1 option) is refused|%s|%s', msg like '%quiz_mc%', msg);
  qid:=pt_tq_save(null,'Perfekt quiz','de','B1','Perfekt',Q #- '{4}');
  res:=res||format('3. Tutor saves a quiz to her bank|%s|%s', jsonb_array_length(pt_tq_mine())=1 and (pt_tq_mine()->0->>'n')::int=4, pt_tq_mine()->0->>'n');
  asg:=pt_tq_assign(qid,gid,null,now()+interval '3 days');
  asg2:=pt_tq_assign(qid,null,lc,null);
  res:=res||format('4. Assign to a group + one student: only active students get a bell|%s|%s',
     (select count(*) from notifications where kind='quiz_new' and user_id in (a,b,c))=3 and not exists(select 1 from notifications where kind='quiz_new' and user_id=d), (select count(*) from notifications where kind='quiz_new'));
  perform set_config('request.jwt.claim.sub',t2::text,true);
  begin perform pt_tq_assign(qid,gid,null,null); msg:='assigned'; exception when others then msg:=sqlerrm; end;
  res:=res||format('5. Other tutors can''t use her quiz or groups|%s|%s', msg like '%not_found%', msg);
  perform set_config('request.jwt.claim.sub',a::text,true);
  j:=pt_tq_take(asg);
  res:=res||format('6. Students never get the answers before submitting|%s|%s', not (j::text like '%"a"%' or j::text like '%why%') and jsonb_array_length(j->'questions')=4, left(j->>'questions',80));
  j:=pt_tq_submit(asg,'[1,true,"  Sind!","schon"]'::jsonb,95);
  res:=res||format('7. Server scoring: capitals/spaces/punctuation OK, missing umlaut counts but is flagged|%s|%s',
     (j->>'score')::int=3 and (j->'details'->3->>'near')::boolean and not (j->'details'->0->>'ok')::boolean, j->>'score'||' near='||(j->'details'->3->>'near'));
  res:=res||format('8. After submitting: right answers + explanations come back|%s|%s', j->'questions'->0->>'why'='ich → bin', j->'questions'->0->>'why');
  perform pt_tq_submit(asg,'[0,true,"sind","schön"]'::jsonb,60); perform pt_tq_submit(asg,'[2,false,"x","y"]'::jsonb,30);
  j:=pt_my_quizzes();
  res:=res||format('9. Retakes: all attempts kept, BEST score counts|%s|%s', (select (e->>'best')::int=100 and (e->>'tries')::int=3 from jsonb_array_elements(j) e where (e->>'id')::bigint=asg), j);
  res:=res||format('10. History: student sees every attempt|%s|%s', jsonb_array_length(pt_tq_my_attempts(asg)->'attempts')=3, jsonb_array_length(pt_tq_my_attempts(asg)->'attempts'));
  res:=res||format('11. To review = questions missed on the latest attempt|%s|%s', jsonb_array_length(pt_tq_review())=4, jsonb_array_length(pt_tq_review()));
  begin perform pt_tq_take(asg2); msg:='opened'; exception when others then msg:=sqlerrm; end;
  res:=res||format('12. A student can''t open someone else''s quiz|%s|%s', msg like '%not_found%', msg);
  perform set_config('request.jwt.claim.sub',d::text,true);
  res:=res||format('13. Students who haven''t agreed yet see nothing|%s|%s', jsonb_array_length(pt_my_quizzes())=0, jsonb_array_length(pt_my_quizzes()));
  perform set_config('request.jwt.claim.sub',x::text,true);
  begin perform pt_tq_submit(asg,'[0]'::jsonb,1); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('14. Outsiders can''t take it|%s|%s', msg like '%not_found%', msg);
  perform set_config('request.jwt.claim.sub',b::text,true);
  perform pt_tq_submit(asg,'[0,false,"sind","schön"]'::jsonb,70);
  perform set_config('request.jwt.claim.sub',t::text,true);
  j:=pt_tq_results(asg);
  res:=res||format('15. Tutor results: best per student, who hasn''t done it, most-missed question|%s|%s',
     jsonb_array_length(j->'students')=2 and (j->'students'->0->>'best')::int=100 and (j->'missed'->1)::int=100 and (j->'missed'->2)::int=50, j->'missed');
  res:=res||format('16. Tutor sees the student''s quiz history|%s|%s', (select (e->>'best')::int from jsonb_array_elements(pt_tq_student((select id from tutor_students where student=a))) e)=100, 'ok');
  perform pt_tq_save(qid,'Perfekt quiz v2','de','B1','Perfekt','[{"t":"tf","q":"new","a":false}]'::jsonb);
  perform set_config('request.jwt.claim.sub',a::text,true);
  res:=res||format('17. Editing the quiz later never changes old results|%s|%s', jsonb_array_length(pt_tq_take(asg)->'questions')=4 and pt_tq_take(asg)->>'title'='Perfekt quiz', pt_tq_take(asg)->>'title');
  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_tq_unassign(asg);
  perform set_config('request.jwt.claim.sub',a::text,true);
  res:=res||format('18. Removed assignments disappear for students|%s|%s', not exists(select 1 from jsonb_array_elements(pt_my_quizzes()) e where (e->>'id')::bigint=asg), 'ok');
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "📝 Quiz bank", got as "what happened" from qa_results order by n;
