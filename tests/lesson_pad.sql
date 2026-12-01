-- PonteTalk: checks for sql/lesson_pad.sql. Run in Supabase → SQL Editor after lesson_pad.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); act uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; bid bigint;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,a,x]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,a,x]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id=t;
  insert into activities(id,host_id,title,language_a,starts_at,duration_min,seats,host_time_zone) values (act,t,'QA class','de',now(),60,6,'Europe/Berlin');
  insert into participants(activity_id,user_id,status) values (act,a,'joined');
  perform set_config('request.jwt.claim.sub',t::text,true);
  bid:=pt_board_create(null,'de',act,null,null);
  perform pt_board_pad(bid,'Heute: Perfekt mit haben und sein');
  perform set_config('request.jwt.claim.sub',a::text,true);
  res:=res||format('1. People in the lesson see the whiteboard live|%s|%s', pt_board_pad_get(bid)='Heute: Perfekt mit haben und sein', pt_board_pad_get(bid));
  begin perform pt_board_pad(bid,'hacked'); msg:='saved'; exception when others then msg:=sqlerrm; end;
  res:=res||format('2. Students can''t write on it|%s|%s', msg like '%not_found%', msg);
  perform set_config('request.jwt.claim.sub',x::text,true);
  res:=res||format('3. Outsiders see nothing|%s|%s', pt_board_pad_get(bid) is null, coalesce(pt_board_pad_get(bid),'null'));
  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_board_publish(bid);
  perform set_config('request.jwt.claim.sub',a::text,true);
  res:=res||format('4. After Finish it''s in the Notebook|%s|%s', pt_my_notebook_pads()->>bid::text='Heute: Perfekt mit haben und sein', pt_my_notebook_pads()->>bid::text);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "Lesson Board · Whiteboard", got as "what happened" from qa_results order by n;
