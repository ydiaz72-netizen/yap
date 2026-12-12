-- PonteTalk: checks for sql/tutor_mistakes.sql. Run in Supabase → SQL Editor after it. Everything is rolled back.
create temp table if not exists qa_results(n serial, test text, ok boolean, got text); truncate qa_results;
do $qa$
declare t uuid:=gen_random_uuid(); s uuid:=gen_random_uuid(); o uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); res text[]:='{}'; msg text; j jsonb; lid bigint; lo bigint;
begin
 begin
  insert into auth.users(id,email,created_at) select u,'qa-'||left(u::text,8)||'@test.invalid',now() from unnest(array[t,s,o,x]) u;
  insert into profiles(id,display_name) select u,'QA '||left(u::text,4) from unnest(array[t,s,o,x]) u on conflict(id) do nothing;
  update profiles set tutor_on=true where id in (t,x);
  insert into tutor_students(tutor,student,status,started_by,consent_at) values (t,s,'active','tutor',now()) returning id into lid;
  insert into tutor_students(tutor,student,status,started_by) values (t,o,'active','tutor') returning id into lo;
  insert into learn_log(user_id,game,skill,ok,item,wrong,right_a,at) values
    (s,'cards','gender',false,'Tisch','die Tisch','der Tisch',now()-interval '1 day'),
    (s,'cards','gender',false,'Tisch','das Tisch','der Tisch',now()-interval '2 hours'),
    (s,'cards','case:dat',false,'mit ___ Bus','den','dem',now()-interval '20 days'),
    (s,'cards','vocab',true,'Haus',null,null,now()),
    (s,'cards','vocab',false,'old','x','y',now()-interval '40 days');
  perform set_config('request.jwt.claim.sub',t::text,true);
  j:=pt_tutor_mistakes(lid,30,null);
  res:=res||format('1. Tutor gets different mistakes, newest first|%s|%s', jsonb_array_length(j)=2 and j->0->>'w'='das Tisch' and j->1->>'r'='dem', j);
  j:=pt_tutor_mistakes(lid,7,null);
  res:=res||format('2. Only the last 7 days|%s|%s', jsonb_array_length(j)=1, jsonb_array_length(j));
  begin perform pt_tutor_mistakes(lo,30,null); msg:='ok'; exception when others then msg:=sqlerrm; end;
  res:=res||format('3. Student who did not agree: refused|%s|%s', msg like '%not_your_student%', msg);
  perform set_config('request.jwt.claim.sub',x::text,true);
  begin perform pt_tutor_mistakes(lid,30,null); msg:='ok'; exception when others then msg:=sqlerrm; end;
  res:=res||format('4. Another tutor: refused|%s|%s', msg like '%not_your_student%', msg);
  perform set_config('request.jwt.claim.sub',s::text,true);
  begin perform pt_tutor_mistakes(lid,30,null); msg:='ok'; exception when others then msg:=sqlerrm; end;
  res:=res||format('5. Not a tutor: refused|%s|%s', msg like '%tutor_off%', msg);
  res:=res||format('6. Locked for anon|%s|%s', not has_function_privilege('anon','public.pt_tutor_mistakes(bigint,int,text)','execute'), 'ok');
  raise exception 'qa_rollback';
 exception when others then if sqlerrm<>'qa_rollback' then res:=res||format('Stopped early|false|%s',sqlerrm); end if; end;
 insert into qa_results(test,ok,got) select split_part(r,'|',1), split_part(r,'|',2) in ('t','true'), split_part(r,'|',3) from unnest(res) r;
end $qa$;
select case when ok then '✅' else '❌' end as result, test, got from qa_results order by n;
