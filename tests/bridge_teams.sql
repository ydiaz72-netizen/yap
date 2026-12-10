-- PonteTalk: checks for sql/bridge_teams.sql. Safe to run in Supabase → SQL Editor after it. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); d uuid:=gen_random_uuid(); e uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; k text; j jsonb; t1 uuid; t2 uuid; lid uuid; w date; i int;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[a,b,c,d,e]) u;
  insert into profiles(id,display_name,time_zone) select u,'QA '||left(u::text,4),'Europe/Berlin' from unnest(array[a,b,c,d,e]) u on conflict(id) do update set display_name=excluded.display_name;
  w:=pt_tl_week();
  perform set_config('request.jwt.claim.sub','',true);
  begin perform pt_tl_create('QA','de','A1','auto','Rot'); msg:='created'; exception when others then msg:=sqlerrm; end;
  res:=res||format('1. Signed-out people can''t create a league|%s|%s', msg like '%not_signed_in%', msg);
  perform set_config('request.jwt.claim.sub',a::text,true);
  begin perform pt_tl_create('QA','de','A1','nonsense','Rot'); msg:='created'; exception when others then msg:=sqlerrm; end;
  res:=res||format('2. Wrong settings refused|%s|%s', msg like '%tl_invalid%', msg);
  j:=pt_tl_create('QA Liga','de','A1','auto','Die Löwen'); k:=j->>'code'; t1:=(j->>'my_team')::uuid; select id into lid from tl_leagues where code=k;
  res:=res||format('3. A creates a league with a team|%s|%s', k ~ '^[A-Z0-9]{6}$' and (j->>'owner')::boolean and t1 is not null and j->>'subj' is not null, j->>'subj');
  perform set_config('request.jwt.claim.sub',b::text,true);
  begin perform pt_tl_start(k); msg:='started'; exception when others then msg:=sqlerrm; end;
  res:=res||format('4. Not in a team: can''t play|%s|%s', msg like '%tl_member%', msg);
  begin perform pt_tl_join(k,null,'die löwen'); msg:='joined'; exception when others then msg:=sqlerrm; end;
  res:=res||format('5. Same team name refused|%s|%s', msg like '%tl_taken%', msg);
  j:=pt_tl_join(k,t1,null);
  perform set_config('request.jwt.claim.sub',c::text,true); j:=pt_tl_join(k,t1,null);
  perform set_config('request.jwt.claim.sub',d::text,true);
  begin perform pt_tl_join(k,t1,null); msg:='joined'; exception when others then msg:=sqlerrm; end;
  res:=res||format('6. A team holds at most 3 people|%s|%s', msg like '%tl_full%', msg);
  j:=pt_tl_join(k,null,'Tiger'); t2:=(j->>'my_team')::uuid;
  begin perform pt_tl_join(k,null,'Tiger 2'); msg:='joined'; exception when others then msg:=sqlerrm; end;
  res:=res||format('7. One team per person in a league|%s|%s', msg like '%tl_already%', msg);
  -- everyone joined before this week
  update tl_members set joined_at=now()-interval '20 days' where league_id=lid;
  j:=pt_tl_start(k);
  for i in 1..20 loop perform pt_tl_save(k,w,i,i<=15); end loop;
  j:=pt_tl_save(k,w,20,true);
  res:=res||format('8. D plays 20 questions, 15 right; sending one twice changes nothing|%s|%s', (j->>'n')::int=20 and (j->>'score')::int=15, j);
  begin perform pt_tl_save(k,w,21,true); msg:='saved'; exception when others then msg:=sqlerrm; end;
  res:=res||format('9. No question 21|%s|%s', msg like '%tl_invalid%', msg);
  j:=pt_tl_start(k);
  res:=res||format('10. Starting again does not reset|%s|%s', (j->>'n')::int=20 and (j->>'score')::int=15, j);
  perform set_config('request.jwt.claim.sub',a::text,true); j:=pt_tl_start(k);
  begin perform pt_tl_save(k,w,5,true); msg:='saved'; exception when others then msg:=sqlerrm; end;
  res:=res||format('11. Can''t skip ahead|%s|%s', msg like '%tl_invalid%', msg);
  begin perform pt_tl_save(k,w-7,1,true); msg:='saved'; exception when others then msg:=sqlerrm; end;
  res:=res||format('12. Can''t play an old week|%s|%s', msg like '%tl_week%', msg);
  for i in 1..20 loop perform pt_tl_save(k,w,i,true); end loop;
  j:=pt_tl_get(k);
  res:=res||format('13. Team points = average of all 3 members (33), solo team 75 leads|%s|%s', j->'teams'->0->>'name'='Tiger' and (j->'teams'->0->>'pts')::int=75 and (j->'teams'->1->>'pts')::int=33, (j->'teams'->0->>'pts')||'/'||(j->'teams'->1->>'pts'));
  update tl_members set joined_at=now() where user_id in (b,c); j:=pt_tl_get(k);
  res:=res||format('14. New this week and not played: doesn''t pull the team down|%s|%s', (select (x->>'pts')::int from jsonb_array_elements(j->'teams') x where x->>'name'='Die Löwen')=100, j->'teams'->0->>'pts');
  -- live bonus
  perform pt_tl_live(k,'game0001',true); j:=pt_tl_get(k);
  res:=res||format('15. A win alone counts nothing until the other team confirms|%s|%s', (j->'teams'->0->>'pts')::int=100, j->'teams'->0->>'pts');
  perform set_config('request.jwt.claim.sub',d::text,true); perform pt_tl_live(k,'game0001',false); j:=pt_tl_get(k);
  res:=res||format('16. Both confirm: +5|%s|%s', (j->'teams'->0->>'pts')::int=105, j->'teams'->0->>'pts');
  perform pt_tl_live(k,'game0002',true); perform set_config('request.jwt.claim.sub',a::text,true); perform pt_tl_live(k,'game0002',true); j:=pt_tl_get(k);
  res:=res||format('17. Both claim the win: nobody gets it|%s|%s', (j->'teams'->0->>'pts')::int=105 and (j->'teams'->1->>'pts')::int=75, j->'teams'->0->>'pts');
  for i in 3..5 loop perform set_config('request.jwt.claim.sub',a::text,true); perform pt_tl_live(k,'game000'||i,true); perform set_config('request.jwt.claim.sub',d::text,true); perform pt_tl_live(k,'game000'||i,false); end loop; j:=pt_tl_get(k);
  res:=res||format('18. At most 2 wins a week (+10)|%s|%s', (j->'teams'->0->>'pts')::int=110, j->'teams'->0->>'pts');
  perform set_config('request.jwt.claim.sub',b::text,true); perform pt_tl_live(k,'game0009',true); perform set_config('request.jwt.claim.sub',a::text,true); perform pt_tl_live(k,'game0009',false); j:=pt_tl_get(k);
  res:=res||format('19. A game inside one team earns nothing|%s|%s', (j->'teams'->0->>'pts')::int=110, j->'teams'->0->>'pts');
  -- owner rights
  perform set_config('request.jwt.claim.sub',d::text,true);
  begin perform pt_tl_edit(k,'B1','dat'); msg:='edited'; exception when others then msg:=sqlerrm; end;
  res:=res||format('20. Only the owner changes settings|%s|%s', msg like '%tl_owner%', msg);
  begin perform pt_tl_delete(k); msg:='deleted'; exception when others then msg:=sqlerrm; end;
  res:=res||format('21. Only the owner deletes|%s|%s', msg like '%tl_owner%', msg);
  perform set_config('request.jwt.claim.sub',a::text,true); msg:=(pt_tl_get(k))->>'subj'; j:=pt_tl_edit(k,'B1','dat');
  res:=res||format('22. New subject waits for Monday once someone has played|%s|%s', j->>'subj'=msg and j->>'lvl'='A1' and j->>'own_subj'='dat', j->>'subj');
  -- the week ends: move everything one week back
  update tl_weeks set week=week-7 where league_id=lid; update tl_plays set week=week-7 where league_id=lid; update tl_live set week=week-7 where league_id=lid;
  update tl_members set joined_at=now()-interval '20 days' where league_id=lid and user_id in (a,d); update tl_members set joined_at=now()-interval '3 hours' where user_id in (b,c) and league_id=lid; update tl_teams set created_at=now()-interval '30 days' where league_id=lid;
  -- b and c joined this week, after the old one ended
  j:=pt_tl_get(k);
  res:=res||format('23. Monday: new week at 0, winner gets a cup, subject changes|%s|%s', (j->'teams'->0->>'cups')::int=1 and (j->'teams'->0->>'pts')::int=0 and j->'teams'->0->>'name'='Die Löwen' and (j->'teams'->0->>'total')::int=110 and j->'last'->'teams'->>0='Die Löwen' and j->>'subj'='dat', j->'last');
  j:=pt_tl_kick(k,b); msg:=(j->'teams'->0->>'total');
  res:=res||format('24. Removing a member doesn''t change old weeks|%s|%s', msg='110', msg);
  perform set_config('request.jwt.claim.sub',b::text,true);
  begin perform pt_tl_join(k,null,'Back'); msg:='joined'; exception when others then msg:=sqlerrm; end;
  res:=res||format('25. Removed people can''t come back|%s|%s', msg like '%tl_blocked%', msg);
  -- blocked by the owner
  insert into user_blocks(blocker_id,blocked_id) values (a,e); perform set_config('request.jwt.claim.sub',e::text,true);
  begin perform pt_tl_join(k,null,'Echo'); msg:='joined'; exception when others then msg:=sqlerrm; end;
  res:=res||format('26. Someone the owner blocked can''t join|%s|%s', msg like '%tl_blocked%', msg);
  -- owner leaves / deletes the account
  perform set_config('request.jwt.claim.sub',a::text,true); perform pt_tl_leave(k);
  res:=res||format('27. Owner leaves: the league gets a new owner|%s|%s', (select owner from tl_leagues where id=lid) in (c,d), 'ok');
  delete from auth.users where id=c;
  res:=res||format('28. Account deleted: team gone, league stays|%s|%s', not exists(select 1 from tl_teams where id=t1) and (select owner from tl_leagues where id=lid)=d, (select count(*) from tl_teams where league_id=lid));
  perform set_config('request.jwt.claim.sub',d::text,true); perform pt_tl_leave(k);
  res:=res||format('29. Last person leaves: the league is removed|%s|%s', not exists(select 1 from tl_leagues where id=lid), 'ok');
  res:=res||format('30. Tables and helpers are locked|%s|%s', not has_table_privilege('authenticated','public.tl_plays','select') and not has_function_privilege('authenticated','public.pt_tl_json(uuid)','execute') and not has_function_privilege('anon','public.pt_tl_get(text)','execute') and has_function_privilege('authenticated','public.pt_tl_get(text)','execute'), 'ok');
  raise exception 'qa_rollback';
 exception when others then if sqlerrm<>'qa_rollback' then res:=res||format('Stopped early|false|%s',sqlerrm); end if; end;
 insert into qa_results(test,ok,got) select split_part(x,'|',1), split_part(x,'|',2) in ('t','true'), split_part(x,'|',3) from unnest(res) x;
end $qa$;
select case when ok then '✅' else '❌' end as result, test, got from qa_results order by n;
