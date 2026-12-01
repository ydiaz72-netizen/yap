-- PonteTalk: checks for sql/lesson_board.sql. Run in Supabase → SQL Editor after lesson_board.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); b2 uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); act uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; n int; bid bigint; blk bigint; j jsonb;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,a,b2,x]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,a,b2,x]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id=t;
  insert into activities(id,host_id,title,language_a,starts_at,duration_min,seats,host_time_zone) values (act,t,'QA German café','de',now(),60,6,'Europe/Berlin');
  insert into participants(activity_id,user_id,status) values (act,a,'joined'),(act,b2,'joined');
  insert into my_words(user_id,lang,word,meaning) values (a,'de','Hund','dog');

  perform set_config('request.jwt.claim.sub',x::text,true);
  begin perform pt_board_create('x','de',act,null,null); msg:='made'; exception when others then msg:=sqlerrm; end;
  res:=res||format('1. Only the session host (a tutor) can open its board|%s|%s', msg like '%tutor_off%' or msg like '%board_who%', msg);

  perform set_config('request.jwt.claim.sub',t::text,true);
  bid:=pt_board_create(null,'de',act,null,null);
  res:=res||format('2. Board opened, title taken from the session|%s|%s', (pt_board_get(bid)->>'title')='QA German café', pt_board_get(bid)->>'title');
  res:=res||format('3. One board per session|%s|%s', pt_board_create('again','de',act,null,null)=bid, 'same id');
  perform pt_board_block_save(bid,null,'words','{"items":[{"w":"Hund","m":"dog"},{"w":"Katze","m":"cat","ex":"Die Katze schläft."},{"w":"","m":"empty"}]}');
  blk:=pt_board_block_save(bid,null,'correction','{"wrong":"Heute ich gehe","right":"Heute gehe ich","why":"Verb in slot 2","evil":"<script>"}');
  perform pt_board_block_save(bid,null,'grammar','{"title":"Verb in slot 2","body":"After a time word, the verb comes second."}');
  res:=res||format('4. Blocks added; unknown fields and empty words dropped|%s|%s', jsonb_array_length(pt_board_get(bid)->'blocks')=3 and not ((pt_board_get(bid)->'blocks'->1->'data') ? 'evil') and jsonb_array_length(pt_board_get(bid)->'blocks'->0->'data'->'items')=2, (pt_board_get(bid)->'blocks'->1->'data')::text);

  perform set_config('request.jwt.claim.sub',a::text,true);
  j:=pt_board_get(bid);
  res:=res||format('5. People in the session see the board live|%s|%s', j is not null and j->>'status'='live' and not (j->>'mine')::boolean, j->>'status');
  begin perform pt_board_block_save(bid,null,'note','{"text":"hacked"}'); msg:='saved'; exception when others then msg:=sqlerrm; end;
  res:=res||format('6. Students can''t add or change tutor blocks|%s|%s', msg like '%not_found%', msg);
  perform pt_board_block_delete(blk);
  res:=res||format('7. Students can''t delete blocks|%s|%s', jsonb_array_length(pt_board_get(bid)->'blocks')=3, jsonb_array_length(pt_board_get(bid)->'blocks'));
  perform set_config('request.jwt.claim.sub',x::text,true);
  res:=res||format('8. Someone not in the session sees nothing|%s|%s', pt_board_get(bid) is null, coalesce(pt_board_get(bid)::text,'null'));

  perform set_config('request.jwt.claim.sub',t::text,true);
  n:=pt_board_publish(bid);
  res:=res||format('9. Finish sends it to everyone in the session|%s|%s people', n=2, n);
  select count(*) into n from my_words where user_id=a and lang='de';
  res:=res||format('10. New words go to My words, no duplicates (had Hund already)|%s|%s words', n=2, n);
  select count(*) into n from my_words where user_id=b2;
  res:=res||format('11. Second student gets both words|%s|%s words', n=2, n);
  select count(*) into n from notifications where kind='board_new' and user_id in (a,b2);
  res:=res||format('12. Each gets a bell|%s|%s bells', n=2, n);

  perform set_config('request.jwt.claim.sub',a::text,true);
  select nb into j from pt_my_notebook() nb limit 1;
  res:=res||format('13. It''s in the student''s Notebook with all blocks|%s|%s', jsonb_array_length(j->'blocks')=3 and (j->>'words_added')::int=1, (j->>'words_added')||' new word');
  perform pt_notebook_star(bid,true);
  res:=res||format('14. Student can star a lesson|%s|%s', (select (nb->>'starred')::boolean from pt_my_notebook() nb limit 1), 'starred');
  -- someone who joins the session later doesn't get the published board
  perform set_config('request.jwt.claim.sub',t::text,true);
  insert into participants(activity_id,user_id,status) values (act,x,'joined');
  perform set_config('request.jwt.claim.sub',x::text,true);
  res:=res||format('15. After Finish, late joiners don''t see it|%s|%s', pt_board_get(bid) is null, coalesce(pt_board_get(bid)::text,'null'));
  perform set_config('request.jwt.claim.sub','',true);
  begin perform pt_board_get(bid); msg:='seen'; exception when others then msg:=sqlerrm; end;
  res:=res||format('16. Signed-out sees nothing|%s|%s', msg like '%sign_in_required%', msg);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "Lesson Board", got as "what happened" from qa_results order by n;
