-- PonteTalk: checks for sql/tutor_battle.sql. Run in Supabase → SQL Editor after tutor_battle.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); t2 uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); x uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; g1 bigint; g2 bigint; g3 bigint; bid bigint; j jsonb;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,t2,a,b,c,x]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,t2,a,b,c,x]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id in (t,t2);
  insert into tutor_groups(tutor,name,level) values (t,'QA Tuesday B1','B1') returning id into g1;
  insert into tutor_groups(tutor,name,level) values (t,'QA Friday B1','B1') returning id into g2;
  insert into tutor_groups(tutor,name) values (t,'QA Empty') returning id into g3;
  insert into tutor_students(tutor,student,status,started_by,consent_at,group_id) values
    (t,a,'active','tutor',now(),g1),(t,b,'active','tutor',now(),g1),(t,c,'active','tutor',now(),g2);
  perform set_config('request.jwt.claim.sub',a::text,true);
  begin perform pt_battle_create(array[g1,g2],'sb','de','{}',null,7); msg:='created'; exception when others then msg:=sqlerrm; end;
  res:=res||format('1. Students can''t start a battle|%s|%s', msg like '%not_tutor%', msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  begin perform pt_battle_create(array[g1],'sb','de','{}',null,7); msg:='created'; exception when others then msg:=sqlerrm; end;
  res:=res||format('2. Needs at least 2 groups|%s|%s', msg like '%battle_groups%', msg);
  begin perform pt_battle_create(array[g1,g3],'sb','de','{}',null,7); msg:='created'; exception when others then msg:=sqlerrm; end;
  res:=res||format('3. A group with no students can''t join|%s|%s', msg like '%battle_empty%', msg);
  perform set_config('request.jwt.claim.sub',t2::text,true);
  begin perform pt_battle_create(array[g1,g2],'sb','de','{}',null,7); msg:='created'; exception when others then msg:=sqlerrm; end;
  res:=res||format('4. Can''t use another tutor''s groups|%s|%s', msg like '%battle_groups%', msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  bid:=pt_battle_create(array[g1,g2],'sb','de','{}',null,30);
  res:=res||format('5. Battle starts, everyone in both groups is notified, max 14 days|%s|%s',
     (select count(*) from notifications where kind='battle_new' and user_id in (a,b,c))=3
     and (select ends_at - starts_at from tutor_battles where id=bid) = interval '14 days',
     (select count(*) from notifications where kind='battle_new' and user_id in (a,b,c)));
  insert into learn_log(user_id,at,lang,game,skill,ok) select a,now(),'de','sb','sb:time',true from generate_series(1,6);
  insert into learn_log(user_id,at,lang,game,skill,ok) select a,now(),'de','sb','sb:time',false from generate_series(1,2);
  insert into learn_log(user_id,at,lang,game,skill,ok) select c,now(),'de','sx','sb:time',true from generate_series(1,4);
  insert into learn_log(user_id,at,lang,game,skill,ok) select c,now(),'de','conj','conj',true from generate_series(1,9);
  insert into learn_log(user_id,at,lang,game,skill,ok) select c,now()-interval '1 hour','de','sb','sb:time',true from generate_series(1,9);
  j:=pt_tutor_battles()->0->'score';
  res:=res||format('6. Fair score: average per student (small group 4.0 beats big group 3.0)|%s|%s',
     j->0->>'name'='QA Friday B1' and (j->0->>'avg')::numeric=4.0 and (j->1->>'avg')::numeric=3.0 and (j->1->>'players')::int=1 and (j->1->>'members')::int=2, j);
  res:=res||format('7. Only right answers in that game, during the battle, count|%s|%s', (j->0->>'ok')::int=4 and (j->1->>'ok')::int=6, j->0->>'ok'||' / '||(j->1->>'ok'));
  perform set_config('request.jwt.claim.sub',a::text,true);
  j:=pt_my_battles()->0;
  res:=res||format('8. Student sees the battle, their group and their own count|%s|%s', (j->>'my_group')::bigint=g1 and (j->>'me_ok')::int=6 and (j->>'running')::boolean, j->>'me_ok');
  res:=res||format('9. No other students'' names or ids in what students get|%s|%s', not (j::text like '%'||b::text||'%' or j::text like '%'||c::text||'%' or j::text like '%QA '||left(c::text,4)||'%'), 'ok');
  perform set_config('request.jwt.claim.sub',x::text,true);
  res:=res||format('10. Outsiders see nothing|%s|%s', jsonb_array_length(pt_my_battles())=0, jsonb_array_length(pt_my_battles()));
  perform set_config('request.jwt.claim.sub',t2::text,true);
  begin perform pt_battle_cancel(bid); msg:='cancelled'; exception when others then msg:=sqlerrm; end;
  res:=res||format('11. Other tutors can''t cancel it|%s|%s', msg like '%not_found%', msg);
  perform set_config('request.jwt.claim.sub',t::text,true);
  perform pt_battle_cancel(bid);
  perform set_config('request.jwt.claim.sub',a::text,true);
  res:=res||format('12. Cancelled battles disappear for students|%s|%s', jsonb_array_length(pt_my_battles())=0, jsonb_array_length(pt_my_battles()));
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "⚔️ Battle of the classes", got as "what happened" from qa_results order by n;
