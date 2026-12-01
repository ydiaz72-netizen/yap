-- PonteTalk: checks for sql/lesson_quiz.sql. Run in Supabase → SQL Editor after lesson_quiz.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); act uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; bid bigint; qid bigint; lq bigint; j jsonb;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,a,b,x]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,a,b,x]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id=t;
  insert into activities(id,host_id,title,language_a,starts_at,duration_min,seats,host_time_zone) values (act,t,'QA class','de',now(),60,6,'Europe/Berlin');
  insert into participants(activity_id,user_id,status) values (act,a,'joined'),(act,b,'joined');
  perform set_config('request.jwt.claim.sub',t::text,true);
  bid:=pt_board_create(null,'de',act,null,null);
  qid:=pt_tq_save(null,'Live Perfekt','de','B1',null,'[{"t":"mc","q":"Ich ___ gegangen.","o":["habe","bin"],"a":1},{"t":"tf","q":"fahren + sein","a":true}]'::jsonb);
  perform set_config('request.jwt.claim.sub',a::text,true);
  begin perform pt_tq_live_start(bid,qid,0); msg:='started'; exception when others then msg:=sqlerrm; end;
  res:=res||format('1. Students can''t start a live quiz|%s|%s', msg like '%not_found%', msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  lq:=pt_tq_live_start(bid,qid,30);
  begin perform pt_tq_live_start(bid,qid,0); msg:='started'; exception when others then msg:=sqlerrm; end;
  res:=res||format('2. One live quiz at a time (timer max 10 min)|%s|%s', msg like '%quiz_open%' and (select closes_at - created_at <= interval '10 minutes 1 second' from tutor_quiz_assign where id=lq), msg);
  perform set_config('request.jwt.claim.sub',a::text,true);
  j:=pt_tq_take(lq);
  res:=res||format('3. People in the lesson open it, without answers|%s|%s', jsonb_array_length(j->'questions')=2 and not (j::text like '%"a"%'), 'ok');
  j:=pt_tq_submit(lq,'[1,true]'::jsonb,20);
  res:=res||format('4. While open, submitting shows no score or answers|%s|%s', j->>'sent'='true' and not (j ? 'score') and not (j ? 'questions'), j);
  begin perform pt_tq_submit(lq,'[1,true]'::jsonb,20); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('5. One answer per person while live|%s|%s', msg like '%quiz_done%', msg);
  res:=res||format('6. No peeking at answers in history or review while live|%s|%s', jsonb_array_length(pt_tq_my_attempts(lq)->'attempts')=0 and not exists(select 1 from jsonb_array_elements(pt_tq_review()) e where (e->>'assign')::bigint=lq), 'ok');
  perform set_config('request.jwt.claim.sub',b::text,true);
  perform pt_tq_submit(lq,'[0,true]'::jsonb,25);
  j:=pt_tq_live_list(bid)->0;
  res:=res||format('7. Board shows "2 of 2 answered", no results yet|%s|%s', (j->>'answered')::int=2 and (j->>'people')::int=2 and j->'results'='null'::jsonb, (j->>'answered')||'/'||(j->>'people'));
  perform set_config('request.jwt.claim.sub',x::text,true);
  begin perform pt_tq_submit(lq,'[1,true]'::jsonb,1); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('8. Outsiders can''t answer|%s|%s', msg like '%not_found%' and jsonb_array_length(pt_tq_live_list(bid))=0, msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_tq_live_close(lq);
  j:=pt_tq_live_list(bid)->0->'results';
  res:=res||format('9. Show results: class average, %% right per question, perfect scores|%s|%s', (j->>'avg')::int=75 and (j->'right'->>0)::int=50 and (j->'right'->>1)::int=100 and (j->>'perfect')::int=1, j->'right');
  res:=res||format('10. Only the tutor gets the names list|%s|%s', jsonb_array_length(j->'students')=2, jsonb_array_length(j->'students'));
  perform set_config('request.jwt.claim.sub',a::text,true);
  j:=pt_tq_live_list(bid)->0;
  res:=res||format('11. Students see their own score, not the names list|%s|%s', (j->'mine'->>'score')::int=2 and j->'results'->'students'='null'::jsonb, j->'mine');
  res:=res||format('12. Afterwards it''s in their quiz history and can be retried|%s|%s', exists(select 1 from jsonb_array_elements(pt_my_quizzes()) e where (e->>'id')::bigint=lq and (e->>'best')::int=100)
     and (pt_tq_submit(lq,'[0,false]'::jsonb,5)->>'score')::int=0, 'ok');
  j:=pt_tq_live_list(bid)->0->'results';
  res:=res||format('13. Practice retries don''t change the live results|%s|%s', (j->>'avg')::int=75, j->>'avg');
  perform set_config('request.jwt.claim.sub',t::text,true);
  j:=pt_tq_results(lq);
  res:=res||format('14. Tutor''s quiz results list the lesson''s people|%s|%s', jsonb_array_length(j->'students')=2, jsonb_array_length(j->'students'));
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "📝 Live quiz", got as "what happened" from qa_results order by n;
