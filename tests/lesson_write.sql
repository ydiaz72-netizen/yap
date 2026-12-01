-- PonteTalk: checks for sql/lesson_write.sql. Run in Supabase → SQL Editor after lesson_write.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); act uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; bid bigint; wid bigint; j jsonb; aid bigint; cid bigint;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,a,c,x]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,a,c,x]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set display_name='Ana' where id=a; update profiles set display_name='Carlos' where id=c;
  update profiles set tutor_on=true where id=t;
  insert into activities(id,host_id,title,language_a,starts_at,duration_min,seats,host_time_zone) values (act,t,'QA class','de',now(),60,6,'Europe/Berlin');
  insert into participants(activity_id,user_id,status) values (act,a,'joined'),(act,c,'joined');
  perform set_config('request.jwt.claim.sub',t::text,true);
  bid:=pt_board_create(null,'de',act,null,null);
  perform set_config('request.jwt.claim.sub',a::text,true);
  begin perform pt_write_start(bid,'Was hast du gestern gemacht?',2,false); msg:='started'; exception when others then msg:=sqlerrm; end;
  res:=res||format('1. Students can''t start one|%s|%s', msg like '%not_found%', msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  wid:=pt_write_start(bid,'Was hast du gestern gemacht?',9,false);
  j:=pt_write_list(bid)->0;
  res:=res||format('2. Timer is capped at 5 minutes|%s|%s', (j->>'secs')::int=300 and (j->>'left')::int between 298 and 300, j->>'secs');
  begin perform pt_write_start(bid,'Noch eine',2,false); msg:='started'; exception when others then msg:=sqlerrm; end;
  res:=res||format('3. Only one open at a time|%s|%s', msg like '%write_open%', msg);
  perform set_config('request.jwt.claim.sub',a::text,true);
  perform pt_write_submit(wid,'Ich habe Fußball gespielt'); perform pt_write_submit(wid,'Ich bin ins Kino gegangen');
  perform set_config('request.jwt.claim.sub',c::text,true);
  perform pt_write_submit(wid,'Ich habe gegeht');
  j:=pt_write_list(bid)->0;
  res:=res||format('4. While open: count shows, answers hidden|%s|n=%s answers=%s mine=%s', (j->>'n')::int=2 and jsonb_array_length(j->'answers')=0 and j->'mine'->>'body'='Ich habe gegeht', j->>'n', jsonb_array_length(j->'answers'), j->'mine'->>'body');
  perform set_config('request.jwt.claim.sub',t::text,true);
  j:=pt_write_list(bid)->0;
  res:=res||format('5. Tutor can''t peek before the end either|%s|%s', jsonb_array_length(j->'answers')=0, jsonb_array_length(j->'answers'));
  perform set_config('request.jwt.claim.sub',x::text,true);
  begin perform pt_write_submit(wid,'spam'); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('6. Outsiders can''t answer|%s|%s', msg like '%not_found%' and jsonb_array_length(pt_write_list(bid))=0, msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_write_close(wid);
  j:=pt_write_list(bid)->0;
  select (e->>'id')::bigint into aid from jsonb_array_elements(j->'answers') e where e->>'who'='Ana';
  select (e->>'id')::bigint into cid from jsonb_array_elements(j->'answers') e where e->>'who'='Carlos';
  res:=res||format('7. After the end: answers show with names (changed answer counts once)|%s|%s', jsonb_array_length(j->'answers')=2 and aid is not null and cid is not null
     and (select e->>'body' from jsonb_array_elements(j->'answers') e where e->>'who'='Ana')='Ich bin ins Kino gegangen', j->'answers');
  perform set_config('request.jwt.claim.sub',a::text,true);
  begin perform pt_write_submit(wid,'zu spät'); msg:='sent'; exception when others then msg:=sqlerrm; end;
  res:=res||format('8. No answers after the end|%s|%s', msg like '%write_closed%', msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_write_anon(wid,true);
  perform set_config('request.jwt.claim.sub',a::text,true);
  j:=pt_write_list(bid)->0;
  res:=res||format('9. Anonymous hides names (you still see which is yours)|%s|%s', not exists(select 1 from jsonb_array_elements(j->'answers') e where e->>'who' is not null)
     and (select count(*) from jsonb_array_elements(j->'answers') e where (e->>'me')::boolean)=1, j->'answers');
  begin perform pt_write_mark(cid,'hide'); msg:='marked'; exception when others then msg:=sqlerrm; end;
  res:=res||format('10. Students can''t mark answers|%s|%s', msg like '%not_found%', msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_write_mark(aid,'ok'); perform pt_write_mark(cid,'fix','Ich bin gegangen'); perform pt_write_mark(cid,'hide');
  j:=pt_write_list(bid)->0;
  res:=res||format('11. Tutor still sees hidden answers|%s|%s', jsonb_array_length(j->'answers')=2, jsonb_array_length(j->'answers'));
  perform set_config('request.jwt.claim.sub',a::text,true);
  j:=pt_write_list(bid)->0;
  res:=res||format('12. Classmates don''t see a hidden answer|%s|%s', jsonb_array_length(j->'answers')=1 and (j->'answers'->0->>'ok')::boolean, j->'answers');
  perform set_config('request.jwt.claim.sub',c::text,true);
  j:=pt_write_list(bid)->0;
  res:=res||format('13. The writer still sees their own answer + correction|%s|%s', j->'mine'->>'fix'='Ich bin gegangen', j->'mine');
  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_board_publish(bid);
  perform set_config('request.jwt.claim.sub',c::text,true);
  j:=pt_my_notebook_writes()->(bid::text)->0;
  res:=res||format('14. Correction is in the student''s Notebook after Finish|%s|%s', j->>'fix'='Ich bin gegangen' and j->>'body'='Ich habe gegeht', j);
  perform set_config('request.jwt.claim.sub',t::text,true);
  begin perform pt_write_start(bid,'Neu',2,false); msg:='started'; exception when others then msg:=sqlerrm; end;
  res:=res||format('15. No new write-along after Finish|%s|%s', msg like '%board_closed%', msg);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "Lesson Board · ⏱️ Write-along", got as "what happened" from qa_results order by n;
