-- PonteTalk: checks for sql/lesson_live.sql. Run in Supabase → SQL Editor after lesson_live.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); g uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); act uuid:=gen_random_uuid();
  res text[]:='{}'; b1 bigint; b2 bigint; gid bigint;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,a,g,x]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,a,g,x]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id=t;
  insert into activities(id,host_id,title,language_a,starts_at,duration_min,seats,host_time_zone) values (act,t,'QA class','de',now(),60,6,'Europe/Berlin');
  insert into participants(activity_id,user_id,status) values (act,a,'joined');
  insert into tutor_groups(tutor,name) values (t,'QA Tuesday') returning id into gid;
  insert into tutor_students(tutor,student,status,started_by,consent_at,group_id) values (t,g,'active','tutor',now(),gid);
  perform set_config('request.jwt.claim.sub',t::text,true);
  b1:=pt_board_create(null,'de',act,null,null);
  b2:=pt_board_create('QA group lesson','de',null,null,gid);
  perform set_config('request.jwt.claim.sub',a::text,true);
  res:=res||format('1. Session people see the live board|%s|%s', (pt_my_live_boards()->0->>'id')::bigint=b1 and jsonb_array_length(pt_my_live_boards())=1, pt_my_live_boards());
  perform set_config('request.jwt.claim.sub',g::text,true);
  res:=res||format('2. Group students see their group''s live board|%s|%s', (pt_my_live_boards()->0->>'id')::bigint=b2 and jsonb_array_length(pt_my_live_boards())=1, pt_my_live_boards()->0->>'title');
  perform set_config('request.jwt.claim.sub',x::text,true);
  res:=res||format('3. Outsiders see nothing|%s|%s', jsonb_array_length(pt_my_live_boards())=0, jsonb_array_length(pt_my_live_boards()));
  perform set_config('request.jwt.claim.sub',t::text,true);
  res:=res||format('4. The tutor doesn''t get her own board as "Live now"|%s|%s', jsonb_array_length(pt_my_live_boards())=0, jsonb_array_length(pt_my_live_boards()));
  perform pt_board_publish(b2);
  update lesson_boards set created_at=now()-interval '13 hours', updated_at=now()-interval '13 hours' where id=b1;
  begin execute format('update lesson_boards set live_at = now() - interval ''13 hours'' where id = %s', b1); exception when undefined_column then null; end;
  perform set_config('request.jwt.claim.sub',g::text,true);
  res:=res||format('5. Gone after Finish|%s|%s', jsonb_array_length(pt_my_live_boards())=0, jsonb_array_length(pt_my_live_boards()));
  perform set_config('request.jwt.claim.sub',a::text,true);
  res:=res||format('6. Forgotten boards (12 h quiet) stop showing|%s|%s', jsonb_array_length(pt_my_live_boards())=0, jsonb_array_length(pt_my_live_boards()));
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "📒 Live now", got as "what happened" from qa_results order by n;
