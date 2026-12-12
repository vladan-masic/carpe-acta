-- Run only in a disposable local database after the Realm migration.
-- Dedicated fixture identities; all records in this test are rolled back.
begin;
insert into auth.users(id) values ('a7b00000-0000-4000-8000-000000000001'), ('a7b00000-0000-4000-8000-000000000002');
select set_config('request.jwt.claim.sub','a7b00000-0000-4000-8000-000000000001',true);
set local role authenticated;
do $$
declare s jsonb := '{"village":{},"rewards":{},"xp":0,"sequence":0,"journal":[]}'; r jsonb;
begin
 if public.read_realm(auth.uid()) is not null then raise exception 'Read created village'; end if;
 r := public.write_realm(auth.uid(),0,'a7b00000-0000-4000-8000-000000000011',1,s);
 if (r->>'revision')::int <> 1 then raise exception 'Create revision'; end if;
 r := public.write_realm(auth.uid(),0,'a7b00000-0000-4000-8000-000000000011',1,s);
 if (r->>'revision')::int <> 1 then raise exception 'Retry changed revision'; end if;
 begin
  perform public.write_realm(auth.uid(),0,'a7b00000-0000-4000-8000-000000000012',1,s);
  raise exception 'Stale write accepted';
 exception when sqlstate 'PT409' then null; end;
 begin
  perform public.write_realm(auth.uid(),0,'a7b00000-0000-4000-8000-000000000011',1,s || '{"xp":1}');
  raise exception 'Mutation reused with different payload';
 exception when sqlstate '22023' then null; end;
 perform public.write_realm(auth.uid(),1,'a7b00000-0000-4000-8000-000000000013',1,s || '{"sequence":1}');
 r := public.write_realm(auth.uid(),0,'a7b00000-0000-4000-8000-000000000011',1,s);
 if (r->>'revision')::int <> 2 or (r->'state'->>'sequence')::int <> 1 then raise exception 'Old retry rolled back village'; end if;
 begin
  perform public.write_realm(auth.uid(),2,gen_random_uuid(),99,s);
  raise exception 'Unsupported version accepted';
 exception when sqlstate '22023' then null; end;
 begin
  perform public.write_realm(auth.uid(),2,gen_random_uuid(),1,'{}');
  raise exception 'Malformed envelope accepted';
 exception when sqlstate '22023' then null; end;
 begin
  update public.realm_villages set revision=900 where user_id=auth.uid();
  raise exception 'Direct write allowed';
 exception when insufficient_privilege then null; end;
 begin
  delete from public.realm_villages where user_id=auth.uid();
  raise exception 'Direct delete allowed';
 exception when insufficient_privilege then null; end;
 begin
  insert into public.realm_villages values(auth.uid(),1,1,gen_random_uuid(),s,now());
  raise exception 'Direct insert allowed';
 exception when insufficient_privilege then null; end;
 begin
  perform * from public.realm_operations;
  raise exception 'Receipts exposed';
 exception when insufficient_privilege then null; end;
end $$;
select set_config('request.jwt.claim.sub','a7b00000-0000-4000-8000-000000000002',true);
do $$ begin
 if exists(select 1 from public.realm_villages) then raise exception 'RLS exposed another owner'; end if;
 begin
  perform public.read_realm('a7b00000-0000-4000-8000-000000000001');
  raise exception 'Foreign read allowed';
 exception when insufficient_privilege then null; end;
 begin
  perform public.write_realm('a7b00000-0000-4000-8000-000000000001',2,gen_random_uuid(),1,'{}');
  raise exception 'Foreign write allowed';
 exception when insufficient_privilege then null; end;
 if public.read_realm(auth.uid()) is not null then raise exception 'Account isolation failed'; end if;
end $$;
select set_config('request.jwt.claim.sub','',true);
do $$ begin
 begin
  perform public.read_realm('a7b00000-0000-4000-8000-000000000001');
  raise exception 'Missing identity accepted';
 exception when insufficient_privilege then null; end;
end $$;
set local role anon;
do $$ begin
 begin
  perform public.read_realm('a7b00000-0000-4000-8000-000000000001');
  raise exception 'Anon RPC allowed';
 exception when insufficient_privilege then null; end;
 begin
  perform public.write_realm('a7b00000-0000-4000-8000-000000000001',2,gen_random_uuid(),1,'{}');
  raise exception 'Anon write RPC allowed';
 exception when insufficient_privilege then null; end;
 begin
  perform * from public.realm_villages;
  raise exception 'Anon table read allowed';
 exception when insufficient_privilege then null; end;
end $$;
reset role;
-- Validate RLS itself, independent of revoked DML grants, inside this rollback.
grant insert, update, delete on public.realm_villages to authenticated;
set local role authenticated;
select set_config('request.jwt.claim.sub','a7b00000-0000-4000-8000-000000000002',true);
do $$ declare n int; begin
 update public.realm_villages set revision=10; get diagnostics n=row_count;
 if n<>0 then raise exception 'RLS update escaped'; end if;
 delete from public.realm_villages; get diagnostics n=row_count;
 if n<>0 then raise exception 'RLS delete escaped'; end if;
 begin
  insert into public.realm_villages values(auth.uid(),1,1,gen_random_uuid(),'{}',now());
  raise exception 'RLS insert escaped';
 exception when insufficient_privilege then null; end;
end $$;
rollback;
select 'PASS: CAS, receipts, stale writes, validation, privileges, owner isolation, anonymous denial and RLS' as result;
