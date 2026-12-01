-- PonteTalk: checks for sql/tutor_groups.sql. Run in Supabase → SQL Editor after all tutor_*.sql files. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); s uuid:=gen_random_uuid(); u uuid:=gen_random_uuid(); t2 uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; n int; ls bigint; lu bigint; g1 bigint; g2 bigint;
begin
 begin
  insert into auth.users(id,email,created_at) select x,'qa-'||left(x::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,s,u,t2]) x;
  insert into profiles(id,display_name,adult_confirmed_at) select x,'QA '||left(x::text,4),now() from unnest(array[t,s,u,t2]) x
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id in (t,t2);
  insert into tutor_students(tutor,student,status,started_by,consent_at,answered_at) values (t,s,'active','tutor',now(),now()) returning id into ls;
  insert into tutor_students(tutor,student,status,started_by,consent_at,answered_at) values (t,u,'active','tutor',now(),now()) returning id into lu;

  perform set_config('request.jwt.claim.sub',t::text,true);
  g1:=pt_tutor_group_save(null,'Tuesday B1','B1','de','Tue 18:00');
  g2:=pt_tutor_group_save(null,'Morning A2','A2','es',null);
  select count(*) into n from pt_tutor_groups();
  res:=res||format('1. Tutor creates groups with level, language and time|%s|%s groups', n=2, n);
  begin perform pt_tutor_group_save(null,'Tuesday B1','B1','de',null); msg:='saved'; exception when others then msg:=sqlerrm; end;
  res:=res||format('2. No two groups with the same name|%s|%s', msg like '%group_exists%', msg);
  begin perform pt_tutor_group_save(null,'x','Z9','de',null); msg:='saved'; exception when others then msg:=sqlerrm; end;
  res:=res||format('3. Unknown level refused|%s|%s', msg<>'saved', left(msg,40));
  perform pt_tutor_set_group(ls,g1); perform pt_tutor_set_group(lu,g1);
  select x->>'students' into msg from pt_tutor_groups() x where (x->>'id')::bigint=g1;
  res:=res||format('4. Students put in a group from the list|%s|%s students', msg='2', msg);
  select group_label into msg from tutor_students where id=ls;
  res:=res||format('5. Group name kept on the student (board, practice, announcements)|%s|%s', msg='Tuesday B1', msg);
  perform pt_tutor_post('Tuesday B1','Hi class!');
  perform pt_tutor_group_save(g1,'Tuesday B1 German','B1','de','Tue 18:30');
  select group_label into msg from tutor_students where id=ls;
  res:=res||format('6. Renaming updates the students|%s|%s', msg='Tuesday B1 German', msg);
  perform set_config('request.jwt.claim.sub',s::text,true);
  select count(*) into n from pt_my_posts();
  res:=res||format('7. Renaming keeps the group''s announcements visible|%s|%s', n=1, n);

  perform set_config('request.jwt.claim.sub',t2::text,true);
  begin perform pt_tutor_set_group(ls,g1); msg:='ok'; exception when others then msg:=sqlerrm; end;
  res:=res||format('8. Another tutor can''t use my group|%s|%s', msg like '%not_found%', msg);
  select count(*) into n from pt_tutor_groups();
  res:=res||format('9. Another tutor doesn''t see my groups|%s|%s', n=0, n);
  perform pt_tutor_group_delete(g1);
  select count(*) into n from tutor_groups where id=g1;
  res:=res||format('10. Another tutor can''t delete my group|%s|%s', n=1, n);

  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_tutor_set_group(lu,null);
  select coalesce(group_label,'none') into msg from tutor_students where id=lu;
  res:=res||format('11. Back to 1-to-1 (no group)|%s|%s', msg='none', msg);
  perform pt_tutor_group_delete(g1);
  select coalesce(group_label,'none') into msg from tutor_students where id=ls;
  res:=res||format('12. Deleting a group keeps the students (no group)|%s|%s', msg='none', msg);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "Tutor Studio · Groups", got as "what happened" from qa_results order by n;
