-- PonteTalk: checks for sql/tutor_board.sql. Run in Supabase → SQL Editor after tutor_connect.sql + tutor_board.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); s uuid:=gen_random_uuid(); p uuid:=gen_random_uuid(); t2 uuid:=gen_random_uuid(); act uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; n int; lid bigint; j jsonb;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,s,p,t2]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,s,p,t2]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id in (t,t2);
  -- s is an active student who agreed; p was only invited (pending)
  insert into tutor_students(tutor,student,status,started_by,consent_at,answered_at) values (t,s,'active','tutor',now(),now()) returning id into lid;
  insert into tutor_students(tutor,student,status,started_by) values (t,p,'pending','tutor');
  -- practice: s, 2 days, German + Spanish; p also practises
  insert into learn_log(user_id,at,lang,game,skill,ok,item,wrong,right_a,secs) values
    (s,now()-interval '1 hour','de','sb','sb:time',false,'Heute gehe ich','Heute ich gehe','Heute gehe ich',30),
    (s,now()-interval '2 hours','de','sb','sb:time',true,'Morgen fahre ich',null,null,30),
    (s,now()-interval '2 days','de','sb','sb:dat',true,'mit dem Bus',null,null,30),
    (s,now()-interval '2 days','es','conj','conj',false,'hablar','hablo','habla',30),
    (s,now()-interval '10 days','de','sb','sb:dat',false,'old','x','y',30),
    (p,now()-interval '1 hour','de','sb','sb:time',true,'x',null,null,30);

  perform set_config('request.jwt.claim.sub',t::text,true);
  select count(*) into n from pt_tutor_board('Europe/Berlin',null);
  res:=res||format('1. Only active students who agreed show (not the pending one)|%s|%s students', n=1, n);
  select b into j from pt_tutor_board('Europe/Berlin',null) b limit 1;
  res:=res||format('2. Last 7 days only: 4 answers, 2 right|%s|%s answers, %s right', (j->>'n')::int=4 and (j->>'ok')::int=2, j->>'n', j->>'ok');
  res:=res||format('3. Practice days counted|%s|%s', jsonb_array_length(j->'days')=2, j->'days');
  res:=res||format('3b. Answers per day for the chart (14 days)|%s|%s', (select sum(v::int) from jsonb_each_text(j->'perday') x(k,v))=5, j->'perday');
  res:=res||format('3c. Last week''s totals for comparison|%s|%s', (j->'prev'->>'n')::int=1 and (j->'prev'->>'ok')::int=0, j->'prev');
  res:=res||format('4. Results by grammar topic|%s|%s topics', jsonb_array_length(j->'skills')=3, jsonb_array_length(j->'skills'));
  res:=res||format('5. Latest mistakes with the right answer|%s|%s', jsonb_array_length(j->'mist')=2 and j->'mist'->0->>'w'='Heute ich gehe', j->'mist'->0);
  res:=res||format('6. No chats, notes or partners in the data|%s|%s', not (j ? 'messages' or j ? 'notes' or j ? 'partners'), (select string_agg(k,',') from jsonb_object_keys(j) k));
  select b into j from pt_tutor_board('Europe/Berlin','es') b limit 1;
  res:=res||format('7. Language filter (Spanish only)|%s|%s answers', (j->>'n')::int=1, j->>'n');
  select b into j from pt_tutor_board('Europe/Berlin','de,es') b limit 1;
  res:=res||format('7b. Several languages (German + Spanish)|%s|%s answers', (j->>'n')::int=4, j->>'n');
  select b into j from pt_tutor_board('Europe/Berlin','en') b limit 1;
  res:=res||format('7c. A language they don''t practise shows 0|%s|%s answers', (j->>'n')::int=0, j->>'n');
  select b into j from pt_tutor_board('Europe/Berlin',' es , de ') b limit 1;
  res:=res||format('7d. Spaces in the list are fine|%s|%s answers', (j->>'n')::int=4 and (j->>'last_at') is not null, j->>'n');
  perform pt_tutor_label(lid,'  Tuesday B1  ');
  select group_label into msg from tutor_students where id=lid;
  res:=res||format('8. Group label saved (trimmed)|%s|%s', msg='Tuesday B1', msg);

  perform set_config('request.jwt.claim.sub',t2::text,true);
  select count(*) into n from pt_tutor_board('Europe/Berlin',null);
  res:=res||format('9. Another tutor sees nothing|%s|%s', n=0, n);
  perform pt_tutor_label(lid,'hacked');
  select group_label into msg from tutor_students where id=lid;
  res:=res||format('10. Another tutor can''t change the label|%s|%s', msg='Tuesday B1', msg);

  perform set_config('request.jwt.claim.sub',s::text,true);
  begin perform pt_tutor_board('Europe/Berlin',null); msg:='listed'; exception when others then msg:=sqlerrm; end;
  res:=res||format('11. A student can''t open a board|%s|%s', msg like '%tutor_off%', msg);
  perform pt_tutor_end(lid);
  perform set_config('request.jwt.claim.sub',t::text,true);
  select count(*) into n from pt_tutor_board('Europe/Berlin',null);
  res:=res||format('12. When the student leaves, their data disappears|%s|%s', n=0, n);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "Tutor Studio · Teacher Board", got as "what happened" from qa_results order by n;
