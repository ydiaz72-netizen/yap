-- PonteTalk: checks for sql/lesson_links.sql. Run in Supabase → SQL Editor after lesson_links.sql. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); act uuid:=gen_random_uuid();
  res text[]:='{}'; msg text; bid bigint; kid bigint; d jsonb;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid', now()-interval '30 days' from unnest(array[t,a]) u;
  insert into profiles(id,display_name,adult_confirmed_at) select u,'QA '||left(u::text,4),now() from unnest(array[t,a]) u
    on conflict(id) do update set adult_confirmed_at=now(), display_name=excluded.display_name;
  update profiles set tutor_on=true where id=t;
  insert into activities(id,host_id,title,language_a,starts_at,duration_min,seats,host_time_zone) values (act,t,'QA class','de',now(),60,6,'Europe/Berlin');
  insert into participants(activity_id,user_id,status) values (act,a,'joined');
  perform set_config('request.jwt.claim.sub',t::text,true);
  bid:=pt_board_create(null,'de',act,null,null);
  kid:=pt_board_block_save(bid,null,'link',jsonb_build_object('items',jsonb_build_array(
     jsonb_build_object('t','Perfekt explained','u','https://example.com/perfekt'),
     jsonb_build_object('t','My Perfekt worksheet','shop','a1b2-c3','k','worksheet'),
     jsonb_build_object('t','bad','u','javascript:alert(1)'),
     jsonb_build_object('t','also bad','u','ftp://x.y'))));
  select data into d from lesson_blocks where id=kid;
  res:=res||format('1. Tutor adds a web link + a PonteShop resource|%s|%s', jsonb_array_length(d->'items')=2 and d->'items'->0->>'u'='https://example.com/perfekt' and d->'items'->1->>'shop'='a1b2-c3', d);
  res:=res||format('2. Unsafe links (javascript:, ftp:) are dropped|%s|%s', not (d::text like '%javascript%' or d::text like '%ftp:%'), jsonb_array_length(d->'items'));
  perform pt_board_block_save(bid,null,'link',jsonb_build_object('items',(select jsonb_agg(jsonb_build_object('u','https://example.com/'||g)) from generate_series(1,15) g)));
  select data into d from lesson_blocks where board_id=bid order by id desc limit 1;
  res:=res||format('3. Max 10 links per block|%s|%s', jsonb_array_length(d->'items')=10, jsonb_array_length(d->'items'));
  perform set_config('request.jwt.claim.sub',a::text,true);
  begin perform pt_board_block_save(bid,null,'link',jsonb_build_object('items',jsonb_build_array(jsonb_build_object('u','https://spam.example')))); msg:='saved'; exception when others then msg:=sqlerrm; end;
  res:=res||format('4. Students can''t add links|%s|%s', msg like '%not_found%', msg);
  res:=res||format('5. Students see the links live|%s|%s', exists(select 1 from jsonb_array_elements(pt_board_get(bid)->'blocks') b where b->>'kind'='link'), 'ok');
  raise exception using errcode='QA000';
 exception when sqlstate 'QA000' then null; when others then res:=res||format('❗ stopped|false|%s',sqlerrm); end;
 insert into qa_results(test,ok,got) select split_part(y,'|',1),split_part(y,'|',2)::boolean,split_part(y,'|',3) from unnest(res) y;
end $qa$;
select case when ok then '✅' else '❌' end as " ", test as "Lesson Board · 🔗 Links", got as "what happened" from qa_results order by n;
