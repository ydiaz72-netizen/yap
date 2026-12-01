-- PonteTalk: checks for sql/lesson_hands.sql. Run in Supabase → SQL Editor after lesson_board.sql + lesson_hands.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); act uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; n int; bid bigint; h1 bigint; h2 bigint; j jsonb;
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

  perform set_config('request.jwt.claim.sub',x::text,true);
  begin perform pt_hand_raise(bid,'hi?'); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('1. Only people in the lesson can raise a hand|%s|%s', msg like '%board_closed%', msg);
  perform set_config('request.jwt.claim.sub',a::text,true);
  h1:=pt_hand_raise(bid,'Why is it "dem Bus" and not "der Bus"?');
  h2:=pt_hand_raise(bid,'lol');
  perform pt_hand_raise(bid,'third');
  begin perform pt_hand_raise(bid,'fourth'); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('2. Max 3 waiting questions per person|%s|%s', msg like '%hand_wait%', msg);
  res:=res||format('3. Not on the board before approval|%s|%s', jsonb_array_length(pt_board_get(bid)->'blocks')=0, jsonb_array_length(pt_board_get(bid)->'blocks'));
  select count(*) into n from pt_hand_queue(bid);
  res:=res||format('4. Students can''t see the tutor''s queue|%s|%s', n=0, n);
  begin perform pt_hand_decide(h1,true); msg:='decided'; exception when others then msg:=sqlerrm; end;
  res:=res||format('5. Students can''t approve their own question|%s|%s', msg like '%not_found%', msg);

  perform set_config('request.jwt.claim.sub',t::text,true);
  select count(*) into n from pt_hand_queue(bid);
  res:=res||format('6. Tutor sees the waiting questions with names|%s|%s', n=3 and (select q->>'name' from pt_hand_queue(bid) q limit 1) is not null, n);
  perform pt_hand_decide(h1,true); perform pt_hand_decide(h2,false);
  j:=pt_board_get(bid)->'blocks'->0;
  res:=res||format('7. Approved question is on the board with the name|%s|%s', j->>'kind'='question' and j->>'who' like 'QA %', (j->>'who')||': '||(j->'data'->>'text'));
  res:=res||format('8. Dismissed question is not on the board|%s|%s', jsonb_array_length(pt_board_get(bid)->'blocks')=1, jsonb_array_length(pt_board_get(bid)->'blocks'));
  perform pt_board_block_save(bid,(j->>'id')::bigint,'question','{"text":"Why is it \"dem Bus\"?","answer":"mit + Dativ → dem"}');
  res:=res||format('9. Tutor can answer the question|%s|%s', pt_board_get(bid)->'blocks'->0->'data'->>'answer'='mit + Dativ → dem', pt_board_get(bid)->'blocks'->0->'data'->>'answer');
  perform set_config('request.jwt.claim.sub',a::text,true);
  select string_agg(m->>'status',',' order by (m->>'id')::bigint) into msg from pt_hand_mine(bid) m;
  res:=res||format('10. Student sees what happened to each question|%s|%s', msg='approved,dismissed,pending', msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_board_publish(bid);
  perform set_config('request.jwt.claim.sub',a::text,true);
  begin perform pt_hand_raise(bid,'after'); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('11. No new questions after Finish|%s|%s', msg like '%board_closed%', msg);
  select (nb->'blocks'->0->>'who') into msg from pt_my_notebook() nb limit 1;
  res:=res||format('12. The question (with name) is in the Notebook|%s|%s', msg like 'QA %', msg);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "Lesson Board · Raise hand", got as "what happened" from qa_results order by n;
