-- PonteTalk: checks for sql/lesson_prep.sql. Run in Supabase → SQL Editor after lesson_prep.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); act uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; bid bigint; st text;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,a,x]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,a,x]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id=t;
  insert into activities(id,host_id,title,language_a,starts_at,duration_min,seats,host_time_zone) values (act,t,'QA class','de',now(),60,6,'Europe/Berlin');
  insert into participants(activity_id,user_id,status) values (act,a,'joined');
  perform set_config('request.jwt.claim.sub',t::text,true);
  bid:=pt_board_create(null,'de',act,null,null,true);
  perform pt_board_pad(bid,'Prep notes');
  res:=res||format('1. New board starts in prep, the tutor can work on it|%s|%s', (pt_board_get(bid)->>'status')='prep' and pt_board_pad_get(bid)='Prep notes', pt_board_get(bid)->>'status');
  perform set_config('request.jwt.claim.sub',a::text,true);
  res:=res||format('2. In prep, students can''t open it (not even with the link)|%s|%s', pt_board_get(bid) is null and pt_board_pad_get(bid) is null and pt_board_for_session(act) is null, coalesce(pt_board_get(bid)::text,'null'));
  res:=res||format('3. In prep: no bell, no "Live now"|%s|%s', not exists(select 1 from notifications where user_id=a and kind='board_live') and jsonb_array_length(pt_my_live_boards())=0, 'ok');
  begin perform pt_board_live(bid,true); msg:='live'; exception when others then msg:=sqlerrm; end;
  res:=res||format('4. Students can''t make it live|%s|%s', msg like '%not_found%', msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  st:=pt_board_live(bid,true);
  perform set_config('request.jwt.claim.sub',a::text,true);
  res:=res||format('5. Go live: students see it, get the bell and "Live now"|%s|%s', st='live' and pt_board_get(bid) is not null and jsonb_array_length(pt_my_live_boards())=1
     and (select count(*) from notifications where user_id=a and kind='board_live')=1, st);
  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_write_start(bid,'Schreib einen Satz',2,false);
  begin perform pt_board_live(bid,false); msg:='prep'; exception when others then msg:=sqlerrm; end;
  res:=res||format('6. Can''t go back to prep while a write-along runs|%s|%s', msg like '%board_busy%', msg);
  update lesson_writes set closes_at=now()-interval '1 second' where board_id=bid;
  st:=pt_board_live(bid,false);
  perform set_config('request.jwt.claim.sub',a::text,true);
  res:=res||format('7. Back to prep hides it again|%s|%s', st='prep' and pt_board_get(bid) is null and jsonb_array_length(pt_my_live_boards())=0, st);
  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_board_live(bid,true);
  res:=res||format('8. Live again: no second bell|%s|%s', (select count(*) from notifications where user_id=a and kind='board_live')=1, (select count(*) from notifications where user_id=a and kind='board_live'));
  perform pt_board_publish(bid);
  begin perform pt_board_live(bid,false); msg:='prep'; exception when others then msg:=sqlerrm; end;
  res:=res||format('9. Finished boards stay finished|%s|%s', msg like '%board_closed%', msg);
  perform set_config('request.jwt.claim.sub',x::text,true);
  begin perform pt_board_live(bid,true); msg:='live'; exception when others then msg:=sqlerrm; end;
  res:=res||format('10. Outsiders can''t touch it|%s|%s', msg like '%not_found%', msg);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "📒 Prep mode", got as "what happened" from qa_results order by n;
