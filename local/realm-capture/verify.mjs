import '../realm-authority/loader.mjs';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { writeFileSync } from 'node:fs';
import { userInfo } from 'node:os';
import { recover } from './recovery.mjs';
import * as model from '../../src/realm/model.ts';
import { simulateRealm } from '../../tests/helpers/realmSimulation.ts';
import { initialRealm, reward } from '../../src/realm/model.ts';
import { activities } from '../../src/realm/rewards.ts';
import { tips } from '../../src/data/tips.ts';
const socket=process.argv[2];
if(!/^\/tmp\/carpe-realm8b2\.[A-Za-z0-9]+\/socket$/.test(socket)) throw Error('Isolated local socket required');
const q=v=>"'"+String(v).replaceAll("'","''")+"'", j=v=>q(JSON.stringify(v))+'::jsonb';
const checks=[]; let accounts=0, concurrent=0;
async function sql(s,owner=null,role=owner?'authenticated':null,login=null){
 const pre=role?`BEGIN; SET LOCAL ROLE ${role}; SET LOCAL request.jwt.claims=${q(JSON.stringify(owner?{sub:owner,role}:{role}))}; SET LOCAL statement_timeout='15s'; `:'';
 return new Promise((resolve,reject)=>{
  const p=spawn('/usr/bin/psql',['-X','-h',socket,'-p','55482','-d','realm8_local','-U',login??(role==='authenticated'||role==='anon'?'capture_authenticator':role==='realm_source_worker'?'capture_worker_login':userInfo().username),'-Aqt','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose']);
  let out='',err='';p.stdout.on('data',x=>out+=x);p.stderr.on('data',x=>err+=x);p.on('error',reject);
  p.on('close',c=>c?reject(Error(err)):resolve(out.trim()));p.stdin.end(pre+s+(role?'; COMMIT;':''));
 });
}
async function val(s,o,r,u){const out=await sql(s,o,r,u);return JSON.parse(out.split('\n').at(-1));}
const fail=(f,re=/42501/)=>assert.rejects(f,re);
async function test(name,f){const start=Date.now();await f();checks.push({name,milliseconds:Date.now()-start});console.log('PASS '+name);}
async function fresh(){const id=randomUUID();await sql(`INSERT INTO auth.users VALUES(${q(id)})`);accounts++;return id;}
const now=()=>new Date().toISOString();
function task(o,status='next',id=randomUUID()){return {id,ownerId:o,title:'Disposable task',notes:'',difficulty:1,urgency:0,importance:0,deadline:null,minutes:5,status,previousStatus:'next',rank:0,completedAt:status==='done'?now():null,createdAt:now(),updatedAt:now(),subtasks:[]};}
const write=(o,kind,action,payload,request=randomUUID(),claim=o)=>val(`SELECT realm_source_api.write_v1(${q(o)},${q(request)},${q(kind)},${q(action)},${j(payload)})`,claim);
const read=o=>val(`SELECT realm_source_api.read_v1(${q(o)})`,o);
const identity=(o,k,id)=>val(`SELECT realm_source_api.identity_v1(${q(o)},${q(k)},${q(id)})`,o);
const events=o=>val(`SELECT coalesce(jsonb_agg(to_jsonb(e) ORDER BY seq),'[]') FROM realm_source.events e WHERE owner=${q(o)}`);
async function save(o,tasks,imports=[],expected){expected??=(await read(o)).tasks.revision;return write(o,'task','save',{expected,tasks,imports});}
function entry(o,t,seconds=120,id=randomUUID()){return {user_id:o,id,session_id:id,task_id:t,subtask_id:null,started_at:new Date(Date.now()-seconds*1000).toISOString(),ended_at:now(),focused_seconds:seconds,chosen_minutes:2,outcome:'task',created_at:now()};}
async function trustedStart(o,e,age=e.focused_seconds+2){await sql(`INSERT INTO realm_source.starts VALUES(${q(o)},${q(e.id)},${q(e.task_id)},clock_timestamp()-interval '${age} seconds')`);}
const tipEntry=(id=randomUUID(),tip=tips[0].id)=>({id,tip,completedAt:now()});
await sql(`INSERT INTO realm_source.tip_catalog SELECT jsonb_array_elements_text(${j(tips.map(t=>t.id))}); INSERT INTO realm8.tip_catalog SELECT jsonb_array_elements_text(${j(tips.map(t=>t.id))});`);
await test('Local-only database, FORCE RLS, private helpers, JWT owner derivation and no economic privileges',async()=>{
 assert.equal(await sql("SHOW listen_addresses"),'');
 assert.equal(await sql("SELECT count(*) FROM pg_tables t JOIN pg_class c ON c.relname=t.tablename JOIN pg_namespace n ON n.oid=c.relnamespace AND n.nspname=t.schemaname WHERE t.schemaname='realm_source' AND NOT(c.relrowsecurity AND c.relforcerowsecurity)"),'0');
 assert.equal(await sql("SELECT has_schema_privilege('realm_source_owner','realm8','USAGE') OR has_schema_privilege('realm_source_owner','realm8_api','USAGE')"),'f');
 assert.equal(await sql("SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON p.pronamespace=n.oid,LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a WHERE n.nspname IN ('realm_source','realm_source_api') AND a.grantee=0 AND a.privilege_type='EXECUTE'"),'0');
 const a=await fresh(),b=await fresh();
 await fail(()=>sql(`SELECT realm_source_api.read_v1(${q(a)})`,null,'anon'));
 await fail(()=>sql(`SELECT realm_source_api.read_v1(${q(a)})`,b));
 await fail(()=>sql('SELECT * FROM realm_source.events',a));
 await fail(()=>sql(`SELECT realm_source.drain(${q(a)},100)`,a));
 await fail(()=>sql(`INSERT INTO realm_source.context VALUES(pg_current_xact_id(),${q(a)},'live','{}')`,a));
 await fail(()=>sql('SET ROLE realm_source_owner',a));
 await fail(()=>sql('SET session_replication_role=replica',a));
 await fail(()=>sql('ALTER TABLE public.user_tasks DISABLE TRIGGER source_capture',a));
 await fail(()=>sql('TRUNCATE public.user_tasks CASCADE',a));
 await fail(()=>write(a,'task','save',{expected:0,tasks:[task(a)],imports:[]},randomUUID(),b));
});
await test('Pre-capture history, retained import/deletion identities and subtask separation',async()=>{
 const o='00000000-0000-4000-8000-000000000008';accounts++;
 assert.equal((await events(o)).length,0);
 let tasks=(await read(o)).tasks.tasks;
 tasks[0].status='next';tasks[0].previousStatus='next';tasks[0].completedAt=null;
 await save(o,tasks);for(const t of tasks){t.status='done';t.completedAt=now();}await save(o,tasks);
 assert.equal((await identity(o,'task','00000000-0000-4000-8000-000000000009')).eligible,false);
 assert.equal((await identity(o,'task','00000000-0000-4000-8000-000000000010')).eligible,true);
 const removed=task(o,'done','00000000-0000-4000-8000-000000000011');tasks.push(removed);await save(o,tasks);
 assert.equal((await identity(o,'task',removed.id)).eligible,false);
 assert.equal((await identity(o,'focus','00000000-0000-4000-8000-000000000012')).deleted,true);
 const t=task(o);t.subtasks=[{id:randomUUID(),title:'Small step',rank:0,completedAt:now()}];tasks.push(t);await save(o,tasks);
 const sub=await identity(o,'subtask',t.id+':'+t.subtasks[0].id);assert.equal(sub.eligible,false);assert.equal((await identity(o,'task',t.id)).active,false);
 await save(o,tasks.filter(x=>x.id!==t.id));assert.equal((await identity(o,'subtask',t.id+':'+t.subtasks[0].id)).deleted,true);
});
await test('Task semantic completion, title/reorder edits, undo/restoration and permanent deletion identities',async()=>{
 const o=await fresh(),t=task(o);await save(o,[t]);assert.equal((await identity(o,'task',t.id)).eligible,false);
 t.status='done';t.completedAt=now();await save(o,[t]);let r=await identity(o,'task',t.id);assert.equal(r.eligible,true);assert.equal(r.active,true);
 const n=(await events(o)).length;t.title='Renamed';t.rank=8;await save(o,[t]);await save(o,[t]);assert.equal((await events(o)).length,n);
 t.status='next';t.completedAt=null;await save(o,[t]);assert.equal((await identity(o,'task',t.id)).active,false);
 t.status='done';t.completedAt=now();await save(o,[t]);assert.equal((await events(o)).at(-1).transition,'restored');
 await save(o,[]);r=await identity(o,'task',t.id);assert.equal(r.active,true);assert.equal(r.deleted,true);assert.equal((await events(o)).at(-1).transition,'archived');
 await save(o,[t]);assert.equal((await identity(o,'task',t.id)).version,r.version+1);
 const open=task(o);await save(o,[t,open]);await save(o,[t]);open.status='done';open.completedAt=now();await save(o,[t,open]);assert.equal((await identity(o,'task',open.id)).eligible,false);
});
await test('Imports, historical Done tasks, imported open tasks and old-client corrections',async()=>{
 const o=await fresh(),a=task(o,'done'),b=task(o);await save(o,[a,b],[a.id,b.id]);assert.equal((await identity(o,'task',a.id)).eligible,false);
 a.status='next';a.completedAt=null;b.status='done';b.completedAt=now();await save(o,[a,b]);assert.equal((await identity(o,'task',b.id)).eligible,true);
 a.status='done';a.completedAt=now();await save(o,[a,b]);assert.equal((await identity(o,'task',a.id)).eligible,false);
 await sql(`UPDATE public.user_tasks SET status='next',previous_status='next',completed_at=NULL WHERE user_id=${q(o)} AND id=${q(b.id)}`,o);
 assert.equal((await identity(o,'task',b.id)).active,false);assert.equal((await events(o)).at(-1).provenance,'legacy_unverified');
 await sql(`UPDATE public.user_tasks SET status='done',completed_at=clock_timestamp() WHERE user_id=${q(o)} AND id=${q(b.id)}`,o);
 assert.equal((await events(o)).at(-1).transition,'restored');
 const c=task(o,'done');const rev=(await read(o)).tasks.revision;
 await sql(`SELECT public.write_tasks(${q(o)},${rev},${q(randomUUID())},${j([a,b,c])},'{}')`,o);
 assert.equal((await identity(o,'task',c.id)).eligible,false);
 await fail(()=>sql(`UPDATE public.user_tasks SET id=${q(randomUUID())} WHERE user_id=${q(o)}`,o),/22023/);
});
await test('Source receipts: response-loss retry, changed payload, stale CAS and deterministic bulk ordering',async()=>{
 const o=await fresh(),tasks=Array.from({length:20},()=>task(o,'done')),request=randomUUID(),payload={expected:0,tasks,imports:[]};
 const ack=await write(o,'task','save',payload,request);assert.deepEqual(await write(o,'task','save',payload,request),ack);
 await fail(()=>write(o,'task','save',{...payload,tasks:[]},request),/22023/);
 await fail(()=>write(o,'task','save',payload),/PT409/);
 const e=await events(o);assert.deepEqual(e.map(x=>x.key),tasks.map(x=>x.id).sort());assert.equal(e.length,20);
 assert.deepEqual(e.map(x=>x.seq),Array.from({length:20},(_,i)=>i+1));
 assert.ok(e.every((x,i)=>!i||Date.parse(x.accepted_at)>=Date.parse(e[i-1].accepted_at)));
});
await test('Direct writes cannot spoof provenance through JWT metadata, timestamps or headers; foreign rows denied',async()=>{
 const o=await fresh(),b=await fresh(),t=task(o);await save(o,[t]);
 await sql(`SET LOCAL request.headers='{"x-realm-provenance":"api_v1"}'; SET LOCAL realm.provenance='live'; UPDATE public.user_tasks SET status='done',completed_at='2020-01-01' WHERE user_id=${q(o)}`,o);
 assert.equal((await identity(o,'task',t.id)).eligible,false);
 assert.equal(await sql(`SELECT count(*) FROM public.user_tasks WHERE user_id=${q(o)}`,b),'0');
 assert.equal(await sql(`WITH x AS (DELETE FROM public.user_tasks WHERE user_id=${q(o)} RETURNING *) SELECT count(*) FROM x`,b),'0');
 const fake=entry(b,t.id);await fail(()=>sql(`SELECT public.record_focus_session(${j(fake)})`,o));
 await fail(()=>sql(`INSERT INTO public.tip_completions VALUES(${q(b)},'foreign','${tips[0].id}',now())`,o));
});
await test('Focus server starts, admission, duration bounds, overlap, imports and separate task semantics',async()=>{
 const o=await fresh(),t=task(o);await save(o,[t]);
 const untrusted=entry(o,t.id);await write(o,'focus','confirm',{entry:untrusted});assert.equal((await identity(o,'focus',untrusted.id)).eligible,false);
 const e=entry(o,t.id);await trustedStart(o,e);await write(o,'focus','confirm',{entry:e});assert.equal((await identity(o,'focus',e.id)).eligible,true);
 assert.equal((await read(o)).tasks.tasks[0].status,'next');
 await write(o,'focus','confirm',{entry:e});await fail(()=>write(o,'focus','confirm',{entry:{...e,focused_seconds:121}}),/22023/);
 const overlap=entry(o,t.id);await trustedStart(o,overlap);await write(o,'focus','confirm',{entry:overlap});assert.equal((await identity(o,'focus',overlap.id)).eligible,false);
 const imported=entry(o,t.id);await trustedStart(o,imported);await write(o,'focus','import',{entry:imported});assert.equal((await identity(o,'focus',imported.id)).eligible,false);
 const tooLong=entry(o,t.id,500);await trustedStart(o,tooLong,1);await write(o,'focus','confirm',{entry:tooLong});assert.equal((await identity(o,'focus',tooLong.id)).eligible,false);
 const old=entry(o,t.id);await trustedStart(o,old,50000);await write(o,'focus','confirm',{entry:old});assert.equal((await identity(o,'focus',old.id)).eligible,false);
 const instant=entry(o,t.id,1),request=randomUUID();const p={id:instant.id,task:t.id};
 const ack=await write(o,'focus','start',p,request);assert.deepEqual(await write(o,'focus','start',p,request),ack);
 await new Promise(r=>setTimeout(r,1100));await write(o,'focus','confirm',{entry:instant});assert.equal((await identity(o,'focus',instant.id)).eligible,true);
});
await test('Concurrent overlapping confirmations and altered-payload retry races',async()=>{
 const o=await fresh(),t=task(o);await save(o,[t]);
 const a=entry(o,t.id),b=entry(o,t.id);await trustedStart(o,a);await trustedStart(o,b);
 await Promise.all([write(o,'focus','confirm',{entry:a}),write(o,'focus','confirm',{entry:b})]);concurrent+=2;
 assert.equal(Number((await identity(o,'focus',a.id)).eligible)+Number((await identity(o,'focus',b.id)).eligible),1);
 assert.equal(await sql(`SELECT count(*) FROM public.focus_history WHERE user_id=${q(o)}`),'2');
 const request=randomUUID(),tip=tipEntry();
 const race=await Promise.allSettled([write(o,'tip','practice',{entries:[tip]},request),write(o,'tip','practice',{entries:[{...tip,tip:tips[1].id}]},request)]);concurrent+=2;
 assert.equal(race.filter(x=>x.status==='fulfilled').length,1);assert.match(race.find(x=>x.status==='rejected').reason.message,/22023/);
});
await test('Focus correction versus archive, stale versions, restoration and deleted overlap reservations',async()=>{
 const o=await fresh(),t=task(o);await save(o,[t]);const e=entry(o,t.id);await trustedStart(o,e);await write(o,'focus','confirm',{entry:e});
 let r=await identity(o,'focus',e.id);await write(o,'focus','correct',{id:e.id,version:r.version,seconds:40});
 await fail(()=>write(o,'focus','correct',{id:e.id,version:r.version,seconds:0}),/PT409/);
 r=await identity(o,'focus',e.id);await write(o,'focus','archive',{id:e.id,version:r.version});r=await identity(o,'focus',e.id);assert.equal(r.active,true);assert.equal(r.current_fact.seconds,40);
 // Correction remains possible even after the visible history row was archived.
 await write(o,'focus','correct',{id:e.id,version:r.version,seconds:0});
 r=await identity(o,'focus',e.id);assert.equal(r.active,false);
 await write(o,'focus','correct',{id:e.id,version:r.version,seconds:120});
 r=await identity(o,'focus',e.id);await write(o,'focus','correct',{id:e.id,version:r.version,seconds:0});r=await identity(o,'focus',e.id);assert.equal(r.active,false);
 await write(o,'focus','correct',{id:e.id,version:r.version,seconds:120});assert.equal((await identity(o,'focus',e.id)).active,true);
 await sql(`DELETE FROM public.focus_history WHERE user_id=${q(o)} AND id=${q(e.id)}`,o);assert.equal((await identity(o,'focus',e.id)).active,false);
 const e2=entry(o,t.id);await trustedStart(o,e2);await write(o,'focus','confirm',{entry:e2});assert.equal((await identity(o,'focus',e2.id)).eligible,false);
});
await test('Tip catalog and occurrence identity, imports, repeated practices, undo and restoration',async()=>{
 const o=await fresh(),a=tipEntry(),b=tipEntry(),c=tipEntry();await write(o,'tip','practice',{entries:[a,b]});
 assert.equal((await identity(o,'tip',a.id)).eligible,true);assert.equal((await identity(o,'tip',b.id)).eligible,true); // candidates; later policy collapses same weekly catalog slot.
 const n=(await events(o)).length;await write(o,'tip','practice',{entries:[a]});assert.equal((await events(o)).length,n);
 await write(o,'tip','import',{entries:[c]});assert.equal((await identity(o,'tip',c.id)).eligible,false);
 let r=await identity(o,'tip',a.id);await write(o,'tip','undo',{id:a.id,version:r.version});r=await identity(o,'tip',a.id);assert.equal(r.active,false);
 await write(o,'tip','import',{entries:[a]});assert.equal((await identity(o,'tip',a.id)).active,false);
 await write(o,'tip','restore',{id:a.id,version:r.version});assert.equal((await identity(o,'tip',a.id)).active,true);
 await fail(()=>write(o,'tip','practice',{entries:[{...a,tip:tips[1].id}]}),/22023/);
 await sql(`DELETE FROM public.tip_completions WHERE user_id=${q(o)} AND id=${q(a.id)}`,o);assert.equal((await identity(o,'tip',a.id)).active,false);
 const unknown=tipEntry(randomUUID(),'unknown-catalog');await write(o,'tip','practice',{entries:[unknown]});assert.equal((await identity(o,'tip',unknown.id)).eligible,false);
});
await test('Concurrent devices, same-request races, stale revisions and direct/bulk lock ordering',async()=>{
 const o=await fresh(),t=task(o);const payload={expected:0,tasks:[t],imports:[]},id=randomUUID();
 let race=await Promise.all([write(o,'task','save',payload,id),write(o,'task','save',payload,id)]);concurrent+=2;assert.deepEqual(race[0],race[1]);
 const rev=(await read(o)).tasks.revision;t.status='done';t.completedAt=now();
 race=await Promise.allSettled([save(o,[t],[],rev),save(o,[t],[],rev)]);concurrent+=2;assert.equal(race.filter(x=>x.status==='fulfilled').length,1);assert.match(race.find(x=>x.status==='rejected').reason.message,/PT409/);
 // Held first account gate forces a real wait; opposite task input order cannot reverse row locks.
 const tasks=[t,...Array.from({length:4},()=>task(o))];await save(o,tasks);
 for(let i=0;i<8;i++){
  const revision=(await read(o)).tasks.revision;
  const results=await Promise.allSettled([
   sql(`UPDATE public.user_tasks SET title='Direct' WHERE user_id=${q(o)}; SELECT pg_sleep(0.02)`,o),
   save(o,[...tasks].reverse(),[],revision),
   write(o,'tip','practice',{entries:[tipEntry()]})
  ]);concurrent+=3;
  for(const r of results) if(r.status==='rejected') assert.match(r.reason.message,/PT409/);
 }
 const e=await events(o);assert.deepEqual(e.map(x=>x.seq),Array.from({length:e.length},(_,i)=>i+1));
 assert.equal(await sql(`SELECT count(*) FROM realm_source.context WHERE owner=${q(o)}`),'0');
});
await test('Generated source transitions preserve first eligibility and never create economic state',async()=>{
 const o=await fresh(),visible=new Map(),known=new Map();let seed=81219;
 const random=n=>{seed=(Math.imul(seed,1664525)+1013904223)>>>0;return seed%n;};
 for(let i=0;i<80;i++){
  let id=known.size&&random(4)?[...known.keys()][random(known.size)]:randomUUID();
  const old=known.get(id),op=random(3),mode=random(3);
  if(op===2&&visible.has(id)){visible.delete(id);old.deleted=true;}
  else{
   const t=visible.get(id)??task(o,'next',id);t.status=op===0?'done':'next';t.completedAt=op===0?now():null;visible.set(id,t);
   const r=old??{ever:false,eligible:false,active:false,deleted:false};
   if(op===0&&!r.ever&&!r.deleted&&mode===2)r.eligible=true;
   r.active=op===0;r.ever||=op===0;known.set(id,r);
  }
  const payload=[...visible.values()];
  if(mode===0) await sql(`SELECT public.write_tasks(${q(o)},${(await read(o)).tasks.revision},${q(randomUUID())},${j(payload)},'{}')`,o);
  else await save(o,payload,mode===1?[id]:[]);
  for(const [key,want] of known){const got=await identity(o,'task',key);assert.equal(got.eligible,want.eligible);assert.equal(got.active,want.active);assert.equal(got.deleted,want.deleted);}
 }
 assert.equal(await sql('SELECT count(*) FROM realm8.state'),'0');
});
await test('Outbox failure rolls source back; paused/failed worker retains events; concurrent replay exactly once',async()=>{
 const o=await fresh(),t=task(o);await save(o,[t]);const n=(await events(o)).length;
 await sql(`CREATE FUNCTION realm_source.fail_outbox_test() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'injected outbox failure'; END $$; CREATE TRIGGER fail_test BEFORE INSERT ON realm_source.outbox FOR EACH ROW EXECUTE FUNCTION realm_source.fail_outbox_test()`);
 t.status='done';t.completedAt=now();await fail(()=>save(o,[t]),/injected outbox failure/);
 assert.equal((await read(o)).tasks.tasks[0].status,'next');assert.equal((await events(o)).length,n);
 await sql('DROP TRIGGER fail_test ON realm_source.outbox; DROP FUNCTION realm_source.fail_outbox_test()');
 await save(o,[t]);assert.equal(await sql(`SELECT count(*) FROM realm_source.deliveries WHERE owner=${q(o)}`),'0');
 await fail(()=>sql(`BEGIN; SELECT realm_source.drain(${q(o)},100); SELECT 1/0; COMMIT`),/22012/);
 assert.equal(await sql(`SELECT count(*) FROM realm_source.deliveries WHERE owner=${q(o)}`),'0');
 await Promise.all(Array.from({length:4},()=>sql(`SELECT realm_source.drain(${q(o)},100)`,null,'realm_source_worker')));concurrent+=4;
 assert.equal(Number(await sql(`SELECT count(*) FROM realm_source.deliveries WHERE owner=${q(o)}`)),(await events(o)).length);
 await sql(`SELECT realm_source.drain(${q(o)},100)`,null,'realm_source_worker');
 assert.equal(await sql('SELECT count(*) FROM realm8.state'),'0');
});
await test('Future legacy guards: stale preview, migration race, immutable recovery and old receipt rejection',async()=>{
 const o=await fresh(),snapshot={village:'local compatibility fixture'},request=randomUUID();
 await sql(`INSERT INTO realm_source.legacy_fixture VALUES(${q(o)},1,${j(snapshot)})`);
 const preview=await val(`SELECT realm_source_api.legacy_preview_fixture(${q(o)})`,o);
 await val(`SELECT realm_source_api.legacy_write_fixture(${q(o)},${q(request)},1,${j(snapshot)})`,o);
 await fail(()=>sql(`SELECT realm_source.activate_fixture(${q(o)},${preview.revision},${q(preview.digest)})`),/PT409/);
 const latest=await val(`SELECT realm_source_api.legacy_preview_fixture(${q(o)})`,o);
 await fail(()=>sql(`SELECT realm_source.activate_fixture(${q(o)},2,${q(latest.digest)})`,o));
 const race=await Promise.allSettled([sql(`SELECT realm_source.activate_fixture(${q(o)},2,${q(latest.digest)})`),sql(`SELECT realm_source.activate_fixture(${q(o)},2,${q(latest.digest)})`)]);concurrent+=2;
 assert.equal(race.filter(x=>x.status==='fulfilled').length,1);
 await fail(()=>val(`SELECT realm_source_api.legacy_write_fixture(${q(o)},${q(request)},1,${j(snapshot)})`,o),/PT410/);
 await fail(()=>val(`SELECT realm_source_api.legacy_preview_fixture(${q(o)})`,o),/PT410/);
 assert.deepEqual(await val(`SELECT recovery FROM realm_source.legacy_activation WHERE owner=${q(o)}`),snapshot);
});
await test('Legacy write versus activation serialization and source cutover lock ordering',async()=>{
 const o=await fresh(),snapshot={village:'migration race fixture'};
 await sql(`INSERT INTO realm_source.legacy_fixture VALUES(${q(o)},1,${j(snapshot)})`);
 const preview=await val(`SELECT realm_source_api.legacy_preview_fixture(${q(o)})`,o);
 const race=await Promise.allSettled([
  sql(`SELECT realm_source.activate_fixture(${q(o)},1,${q(preview.digest)})`),
  val(`SELECT realm_source_api.legacy_write_fixture(${q(o)},${q(randomUUID())},1,${j(snapshot)})`,o),
  save(o,[task(o,'done')])
 ]);concurrent+=3;
 assert.equal(race.filter(x=>x.status==='fulfilled').length,2);
 for(const r of race)if(r.status==='rejected')assert.match(r.reason.message,/PT409|PT410/);
 if(race[0].status==='rejected'){
  const p=await val(`SELECT realm_source_api.legacy_preview_fixture(${q(o)})`,o);
  await sql(`SELECT realm_source.activate_fixture(${q(o)},${p.revision},${q(p.digest)})`);
 }
 const cut=Number(await sql(`SELECT cutover FROM realm_source.legacy_activation WHERE owner=${q(o)}`));
 assert.ok(cut>=0&&cut<=(await events(o)).length);
});
async function economic(initial=initialRealm()){
 const o=randomUUID(),login='capture_econ_'+o.replaceAll('-',''),envelope={version:1,revision:1,mutationId:randomUUID(),state:initial};
 await sql(`CREATE ROLE ${login} LOGIN IN ROLE realm8_client; SELECT realm8_api.install_fixture(${q(o)},${q(login)},${j(envelope)},'UTC','2026-12-14')`);accounts++;
 const run=s=>val(s,null,null,login),preview=await run('SELECT realm8_api.preview()');
 let state=(await run(`SELECT realm8_api.activate(${q(randomUUID())},1,${q(preview.digest)})`)).state;
 return {o,login,run,get state(){return state;},
  async command(action,args,id=randomUUID(),expected=state.revision){const r=await run(`SELECT realm8_api.command(${q(id)},${expected},${q(action)},${j(args)})`);state=r.state;return r;},
  async enqueue(kind,payload,day=0){await sql(`SELECT realm8_api.enqueue_fixture(${q(o)},${q(randomUUID())},${q(kind)},${j(payload)},'2026-12-14T12:00:00Z'::timestamptz+interval '${day} days')`);},
  async refresh(){state=await run('SELECT realm8_api.refresh()');return state;},
  async event(kind,payload,day=0){await this.enqueue(kind,payload,day);return this.refresh();},
  async headers(){const all=[];let after=-1;for(;;){const page=await run(`SELECT realm8_api.audit_page(${after})`);if(!page.length)return all;all.push(...page);after=page.at(-1).revision;}},
 };
}
function world(s){s=structuredClone(s);delete s.rewards;delete s.xp;delete s.village.stock.coins;return s;}
async function compareRecovery(a,checkpoint=null){
 const headers=await a.headers();const result=recover(checkpoint?headers.filter(h=>h.revision>checkpoint.revision):headers,checkpoint);
 assert.deepEqual(result.state,a.state);
 const expected=new Map();
 for(const entity of ['facts','periods','entitlements','cycles','allocations']){
  const rows=await val(`SELECT coalesce(jsonb_agg(to_jsonb(t)-'owner'),'[]') FROM realm8.${entity} t WHERE owner=${q(a.o)}`);
  const encodedKey=r=>JSON.stringify(entity==='facts'?[r.kind,r.key]:entity==='periods'?[r.kind,r.day]:entity==='entitlements'?[r.key]:entity==='cycles'?[r.key,String(r.cycle)]:[r.donor,r.target,String(r.cycle)]).replaceAll(',',', ');
  for(const row of rows)expected.set(entity+'\0'+encodedKey(row),row);
 }
 assert.deepEqual(result.rows,expected);return headers;
}
await test('Bounded audit: full chapter command parity and deterministic materials/buildings/research/exploration/contracts recovery',async()=>{
 let s=initialRealm();for(const a of activities)s=reward(s,{id:a.id,activityId:a.id,action:'complete'});
 const a=await economic(s);
 for(const step of simulateRealm(true).trace.filter(x=>x.action!=='reward')){
  const id=step.action==='forest'?'gather':step.id;
  const action={build:()=>model.construct(s,id),supply:()=>model.buySupply(s,id),research:()=>model.research(s,id),forest:()=>model.explore(s,id),destination:()=>model.visitDestination(s,id),contract:()=>model.completeContract(s,id)};
  s=action[step.action]();await a.command(step.action,{id});assert.deepEqual(a.state.world,world(s));assert.equal(a.state.wallet,s.village.stock.coins);
 }
 await a.command('supply',{id:'wood'});await a.command('trade',{from:'wood',to:'stone'});
 const h=await compareRecovery(a);assert.ok(h.length>100);assert.equal(await sql(`SELECT count(*) FROM realm8.transactions WHERE owner=${q(a.o)}`),'0');
 await sql(`SELECT realm8.checkpoint(${q(a.o)})`);
 const checkpoint=await val(`SELECT to_jsonb(c)||jsonb_build_object('rows',(SELECT coalesce(jsonb_agg(to_jsonb(r)-ARRAY['owner','revision']),'[]') FROM realm8.checkpoint_rows r WHERE r.owner=c.owner AND r.revision=c.revision)) FROM realm8.checkpoints c WHERE owner=${q(a.o)}`);
 await a.command('supply',{id:'food'});await compareRecovery(a,checkpoint);
 const bad=structuredClone(await a.headers());bad[1].state.wallet++;assert.throws(()=>recover(bad),/digest/);
 const missing=await a.headers();missing.splice(1,1);assert.throws(()=>recover(missing),/Gap/);
 await fail(()=>sql(`UPDATE realm8.audit_headers SET hash='tampered' WHERE owner=${q(a.o)}`),/23514/);
 await fail(()=>sql(`SELECT * FROM realm8.audit_rows`,null,null,a.login));
 const exportData=await a.run('SELECT realm8_api.recovery()');assert.equal(exportData.auditVersion,2);assert.equal(exportData.original.state.village.stock.coins,900); assert.equal(exportData.original.state.xp,200);
});
await test('Accounting corrections, partial repayment/restoration, checkpoint replay and pending-command barrier',async()=>{
 const a=await economic(),id=randomUUID();await a.event('task',{id});assert.equal(a.state.wallet,20);
 const successful=randomUUID(),at=a.state.revision;await a.command('supply',{id:'wood'},successful,at);
 for(let i=0;i<3;i++)await a.command('supply',{id:'wood'});assert.equal(a.state.wallet,0);
 await a.enqueue('task_correct',{id,version:1,active:false});
 // Exact old acknowledgment still works while a correction is queued; a fresh spend cannot.
 await a.command('supply',{id:'wood'},successful,at);
 await fail(()=>a.command('supply',{id:'wood'}),/PT425/);await a.refresh();assert.equal(a.state.adjustment,20);
 await a.event('task',{id:randomUUID()},1);assert.equal(a.state.wallet,4);assert.equal(a.state.adjustment,4);
 await sql(`SELECT realm8.checkpoint(${q(a.o)})`);
 const checkpoint=await val(`SELECT to_jsonb(c)||jsonb_build_object('rows',(SELECT coalesce(jsonb_agg(to_jsonb(r)-ARRAY['owner','revision']),'[]') FROM realm8.checkpoint_rows r WHERE r.owner=c.owner AND r.revision=c.revision)) FROM realm8.checkpoints c WHERE owner=${q(a.o)}`);
 await a.event('task_correct',{id,version:2,active:true},1);assert.equal(a.state.adjustment,0);assert.equal(a.state.wallet,8);
 for(let i=0;i<12;i++){
  await a.event('task_correct',{id,version:3+i*2,active:false},2+i);
  await a.event('task',{id:randomUUID()},2+i);
  await a.event('task_correct',{id,version:4+i*2,active:true},2+i);
 }
 await compareRecovery(a);await compareRecovery(a,checkpoint);
 assert.equal(await sql(`SELECT count(*) FROM realm8.audit_pending WHERE owner=${q(a.o)}`),'0');
 assert.equal(await sql(`SELECT count(*) FROM realm8.audit_headers WHERE row_count>128 OR octet_length(state::text)>32768`),'0');
});
const result={status:'PASS',scope:'disposable local PostgreSQL; source capture disabled in application; no hosted access',checks,accounts,concurrentOperations:concurrent};
writeFileSync('docs/design/realm-stage8b2/results.json',JSON.stringify(result,null,2)+'\n');
console.log(JSON.stringify({status:result.status,groups:checks.length,accounts,concurrentOperations:concurrent}));
