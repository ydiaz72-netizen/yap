-- PonteTalk: checks for sql/lesson_sprint.sql. Run in Supabase → SQL Editor after lesson_sprint.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); d uuid:=gen_random_uuid();
  e uuid:=gen_random_uuid(); f uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); act uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; bid bigint; sid bigint; j jsonb; ta int; tm int;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,a,b,c,d,e,f,x]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA'||left(u::text,4)||' Last',now() from unnest(array[t,a,b,c,d,e,f,x]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id=t;
  insert into activities(id,host_id,title,language_a,starts_at,duration_min,seats,host_time_zone) values (act,t,'QA class','de',now(),60,10,'Europe/Berlin');
  insert into participants(activity_id,user_id,status) select act,u,'joined' from unnest(array[a,b,c,d]) u;
  perform set_config('request.jwt.claim.sub',t::text,true);
  bid:=pt_board_create(null,'de',act,null,null);
  perform set_config('request.jwt.claim.sub',a::text,true);
  begin perform pt_sprint_start(bid,'sb','de',5,2); msg:='started'; exception when others then msg:=sqlerrm; end;
  res:=res||format('1. Students can''t start a sprint|%s|%s', msg like '%not_found%', msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  sid:=pt_sprint_start(bid,'sb','de',30,2);
  res:=res||format('2. Everyone in the lesson is split into 2 even teams (max 10 min)|%s|%s',
     (select count(*) from lesson_sprint_members where sprint_id=sid and team=1)=2 and (select count(*) from lesson_sprint_members where sprint_id=sid and team=2)=2
     and (select closes_at-opened_at from lesson_sprints where id=sid)=interval '10 minutes',
     (select string_agg(team::text,',' order by team) from lesson_sprint_members where sprint_id=sid));
  begin perform pt_sprint_start(bid,'sb','de',5,2); msg:='started'; exception when others then msg:=sqlerrm; end;
  res:=res||format('3. Only one sprint at a time|%s|%s', msg like '%sprint_open%', msg);
  select team into ta from lesson_sprint_members where sprint_id=sid and user_id=a;
  insert into learn_log(user_id,at,lang,game,skill,ok) select a,now(),'de','sb','sb:time',true from generate_series(1,6);
  insert into learn_log(user_id,at,lang,game,skill,ok) select a,now(),'de','sb','sb:time',false from generate_series(1,3);
  insert into learn_log(user_id,at,lang,game,skill,ok) select a,now(),'de','conj','conj',true from generate_series(1,9);
  insert into learn_log(user_id,at,lang,game,skill,ok) select a,now()-interval '1 hour','de','sb','sb:time',true from generate_series(1,9);
  j:=pt_sprint_list(bid)->0->'score';
  res:=res||format('4. Team score = right answers in that game during the sprint ÷ team size|%s|%s',
     (select (s->>'ok')::int=6 and (s->>'avg')::numeric=3.0 from jsonb_array_elements(j) s where (s->>'team')::int=ta)
     and (select (s->>'ok')::int=0 from jsonb_array_elements(j) s where (s->>'team')::int<>ta), j);
  res:=res||format('5. Only first names shown, no individual scores|%s|%s', not (j::text like '%Last%') and not exists(select 1 from jsonb_array_elements(j) s where s ? 'players'), 'ok');
  perform set_config('request.jwt.claim.sub',a::text,true);
  res:=res||format('6. Student sees their team|%s|%s', (pt_sprint_list(bid)->0->>'my_team')::int=ta, pt_sprint_list(bid)->0->>'my_team');
  insert into participants(activity_id,user_id,status) values (act,e,'joined'),(act,f,'joined');
  perform set_config('request.jwt.claim.sub',e::text,true);
  tm:=pt_sprint_join(sid);
  res:=res||format('7. Latecomer joins the smallest team|%s|%s', tm=1 and pt_sprint_join(sid)=1, tm);
  perform set_config('request.jwt.claim.sub',x::text,true);
  begin perform pt_sprint_join(sid); msg:='joined'; exception when others then msg:=sqlerrm; end;
  res:=res||format('8. Outsiders can''t join or see it|%s|%s', msg like '%not_found%' and jsonb_array_length(pt_sprint_list(bid))=0, msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_sprint_stop(sid);
  perform set_config('request.jwt.claim.sub',f::text,true);
  begin perform pt_sprint_join(sid); msg:='joined'; exception when others then msg:=sqlerrm; end;
  res:=res||format('9. No joining after the end|%s|%s', msg like '%sprint_closed%' and not (pt_sprint_list(bid)->0->>'open')::boolean, msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_board_publish(bid);
  begin perform pt_sprint_start(bid,'sb','de',5,2); msg:='started'; exception when others then msg:=sqlerrm; end;
  res:=res||format('10. No new sprint after Finish|%s|%s', msg like '%board_closed%', msg);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "⚔️ Live team sprint", got as "what happened" from qa_results order by n;
