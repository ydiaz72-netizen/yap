-- PonteTalk: checks for sql/tutor_engage.sql. Run in Supabase → SQL Editor after all tutor_*.sql files. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); p uuid:=gen_random_uuid(); t2 uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; n int; la bigint; lb bigint; lp bigint; pid bigint; j jsonb;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,a,b,p,t2]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,a,b,p,t2]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id in (t,t2);
  insert into tutor_students(tutor,student,status,started_by,consent_at,answered_at,group_label) values (t,a,'active','tutor',now(),now(),'Tuesday B1') returning id into la;
  insert into tutor_students(tutor,student,status,started_by,consent_at,answered_at) values (t,b,'active','student',now(),now()) returning id into lb;
  insert into tutor_students(tutor,student,status,started_by) values (t,p,'pending','tutor') returning id into lp;

  perform set_config('request.jwt.claim.sub',t::text,true);
  j:=pt_tutor_nudge(array[la,lp]);
  res:=res||format('1. Nudge reaches the active student, not the pending one|%s|%s', (j->>'sent')::int=1, j);
  select count(*) into n from notifications where user_id=a and kind='tutor_nudge';
  res:=res||format('2. The student gets a bell|%s|%s bell', n=1, n);
  j:=pt_tutor_nudge(array[la]);
  res:=res||format('3. Only once a week per student|%s|%s', (j->>'sent')::int=0, j);
  j:=pt_tutor_engage();
  res:=res||format('4. The tutor sees when they nudged|%s|%s', j->'nudged' ? la::text, j->'nudged');

  n:=pt_tutor_post('Tuesday B1','No class next Tuesday. Practise Sentence Builder instead! 🙂');
  res:=res||format('5. Group announcement reaches only that group|%s|%s students', n=1, n);
  n:=pt_tutor_post(null,'Happy holidays!');
  res:=res||format('6. Announcement to all students|%s|%s students', n=2, n);
  begin perform pt_tutor_post(null,'   '); msg:='posted'; exception when others then msg:=sqlerrm; end;
  res:=res||format('7. Empty message is refused|%s|%s', msg like '%post_empty%', msg);

  perform set_config('request.jwt.claim.sub',a::text,true);
  select count(*) into n from pt_my_posts();
  res:=res||format('8. Group student sees both announcements|%s|%s', n=2, n);
  perform set_config('request.jwt.claim.sub',b::text,true);
  select count(*) into n from pt_my_posts();
  res:=res||format('9. Student outside the group sees only the one for all|%s|%s', n=1, n);
  perform set_config('request.jwt.claim.sub',p::text,true);
  select count(*) into n from pt_my_posts();
  res:=res||format('10. Pending (not agreed) sees nothing|%s|%s', n=0, n);

  perform set_config('request.jwt.claim.sub',t2::text,true);
  select max(id) into pid from tutor_posts where tutor=t;
  perform pt_tutor_post_delete(pid);
  select deleted_at is null into msg from tutor_posts where id=pid;
  res:=res||format('11. Another tutor can''t delete my announcement|%s|%s', msg='true', msg);
  j:=pt_tutor_nudge(array[la,lb]);
  res:=res||format('12. Another tutor can''t nudge my students|%s|%s', (j->>'sent')::int=0, j);

  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_tutor_post_delete(pid);
  perform set_config('request.jwt.claim.sub',b::text,true);
  select count(*) into n from pt_my_posts();
  res:=res||format('13. Deleted announcement disappears|%s|%s', n=0, n);
  perform set_config('request.jwt.claim.sub',a::text,true);
  perform pt_tutor_end(la);
  select count(*) into n from pt_my_posts();
  res:=res||format('14. After leaving, no more announcements|%s|%s', n=0, n);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "Tutor Studio · Engage", got as "what happened" from qa_results order by n;
