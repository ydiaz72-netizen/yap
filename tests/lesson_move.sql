-- PonteTalk: checks for sql/lesson_move.sql. Run in Supabase → SQL Editor after lesson_move.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); g uuid:=gen_random_uuid(); o uuid:=gen_random_uuid();
  act uuid:=gen_random_uuid(); act2 uuid:=gen_random_uuid(); old uuid:=gen_random_uuid(); oth uuid:=gen_random_uuid();
  res text[]:='{}'; b1 bigint; b2 bigint; b3 bigint; gid bigint; j jsonb; n int; e text;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,a,g,o]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,a,g,o]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id in (t,o);
  insert into activities(id,host_id,title,language_a,starts_at,duration_min,seats,host_time_zone) values
    (act,t,'QA tomorrow','ur',now()+interval '1 day',45,6,'Europe/Berlin'),
    (act2,t,'QA next week','ur',now()+interval '7 days',45,6,'Europe/Berlin'),
    (old,t,'QA last week','ur',now()-interval '7 days',45,6,'Europe/Berlin'),
    (oth,o,'QA not mine','ur',now()+interval '1 day',45,6,'Europe/Berlin');
  insert into participants(activity_id,user_id,status) values (act,a,'joined');
  insert into tutor_groups(tutor,name) values (t,'QA group') returning id into gid;
  insert into tutor_students(tutor,student,status,started_by,consent_at,group_id) values (t,g,'active','tutor',now(),gid);
  perform set_config('request.jwt.claim.sub',t::text,true);
  b1:=pt_board_create('QA live board','ur',null,null,gid,false);
  b2:=pt_board_create(null,'ur',act2,null,null,true);
  j:=pt_board_sessions(b1);
  res:=res||format('1. Lists my upcoming sessions without a board|%s|%s', (select array_agg(x->>'title' order by x->>'title') from jsonb_array_elements(j) x)=array['QA tomorrow'], j);
  begin perform pt_board_move(b1,old); e:='moved'; exception when others then e:=sqlerrm; end;
  res:=res||format('2. Old sessions are refused|%s|%s', e='board_who', e);
  begin perform pt_board_move(b1,oth); e:='moved'; exception when others then e:=sqlerrm; end;
  res:=res||format('3. Someone else''s session is refused|%s|%s', e='board_who', e);
  begin perform pt_board_move(b1,act2); e:='moved'; exception when others then e:=sqlerrm; end;
  res:=res||format('4. A session that has a board is refused|%s|%s', e='session_has_board', e);
  n:=pt_board_move(b1,act);
  res:=res||format('5. Moves the board, people = session|%s|%s', n=1 and (select activity_id=act and group_id is null from lesson_boards where id=b1), n);
  res:=res||format('6. Live board: session people get the bell|%s|%s', exists(select 1 from notifications where user_id=a and kind='board_live' and (data->>'board')::bigint=b1), 'ok');
  res:=res||format('7. Group student no longer sees it|%s|%s', not pt_board_can_see(b1,g), 'ok');
  begin perform pt_board_move(b1,act2); e:='moved'; exception when others then e:=sqlerrm; end;
  res:=res||format('8. Can''t move twice|%s|%s', e='board_has_session', e);
  perform set_config('request.jwt.claim.sub',o::text,true);
  begin perform pt_board_sessions(b1); e:='listed'; exception when others then e:=sqlerrm; end;
  res:=res||format('9. Other tutors can''t list or move it|%s|%s', e='not_found', e);
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "📅 Move to a session", got as "what happened" from qa_results order by n;
