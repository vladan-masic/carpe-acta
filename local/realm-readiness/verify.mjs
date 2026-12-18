import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { readFileSync,writeFileSync,unlinkSync } from 'node:fs';
import { randomBytes,createHmac } from 'node:crypto';
import { userInfo } from 'node:os';
import { initialRealm } from '../../src/realm/model.ts';
import { tips } from '../../src/data/tips.ts';
import { uuid } from '../realm-shadow/fixtures.mjs';
const dir=process.argv[2],binary=process.argv[3];
assert.match(dir,/^\/tmp\/carpe-realm8b4\.[A-Za-z0-9]+$/);
const socket=dir+'/socket',q=x=>"'"+String(x).replaceAll("'","''")+"'",j=x=>q(JSON.stringify(x))+'::jsonb';
const checks=[],metrics={};
async function sql(text,login=userInfo().username){return new Promise((resolve,reject)=>{const p=spawn('/usr/bin/psql',['-X','-U',login,'-h',socket,'-p','55484','-d','realm8_local','-Aqt','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose']);let out='',err='';p.stdout.on('data',b=>out+=b);p.stderr.on('data',b=>err+=b);p.on('error',reject);p.on('close',c=>c?reject(Error(err)):resolve(out.trim()));p.stdin.end(text);});}
const val=async text=>JSON.parse((await sql(text)).split('\n').at(-1));
async function test(name,f){const at=Date.now();await f();checks.push({name,milliseconds:Date.now()-at});console.log('PASS '+name);}
const a=uuid('readiness-account-a'),b=uuid('readiness-account-b'),task=uuid('readiness-task'),session=uuid('readiness-focus');
const taskRow=(id,status='doing')=>({id,ownerId:a,title:'Synthetic',notes:'',difficulty:1,urgency:0,importance:0,deadline:null,minutes:null,status,previousStatus:'doing',rank:0,completedAt:status==='done'?new Date().toISOString():null,createdAt:new Date().toISOString(),updatedAt:new Date().toISOString(),subtasks:[]});
const world=structuredClone(initialRealm());delete world.xp;delete world.rewards;delete world.village.stock.coins;
const draft=readFileSync('local/realm-readiness/migrations/202612160001_trusted_shadow_DRAFT.sql','utf8');
await sql(`INSERT INTO auth.users(id) VALUES(${q(a)}),(${q(b)});`);
await test('Unexpected existing RPC body changes stop preflight before installing objects',async()=>{
 const original=await sql("SELECT pg_get_functiondef('public.record_focus_session(jsonb)'::regprocedure)");
 const modified=original.replace(/begin/i,'begin\n perform 1;');assert.notEqual(modified,original);
 await sql(modified);await assert.rejects(()=>sql(draft),/Existing RPC differs from reviewed baseline/);
 assert.equal(await sql("SELECT count(*) FROM pg_namespace WHERE nspname='realm8'"),'0');
 await sql(original);
});
await test('Unsupported historical identifiers stop the entire installation without truncation',async()=>{
 await sql(`INSERT INTO public.tip_completions VALUES(${q(a)},repeat('x',161),'synthetic',now());`);
 await assert.rejects(()=>sql(draft),/Unsupported historical/);
 assert.equal(await sql("SELECT count(*) FROM pg_namespace WHERE nspname='realm8'"),'0');
 assert.equal(await sql('SELECT length(id) FROM public.tip_completions'),'161');
 await sql('DELETE FROM public.tip_completions');
});
const cutoverOwner=uuid('cutover-owner');
const historicalOwner=uuid('existing-owner'),historicalTask=uuid('existing-done'),historicalOpen=uuid('existing-open'),historicalDeleted=uuid('existing-imported-deleted'),historicalFocus=uuid('existing-missing-start'),historicalReceipt=uuid('existing-receipt-only');
let historicalSnapshot;
async function publicFingerprint(){
 const names=(await sql("SELECT relname FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind='r' ORDER BY relname")).split('\n');
 const result={};for(const name of names){assert.match(name,/^[a-z_]+$/);result[name]=await sql(`SELECT md5(coalesce(string_agg(row_to_json(t)::text,',' ORDER BY row_to_json(t)::text),'')) FROM public.${name} t WHERE user_id<>${q(cutoverOwner)}`);}return result;
}
await test('Existing synthetic tasks, imports, focus receipts, null starts and V1 operation receipts are preserved',async()=>{
 await sql(`INSERT INTO auth.users(id) VALUES(${q(historicalOwner)}),(${q(cutoverOwner)});BEGIN;SET LOCAL request.jwt.claims=${q(JSON.stringify({sub:historicalOwner,role:'authenticated'}))};SELECT public.write_tasks(${q(historicalOwner)},0,${q(uuid('existing-tasks'))},${j([{...taskRow(historicalTask,'done'),ownerId:historicalOwner},{...taskRow(historicalOpen),ownerId:historicalOwner}])},ARRAY[${q(historicalDeleted)}]::uuid[]);SELECT public.write_realm(${q(historicalOwner)},0,${q(uuid('existing-village'))},1,${j(initialRealm())});INSERT INTO public.focus_history_receipts VALUES(${q(historicalOwner)},${q(historicalFocus)}),(${q(historicalOwner)},${q(historicalReceipt)});INSERT INTO public.focus_history(user_id,id,session_id,task_id,ended_at,focused_seconds,chosen_minutes) VALUES(${q(historicalOwner)},${q(historicalFocus)},${q(historicalFocus)},${q(historicalTask)},'2026-01-01',120,2);INSERT INTO public.tip_completions VALUES(${q(historicalOwner)},'old-imported-tip',${q(tips[0].id)},'2026-01-01');COMMIT;`);
 historicalSnapshot=await publicFingerprint();
});
await test('Additive draft installs on all 12 existing migrations and fences a concurrent old-client write',async()=>{
 const installation=sql("SET application_name='realm8b4-install';"+draft.replace('IN ACCESS EXCLUSIVE MODE;',"IN ACCESS EXCLUSIVE MODE; SELECT pg_sleep(2);"));
 let waiting=false;for(let i=0;i<100;i++){waiting=(await sql("SELECT count(*) FROM pg_stat_activity WHERE application_name='realm8b4-install' AND wait_event='PgSleep'"))==='1';if(waiting)break;await new Promise(r=>setTimeout(r,20));}assert(waiting);
 const oldWrite=sql(`SET application_name='realm8b4-cutover-write';BEGIN;SET LOCAL ROLE authenticated;SET LOCAL request.jwt.claims=${q(JSON.stringify({sub:cutoverOwner,role:'authenticated'}))};INSERT INTO public.tip_completions VALUES(${q(cutoverOwner)},'cutover-tip',${q(tips[0].id)},now());COMMIT;`,'readiness_authenticator');
 let blocked=false;for(let i=0;i<50;i++){blocked=(await sql("SELECT count(*) FROM pg_stat_activity WHERE application_name='realm8b4-cutover-write' AND wait_event_type='Lock'"))==='1';if(blocked)break;await new Promise(r=>setTimeout(r,20));}assert(blocked);
 await installation;await oldWrite;
 assert.equal(await sql(`SELECT provenance FROM realm_source.events WHERE owner=${q(cutoverOwner)}`),'legacy_unverified');
 assert.equal(await sql(`SELECT eligible FROM realm_source.identities WHERE owner=${q(cutoverOwner)}`),'f');assert.deepEqual(await publicFingerprint(),historicalSnapshot);assert.equal(await sql(`SELECT bool_and(NOT eligible) FROM realm_source.identities WHERE owner=${q(historicalOwner)}`),'t');assert.equal(await sql(`SELECT deleted FROM realm_source.identities WHERE owner=${q(historicalOwner)} AND key=${q(historicalReceipt)}`),'t');});
console.log('SCHEMA READY');
assert.equal(await sql('SELECT count(*) FROM realm_source.tip_catalog'),String(tips.length));
const secret=randomBytes(48).toString('hex');
const token=(owner,role='authenticated',overrides={},key=secret)=>{
 const enc=x=>Buffer.from(JSON.stringify(x)).toString('base64url');
 const data=enc({alg:'HS256',typ:'JWT'})+'.'+enc({sub:owner,role,aud:'authenticated',exp:Math.floor(Date.now()/1000)+3600,...overrides});
 return data+'.'+createHmac('sha256',key).update(data).digest('base64url');
};
const ta=token(a),tb=token(b),ts=token(undefined,'service_role');
writeFileSync(dir+'/gateway.conf',`db-uri = "postgresql://readiness_authenticator@/realm8_local?host=${socket}&port=55484"\ndb-schemas = "public"\ndb-anon-role = "anon"\ndb-pool = 4\nserver-host = "127.0.0.1"\nserver-port = 30184\njwt-secret = "${secret}"\njwt-aud = "authenticated"\n`,{mode:0o600});
const gateway=spawn(binary,[dir+'/gateway.conf'],{stdio:['ignore','ignore','ignore']});
writeFileSync(dir+'/gateway.pid',String(gateway.pid),{mode:0o600});
const wait=ms=>new Promise(resolve=>setTimeout(resolve,ms));
async function request(path,body,auth=ta,method='POST',headers={}){
 const r=await fetch('http://127.0.0.1:30184/'+path,{method,headers:{'Content-Type':'application/json',...(auth?{Authorization:'Bearer '+auth}:{}),...headers},...(body===undefined?{}:{body:JSON.stringify(body)})});
 const text=await r.text();let value;try{value=JSON.parse(text)}catch{value=text}
 return {status:r.status,value};
}
async function rpc(name,body,auth=ta){const r=await request('rpc/'+name,body,auth);if(r.status>=300){const e=Error(name+' HTTP '+r.status+' '+JSON.stringify(r.value));e.status=r.status;throw e;}return r.value;}
async function denied(name,body,auth,expected=[401,403]){const r=await request('rpc/'+name,body,auth);assert(expected.includes(r.status),JSON.stringify(r));}
const source=(kind,action,payload,requestId=uuid('request:'+Math.random()),auth=ta)=>rpc('realm_source_write_v2',{p_request:requestId,p_kind:kind,p_action:action,p_payload:payload},auth);
async function initProjection(owner,label){const p=uuid(label);await sql(`BEGIN;INSERT INTO realm8.accounts(owner,zone,cutover) VALUES(${q(p)},'UTC','2000-01-01');INSERT INTO realm8.state(owner,opening,opening_xp,wallet,xp,world,policy,baseline,baseline_digest) VALUES(${q(p)},0,0,0,0,${j(world)},'pilot-1','{"synthetic":true}','synthetic');INSERT INTO realm_shadow.projections(id,source_owner,variant) VALUES(${q(p)},${q(owner)},'reported');INSERT INTO realm_shadow.jobs(projection) VALUES(${q(p)});SELECT realm8.audit(${q(p)},'synthetic-empty','{}');COMMIT;`);return p;}
let projection;
try{
 for(let i=0;i<100;i++){try{await request('',undefined,null,'GET');break;}catch{if(i===99)throw Error('Local gateway failed to start');await wait(100);}}
 await test('Real PostgREST signature, audience, expiry, missing identity and role-boundary enforcement',async()=>{
  await denied('realm_source_read_v2',{},null);await denied('realm_source_read_v2',{},token(a,'authenticated',{},'wrong-signing-material'));
  await denied('realm_source_read_v2',{},token(a,'authenticated',{aud:'foreign-audience'}));
  await denied('realm_source_read_v2',{},token(a,'authenticated',{exp:Math.floor(Date.now()/1000)-120}));
  await denied('realm_source_read_v2',{},token(undefined));await denied('realm_source_read_v2',{},token(a,'realm8_engine'));
  await denied('realm_source_read_v2',{},token(a,'authenticated',{exp:null}));
  await rpc('realm_source_read_v2',{},ta);await rpc('realm_source_read_v2',{},tb);
  await denied('realm_shadow_lease_v1',{},ta);await denied('realm_shadow_lease_v1',{},null);
  assert.equal(await rpc('realm_shadow_lease_v1',{},ts),null);
  assert.equal((await request('realm8.state',undefined,ta,'GET')).status,404);
  assert.equal((await request('rpc/run',{p:uuid('anything'),batch:1},ts)).status,404);
 });
 await test('Feature-disabled old API and V1 village behavior; no retrospective completed task rewards',async()=>{
  await denied('realm_source_write_v2',{p_request:uuid('disabled'),p_kind:'task',p_action:'save',p_payload:{}},ta,[503]);
  const old=await rpc('write_tasks',{p_owner:a,p_expected:0,p_mutation:uuid('oldtask'),p_tasks:[taskRow(task,'done')],p_import_ids:[]});assert.equal(old.tasks.length,1);
  assert.equal(await sql(`SELECT bool_and(NOT eligible) FROM realm_source.identities WHERE owner=${q(a)}`),'t');
  const state=initialRealm();const args={p_owner:a,p_expected:0,p_mutation:uuid('oldvillage'),p_version:1,p_state:state};
  const saved=await rpc('write_realm',args);assert.equal(saved.revision,1);assert.deepEqual(await rpc('write_realm',args),saved);
  const before=await sql(`SELECT md5(row_to_json(v)::text) FROM public.realm_villages v WHERE user_id=${q(a)}`);
  await sql(`UPDATE realm_ops.flags SET eligibility=true,shadow=true;INSERT INTO realm_ops.enrollment(owner,enabled,cutover) VALUES(${q(a)},true,clock_timestamp()-interval '1 day'),(${q(b)},true,clock_timestamp()-interval '1 day') ON CONFLICT DO NOTHING;`);
  const now=await rpc('read_tasks',{p_owner:a});await source('task','save',{expected:now.revision,tasks:now.tasks,imports:[]});
  assert.equal(await sql(`SELECT bool_and(NOT eligible) FROM realm_source.identities WHERE owner=${q(a)}`),'t');
  assert.equal(await sql(`SELECT md5(row_to_json(v)::text) FROM public.realm_villages v WHERE user_id=${q(a)}`),before);
  await sql(`INSERT INTO realm_ops.v2_registry(owner) VALUES(${q(a)})`);
  await denied('write_realm',args,ta,[410]);await denied('write_realm',{...args,p_mutation:uuid('newretry')},ta,[410]);
  await sql(`DELETE FROM realm_ops.v2_registry WHERE owner=${q(a)}`);assert.deepEqual(await rpc('write_realm',args),saved);
 });
 await test('Offline focus submission, exact receipt retry, history-ineligible saves and account switching',async()=>{
  const {pendingFocus,submitFocus}=await import('./offline-submission.mjs');
  const end=new Date(Date.now()-60000).toISOString(),start=new Date(Date.parse(end)-120000).toISOString();
  const entry={user_id:a,id:session,session_id:session,task_id:task,subtask_id:null,started_at:start,ended_at:end,focused_seconds:120,chosen_minutes:2,outcome:'progress',created_at:end};
  const item=pendingFocus(a,uuid('offline-request'),entry);
  const lost=await submitFocus(item,a,async payload=>{const response=await request('rpc/realm_source_write_v2',payload,ta,'POST',{'Prefer':'timezone=Pacific/Auckland'});assert.equal(response.status,200);throw Error('synthetic response loss');});assert.equal(lost.source,'retry-required');
  await rpc('realm_source_write_v2',item.payload);
  const saved=await submitFocus(lost,a,payload=>rpc('realm_source_write_v2',payload));assert.equal(saved.source,'saved');assert.equal(saved.reward,'shadow-pending');
  assert.equal(await sql(`SELECT count(*) FROM realm_source.events WHERE owner=${q(a)} AND key=${q(session)}`),'1');
  await assert.rejects(()=>submitFocus(item,b,()=>{throw Error('must not send')}),/original account/);
  await denied('realm_source_write_v2',item.payload,tb,[403]);
  await denied('realm_source_write_v2',{...item.payload,p_payload:{entry:{...entry,focused_seconds:121}}},ta,[400]);
  await denied('realm_source_write_v2',{...item.payload,p_request:uuid('changed-interval-new-request'),p_payload:{entry:{...entry,started_at:new Date(Date.parse(start)-1000).toISOString()}}},ta,[400]);
  await denied('realm_source_write_v2',{...item.payload,p_request:uuid('changed-id-new-request'),p_payload:{entry:{...entry,id:uuid('different-entry-id')}}},ta,[400]);
  for(const [label,patch] of [['missing-start',{started_at:null}],['before-enrollment',{started_at:new Date(Date.now()-2*86400000-120000).toISOString(),ended_at:new Date(Date.now()-2*86400000).toISOString()}],['old-session',{started_at:'2020-01-01T00:00:00Z',ended_at:'2020-01-01T00:02:00Z'}],['implausible',{started_at:end}],['foreign-task',{task_id:uuid('non-owned')}],['overlap',{}]]){
   const id=uuid(label);await source('focus','confirm',{entry:{...entry,...patch,id,session_id:id}});
   assert.equal(await sql(`SELECT eligible FROM realm_source.identities WHERE owner=${q(a)} AND key=${q(id)}`),'f');
   assert.equal(await sql(`SELECT count(*) FROM public.focus_history WHERE user_id=${q(a)} AND id=${q(id)}`),'1');
  }
  assert.equal((await rpc('realm_source_read_v2',{},tb)).tasks.tasks.length,0);
  assert.equal((await request('focus_history?select=id',undefined,tb,'GET')).value.length,0);
  projection=await initProjection(a,'gateway-projection');
 });
 await test('Source atomic capture failure and worker-independent commit, legacy direct corrections',async()=>{
  await sql(`CREATE FUNCTION public.synthetic_capture_fault() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'synthetic capture unavailable';END $$; CREATE TRIGGER synthetic_fault BEFORE INSERT ON realm_source.outbox FOR EACH ROW EXECUTE FUNCTION public.synthetic_capture_fault();`);
  const id=uuid('failed-tip');await denied('realm_source_write_v2',{p_request:uuid('failedtiprequest'),p_kind:'tip',p_action:'practice',p_payload:{entries:[{id,tip:tips[0].id,completedAt:new Date().toISOString()}]}},ta,[400]);
  assert.equal(await sql(`SELECT count(*) FROM public.tip_completions WHERE id=${q(id)}`),'0');
  await sql('DROP TRIGGER synthetic_fault ON realm_source.outbox; DROP FUNCTION public.synthetic_capture_fault()');
  await sql('UPDATE realm_ops.flags SET shadow=false');
  await source('tip','practice',{entries:[{id,tip:tips[0].id,completedAt:new Date().toISOString()}]});
  assert.equal(await rpc('realm_shadow_lease_v1',{},ts),null);
  assert.equal(await sql(`SELECT count(*) FROM public.tip_completions WHERE id=${q(id)}`),'1');
  const direct=await request('tip_completions?id=eq.'+id,undefined,ta,'DELETE');assert.equal(direct.status,204);
  const correction=await val(`SELECT to_jsonb(e) FROM realm_source.events e WHERE owner=${q(a)} AND key=${q(id)} ORDER BY seq DESC LIMIT 1`);assert.equal(correction.provenance,'legacy_unverified');assert.equal(correction.fact.active,false);assert.equal(correction.fact.eligible,true);
  await sql('UPDATE realm_ops.flags SET shadow=true');
 });
 await test('Concurrent worker leasing, bounded delivery, exact-once scoring, kill switch and fencing',async()=>{
  await denied('realm_source_deliver_v1',{p_owner:a,p_limit:null},ts,[400]);
  await denied('realm_source_deliver_v1',{p_owner:a,p_limit:101},ts,[400]);
  await rpc('realm_source_deliver_v1',{p_owner:a,p_limit:100},ts);
  const claims=await Promise.all(Array.from({length:8},()=>rpc('realm_shadow_lease_v1',{},ts)));const leases=claims.filter(Boolean);assert.equal(leases.length,1);
  const lease=leases[0];assert.equal(lease.projection,projection);
  await denied('realm_shadow_run_v1',{p_projection:projection,p_token:uuid('wrong'),p_batch:16},ts,[409]);
  await denied('realm_shadow_run_v1',{p_projection:projection,p_token:lease.token,p_batch:33},ts,[400]);
  const result=await rpc('realm_shadow_run_v1',{p_projection:projection,p_token:lease.token,p_batch:32},ts);assert(!result.failedSequence,JSON.stringify(result));
  await denied('realm_shadow_run_v1',{p_projection:projection,p_token:lease.token,p_batch:32},ts,[409]);
  assert.equal(await sql(`SELECT wallet FROM realm8.state WHERE owner=${q(projection)}`),'16');
  assert.equal(await sql(`SELECT count(*) FROM realm_shadow.receipts WHERE projection=${q(projection)}`),String(result.cursor));
  assert.equal(await sql(`SELECT count(*) FROM public.realm_operations WHERE user_id=${q(a)}`),'1');
  metrics.realGateway=true;
 });
 await test('Direct-write provenance spoofing, owner isolation and internal RLS/permission audit',async()=>{
  const id=uuid('direct-task'),row={user_id:a,id,title:'Synthetic',difficulty:1,urgency:0,importance:0,status:'done',previous_status:'doing',rank:0,completed_at:new Date().toISOString()};
  const direct=await request('user_tasks',row,ta,'POST',{'x-realm-provenance':'api_v1','x-realm-owner':a});assert.equal(direct.status,201,JSON.stringify(direct));
  assert.equal(await sql(`SELECT eligible FROM realm_source.identities WHERE owner=${q(a)} AND key=${q(id)}`),'f');
  assert.equal((await request('user_tasks',{...row,id:uuid('foreign-write')},tb)).status,403);
  for(const role of ['anon','authenticated','service_role']){
   for(const table of ['realm_source.context','realm_source.events','realm8.state','realm_checkpoint.pages','realm_ops.flags']){
    await assert.rejects(()=>sql(`BEGIN;SET LOCAL ROLE ${role};SELECT * FROM ${table};ROLLBACK;`,'readiness_authenticator'),/42501/);
   }
   await assert.rejects(()=>sql(`BEGIN;SET LOCAL ROLE ${role};SET LOCAL ROLE realm8_engine;ROLLBACK;`,'readiness_authenticator'),/42501/).catch(error=>{if(role==='service_role')throw error;throw error;});
  }
  assert.equal(await sql("SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname IN ('realm8','realm_source','realm_source_api','realm_shadow','realm_checkpoint','realm_ops') AND coalesce(array_to_string(p.proconfig,','),'') NOT ILIKE '%timezone=UTC%'"),'0');
  assert.equal(await sql("SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname IN ('realm8','realm_source','realm_shadow','realm_checkpoint','realm_ops') AND c.relkind='r' AND NOT(c.relrowsecurity AND c.relforcerowsecurity)"),'0');
  assert.equal(await sql("SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace,LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a WHERE n.nspname IN ('realm8','realm_source','realm_source_api','realm_shadow','realm_checkpoint','realm_ops') AND a.grantee=0 AND a.privilege_type='EXECUTE'"),'0');
 });
 await test('Committed lease survives backend death; expired leases are fenced and replay is exact',async()=>{
  await rpc('realm_source_deliver_v1',{p_owner:a,p_limit:100},ts);
  const lease=await rpc('realm_shadow_lease_v1',{},ts);assert(lease);
  const before=await sql(`SELECT cursor FROM realm_shadow.projections WHERE id=${q(projection)}`);
  await sql("CREATE FUNCTION public.synthetic_worker_sleep() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_sleep(30);RETURN NEW;END $$;CREATE TRIGGER synthetic_sleep BEFORE INSERT ON realm_shadow.receipts FOR EACH ROW EXECUTE FUNCTION public.synthetic_worker_sleep();");
  const pending=sql(`SET application_name='realm8b4-crash-test';SET ROLE service_role;SELECT public.realm_shadow_run_v1(${q(projection)},${q(lease.token)},1);`).then(()=>({ok:true}),error=>({error}));
  let pid;
  for(let i=0;i<100;i++){pid=await sql("SELECT pid FROM pg_stat_activity WHERE application_name='realm8b4-crash-test' AND wait_event='PgSleep'");if(pid)break;await wait(30);}
  assert(pid,'Worker reached a transaction mid-flight');await sql(`SELECT pg_terminate_backend(${Number(pid)})`);assert((await pending).error);
  assert.equal(await sql(`SELECT cursor FROM realm_shadow.projections WHERE id=${q(projection)}`),before);
  assert.equal(await sql(`SELECT count(*) FROM realm_shadow.worker_log WHERE token=${q(lease.token)} AND event='leased'`),'1');
  await sql('DROP TRIGGER synthetic_sleep ON realm_shadow.receipts;DROP FUNCTION public.synthetic_worker_sleep()');
  // Administrative fixture advances only the lease deadline; the worker API cannot do this.
  await sql(`UPDATE realm_shadow.jobs SET lease_until=clock_timestamp()-interval '1 second' WHERE projection=${q(projection)}`);
  const resumed=await rpc('realm_shadow_lease_v1',{},ts);assert(resumed.token!==lease.token);
  await denied('realm_shadow_run_v1',{p_projection:projection,p_token:lease.token,p_batch:32},ts,[409]);
  const result=await rpc('realm_shadow_run_v1',{p_projection:projection,p_token:resumed.token,p_batch:32},ts);assert(!result.failedSequence);
  assert.equal(await sql(`SELECT count(*) FROM realm_shadow.worker_log WHERE token=${q(lease.token)} AND event='lease-expired'`),'1');
 });
 await test('External lease telemetry, repeated-crash ceiling and explicit owner-scoped recovery',async()=>{
  const {alerts}=await import('./monitor.mjs');
  assert.deepEqual(alerts(null),['diagnostics-unavailable']);
  assert.deepEqual(alerts({drift:true,paused:true,pending:1001,lagSeconds:301,crashes:3,leaseUntil:'2020-01-01'}),['projection-drift','owner-paused','backlog-high','delivery-lag','lease-expired','repeated-worker-crash']);
  await source('tip','practice',{entries:[{id:'crash-ceiling',tip:tips[2].id,completedAt:new Date().toISOString()}]});
  await rpc('realm_source_deliver_v1',{p_owner:a,p_limit:100},ts);
  const cursor=await sql(`SELECT cursor FROM realm_shadow.projections WHERE id=${q(projection)}`);
  for(let i=0;i<5;i++){
   const lease=await rpc('realm_shadow_lease_v1',{},ts);assert(lease);
   await sql(`UPDATE realm_shadow.jobs SET lease_until=clock_timestamp()-interval '1 second' WHERE projection=${q(projection)}`);
   const diagnostic=await rpc('realm_shadow_diagnostics_v1',{p_projection:projection},ts);
   assert(alerts(diagnostic).includes('lease-expired'));
  }
  assert.equal(await rpc('realm_shadow_lease_v1',{},ts),null);
  const diagnostic=await rpc('realm_shadow_diagnostics_v1',{p_projection:projection},ts);assert.equal(diagnostic.crashes,5);assert(diagnostic.workerPaused);
  assert.equal(await sql(`SELECT cursor FROM realm_shadow.projections WHERE id=${q(projection)}`),cursor);
  await sql(`SELECT realm_shadow.resume_job(${q(projection)},${Number(cursor)+1},'worker-restored')`);
  const lease=await rpc('realm_shadow_lease_v1',{},ts);await rpc('realm_shadow_run_v1',{p_projection:projection,p_token:lease.token,p_batch:32},ts);
 });
 await test('Poison isolation, exponential backoff, explicit resume and application backout',async()=>{
  const id=uuid('poison-task');let collection=await rpc('read_tasks',{p_owner:a});
  await source('task','save',{expected:collection.revision,tasks:[...collection.tasks,taskRow(id,'done')],imports:[]});
  await rpc('realm_source_deliver_v1',{p_owner:a,p_limit:100},ts);
  const sourceCount=await sql(`SELECT count(*) FROM realm_source.events WHERE owner=${q(a)}`);
  await sql("CREATE FUNCTION public.synthetic_worker_failure() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'synthetic fault';END $$;CREATE TRIGGER synthetic_failure BEFORE INSERT ON realm_shadow.receipts FOR EACH ROW EXECUTE FUNCTION public.synthetic_worker_failure();");
  for(let i=1;i<=3;i++){
   const lease=await rpc('realm_shadow_lease_v1',{},ts);assert(lease);
   const result=await rpc('realm_shadow_run_v1',{p_projection:projection,p_token:lease.token,p_batch:32},ts);assert(result.failedSequence);assert.equal(result.paused,i===3);
   assert.equal(await rpc('realm_shadow_lease_v1',{},ts),null);
   const delay=Number(await sql(`SELECT ceil(extract(epoch FROM next_attempt-clock_timestamp())) FROM realm_shadow.jobs WHERE projection=${q(projection)}`));assert(delay>0&&delay<=2**i);
   if(i<3)await sql(`UPDATE realm_shadow.jobs SET next_attempt='-infinity' WHERE projection=${q(projection)}`);
  }
  assert.equal(await sql(`SELECT count(*) FROM realm_source.events WHERE owner=${q(a)}`),sourceCount);
  // A different account continues while A is paused.
  await source('task','save',{expected:0,tasks:[{...taskRow(uuid('b-task'),'done'),ownerId:b}],imports:[]},uuid('b-save'),tb);
  const pb=await initProjection(b,'gateway-projection-b');await rpc('realm_source_deliver_v1',{p_owner:b,p_limit:100},ts);
  await sql('DROP TRIGGER synthetic_failure ON realm_shadow.receipts;DROP FUNCTION public.synthetic_worker_failure()');
  const lb=await rpc('realm_shadow_lease_v1',{},ts);assert.equal(lb.projection,pb);await rpc('realm_shadow_run_v1',{p_projection:pb,p_token:lb.token,p_batch:32},ts);
  const next=Number(await sql(`SELECT cursor+1 FROM realm_shadow.projections WHERE id=${q(projection)}`));
  await assert.rejects(()=>sql(`SELECT realm_shadow.resume_job(${q(projection)},${next+1},'dependency-repaired')`),/PT409/);
  await sql(`SELECT realm_shadow.resume_job(${q(projection)},${next},'dependency-repaired')`);
  const la=await rpc('realm_shadow_lease_v1',{},ts);assert.equal(la.projection,projection);await rpc('realm_shadow_run_v1',{p_projection:projection,p_token:la.token,p_batch:32},ts);
  // Kill processing and new eligibility, then use only old APIs: additive evidence stays intact.
  await sql('UPDATE realm_ops.flags SET eligibility=false,shadow=false');
  collection=await rpc('read_tasks',{p_owner:a});const changed=collection.tasks.map(t=>t.id===id?{...t,status:'doing',previousStatus:'doing',completedAt:null}:t);
  await rpc('write_tasks',{p_owner:a,p_expected:collection.revision,p_mutation:uuid('backout'),p_tasks:changed,p_import_ids:[]});
  const e=await val(`SELECT to_jsonb(e) FROM realm_source.events e WHERE owner=${q(a)} AND key=${q(id)} ORDER BY seq DESC LIMIT 1`);assert.equal(e.fact.active,false);assert.equal(e.fact.eligible,true);assert.equal(e.provenance,'legacy_unverified');
  assert.equal(await rpc('realm_shadow_lease_v1',{},ts),null);
  await sql('UPDATE realm_ops.flags SET eligibility=true,shadow=true');
  await rpc('realm_source_deliver_v1',{p_owner:a,p_limit:100},ts);const l=await rpc('realm_shadow_lease_v1',{},ts);await rpc('realm_shadow_run_v1',{p_projection:projection,p_token:l.token,p_batch:32},ts);
 });

 let largeOwner,largeProjection,checkpointManifest;
 await test('12,000 historical transitions with rich village state, partial adjustments and bounded audit rows',async()=>{
  largeOwner=uuid('large-owner');largeProjection=uuid('large-projection');
  const rich=structuredClone(world);for(const k of Object.keys(rich.village.levels))rich.village.levels[k]=5;
  rich.village.stock={wood:900,stone:800,food:700,iron:600};rich.village.explored=3;
  rich.village.research=['foundations','packing','trailcraft','masonry','caravans'];rich.village.destinations=['meadow','river','ridge','orchard','pass'];rich.village.contracts=['potter','gardener','cartographer','storyteller','bridgewright'];
  await sql(`BEGIN;INSERT INTO auth.users(id) VALUES(${q(largeOwner)});INSERT INTO realm8.accounts(owner,zone,cutover) VALUES(${q(largeProjection)},'UTC','2000-01-01');INSERT INTO realm8.state(owner,opening,opening_xp,wallet,xp,world,policy,baseline,baseline_digest) VALUES(${q(largeProjection)},1000,100,1000,100,${j(rich)},'pilot-1','{"syntheticLegacy":true}','synthetic-rich');INSERT INTO realm_shadow.projections(id,source_owner,variant) VALUES(${q(largeProjection)},${q(largeOwner)},'reported');SELECT realm8.audit(${q(largeProjection)},'synthetic-rich-opening','{}');COMMIT;`);
  const first=uuid('large-first'),donor=uuid('large-donor');
  const economic=(kind,payload,time)=>`SELECT realm8.apply_event(${q(largeProjection)},${q(kind)},${j(payload)},${q(time)});UPDATE realm8.state SET revision=revision+1 WHERE owner=${q(largeProjection)};SELECT realm8.audit(${q(largeProjection)},'synthetic-economic',${j({kind,payload,time})});`;
  await sql('BEGIN;'+economic('task',{id:first},'2026-01-05')+`UPDATE realm8.state SET spent=wallet,wallet=0,revision=revision+1 WHERE owner=${q(largeProjection)};SELECT realm8.audit(${q(largeProjection)},'synthetic-notional-spend','{}');`+economic('task_correct',{id:first,active:false,version:1},'2026-01-06')+economic('task',{id:donor},'2026-01-12')+'COMMIT;');
  assert.equal(await sql(`SELECT sum(debt) FROM realm8.cycles WHERE owner=${q(largeProjection)} AND NOT closed`),'10');
  await sql(readFileSync('local/realm-readiness/history-fixture.sql','utf8'));
  const at=Date.now();let maxHeap=0;
  for(let i=0;i<12000;i+=64){await sql(`SELECT public.readiness_history_page(${q(largeProjection)},${i},${Math.min(64,12000-i)})`);maxHeap=Math.max(maxHeap,process.memoryUsage().heapUsed);}
  metrics.largeHistory={historicalTransitions:12000,seedMilliseconds:Date.now()-at,maxSeedHeapBytes:maxHeap,note:'Approved economic reducer plus bounded audit, synthetic historical facts; not 12,000 reward-bearing task completions.'};
  assert.equal(await sql(`SELECT count(*) FROM realm8.facts WHERE owner=${q(largeProjection)}`),'12002');
  assert.equal(await sql(`SELECT max(row_count)<=128 FROM realm8.audit_headers WHERE owner=${q(largeProjection)}`),'t');
 });
 await test('Pinned paged checkpoints, interrupted page transaction, concurrent appends and immutable manifests',async()=>{
  const build=uuid('checkpoint-build'),p=largeProjection;
  await sql(`SELECT realm_checkpoint.begin_build(${q(p)},${q(build)})`);
  const pinned=Number(await sql(`SELECT target FROM realm_checkpoint.builds WHERE id=${q(build)}`));
  assert.equal(await sql(`SELECT count(*) FROM realm_checkpoint.manifests WHERE build=${q(build)}`),'0');
  const pending=sql(`BEGIN;SET application_name='realm8b4-checkpoint-crash';SELECT realm_checkpoint.next_page(${q(build)},0);SELECT pg_sleep(30);COMMIT;`).then(()=>({ok:true}),error=>({error}));
  let pid;for(let i=0;i<100;i++){pid=await sql("SELECT pid FROM pg_stat_activity WHERE application_name='realm8b4-checkpoint-crash' AND wait_event='PgSleep'");if(pid)break;await wait(20);}assert(pid);
  await sql(`SELECT pg_terminate_backend(${Number(pid)})`);assert((await pending).error);
  assert.equal(await sql(`SELECT count(*) FROM realm_checkpoint.pages WHERE build=${q(build)}`),'0');
  const pages=await Promise.all(Array.from({length:6},()=>val(`SELECT realm_checkpoint.next_page(${q(build)},0)`)));for(const page of pages)assert.deepEqual(page,pages[0]);
  await assert.rejects(()=>sql(`SELECT realm_checkpoint.next_page(${q(build)},2)`),/PT409/);
  // State/command writes and independently committed source events happen after the pinned revision.
  const append=sql(`SELECT public.readiness_history_page(${q(p)},12000,64);BEGIN;SELECT 1 FROM realm8.state WHERE owner=${q(p)} FOR UPDATE;SELECT realm8.apply_event(${q(p)},'task_correct',${j({id:uuid('large-first'),active:true,version:2})},'2026-01-13');UPDATE realm8.state SET revision=revision+1 WHERE owner=${q(p)};SELECT realm8.audit(${q(p)},'synthetic-restoration','{}');DO $command$ DECLARE s realm8.state;r jsonb;BEGIN SELECT * INTO s FROM realm8.state WHERE owner=${q(p)};r:=realm8.reduce(s.world,s.wallet,s.xp,'supply','{"id":"wood"}');UPDATE realm8.state SET world=r->'world',wallet=(r->>'wallet')::bigint,spent=spent+(r->>'spent')::bigint,revision=revision+1 WHERE owner=${q(p)};PERFORM realm8.audit(${q(p)},'synthetic-authoritative-command','{"action":"supply","id":"wood"}');END $command$;COMMIT;`);
  const sourceAppend=source('tip','practice',{entries:[{id:'during-checkpoint',tip:tips[1].id,completedAt:new Date().toISOString()}]});
  let number=1,page,maxBytes=0,maxHeap=0;const at=Date.now();
  do{page=await val(`SELECT realm_checkpoint.next_page(${q(build)},${number++})`);maxBytes=Math.max(maxBytes,Buffer.byteLength(JSON.stringify(page)));maxHeap=Math.max(maxHeap,process.memoryUsage().heapUsed);}while(!page.terminal);
  await Promise.all([append,sourceAppend]);
  checkpointManifest=await val(`SELECT to_jsonb(m)-'build' FROM realm_checkpoint.manifests m WHERE build=${q(build)}`);
  assert.equal(checkpointManifest.document.target,pinned);assert(checkpointManifest.document.rowCount>12000);assert.equal(checkpointManifest.document.pageCount,number);
  await assert.rejects(()=>sql(`UPDATE realm_checkpoint.pages SET hash='tampered' WHERE build=${q(build)} AND number=0`),/23514/);
  await assert.rejects(()=>sql(`DELETE FROM realm_checkpoint.manifests WHERE build=${q(build)}`),/23514/);
  await assert.rejects(()=>sql(`SELECT realm_checkpoint.begin_build(${q(projection)},${q(build)})`),/42501/);
  metrics.largeHistory.checkpoint={milliseconds:Date.now()-at,pages:number,rows:checkpointManifest.document.rowCount,maxObservedPageBytes:maxBytes,maxHeapBytes:maxHeap};
 });
 await test('Disk-backed checkpoint recovery equals complete audit replay; tamper, omission and reorder rejection',async()=>{
  const {Recovery}=await import('./recovery.mjs');const {digest}=await import('../realm-capture/recovery.mjs');const m=checkpointManifest,p=largeProjection;
  const load=number=>val(`SELECT document||jsonb_build_object('hash',hash) FROM realm_checkpoint.pages WHERE build=${q(m.document.build)} AND number=${number}`);
  const first=await load(0),second=await load(1);
  for(const [label,pages] of [['missing',[second]],['modified',[{...first,rows:[]}]],['reordered',[second,first]],['duplicate',[first,first]]]){
   const r=new Recovery(dir+'/'+label+'.sqlite',m,m.hash);assert.throws(()=>{for(const page of pages)r.checkpoint(page)});r.close();
  }
  const corrupt=structuredClone(m);corrupt.document.root='changed';corrupt.hash=digest(corrupt.document);assert.throws(()=>new Recovery(dir+'/manifest-corrupt.sqlite',corrupt,m.hash),/Untrusted/);
  const restored=new Recovery(dir+'/checkpoint-recovery.sqlite',m,m.hash),full=new Recovery(dir+'/full-recovery.sqlite');
  const anchor=await val(`SELECT jsonb_build_object('owner',owner,'revision',revision,'hash',hash) FROM realm8.audit_headers WHERE owner=${q(p)} ORDER BY revision DESC LIMIT 1`);
  assert.throws(()=>restored.finish(anchor),/incomplete/);
  const at=Date.now();let maxHeap=0;
  for(let n=0;n<m.document.pageCount;n++){restored.checkpoint(await load(n));maxHeap=Math.max(maxHeap,process.memoryUsage().heapUsed);}
  async function replay(r){while(r.revision<anchor.revision){
   const hs=await val(`SELECT coalesce(jsonb_agg(to_jsonb(h)||jsonb_build_object('rows',(SELECT coalesce(jsonb_agg(jsonb_build_object('entity',entity,'key',key,'value',value) ORDER BY entity COLLATE "C",key COLLATE "C"),'[]') FROM realm8.audit_rows WHERE owner=h.owner AND revision=h.revision)) ORDER BY h.revision),'[]') FROM (SELECT * FROM realm8.audit_headers WHERE owner=${q(p)} AND revision>${r.revision} AND revision<=${anchor.revision} ORDER BY revision LIMIT 16) h`);
   assert(hs.length);r.audit(hs);maxHeap=Math.max(maxHeap,process.memoryUsage().heapUsed);
  }}
  await replay(restored);const checkpointMs=Date.now()-at;const fullAt=Date.now();await replay(full);
  const expected=full.finish(anchor),actual=restored.finish(anchor);assert.deepEqual(actual,expected);
  assert.deepEqual(actual.state,await val(`SELECT realm8.snapshot(${q(p)})`));assert.equal(actual.state.adjustment,0);assert(actual.state.world.village.research.length===5);
  metrics.largeHistory.recovery={checkpointAndTailMilliseconds:checkpointMs,fullReplayMilliseconds:Date.now()-fullAt,maxHeapBytes:maxHeap,processMaxRssKiB:process.resourceUsage().maxRSS,rows:actual.count,revision:actual.revision};
  const {statSync}=await import('node:fs');metrics.largeHistory.recovery.sqliteBytes=statSync(dir+'/checkpoint-recovery.sqlite').size;
  metrics.largeHistory.storage=await val(`SELECT jsonb_build_object('auditHeaderBytes',(SELECT sum(pg_column_size(h)) FROM realm8.audit_headers h WHERE owner=${q(p)}),'auditRowBytes',(SELECT sum(pg_column_size(r)) FROM realm8.audit_rows r WHERE owner=${q(p)}),'checkpointPageBytes',(SELECT sum(octet_length(document::text)+length(hash)) FROM realm_checkpoint.pages WHERE build=${q(m.document.build)}),'databaseBytes',pg_database_size(current_database()))`);
  restored.close();full.close();
 });
 await test('Auth account erasure clears only that synthetic owner and its shadow/checkpoint evidence',async()=>{
  const erasureOwner=uuid('concurrent-erasure');
  const oldInsert=()=>`SET ROLE authenticated;SET request.jwt.claims=${q(JSON.stringify({sub:erasureOwner,role:'authenticated'}))};INSERT INTO public.tip_completions VALUES(${q(erasureOwner)},'erasure-race',${q(tips[0].id)},now());`;
  const asleep=async name=>{for(let i=0;i<100;i++){if(await sql(`SELECT count(*) FROM pg_stat_activity WHERE application_name=${q(name)} AND wait_event='PgSleep'`)==='1')return;await wait(20);}throw Error('Expected concurrency barrier');};
  await sql(`INSERT INTO auth.users(id) VALUES(${q(erasureOwner)})`);
  const writer=sql(`BEGIN;SET application_name='readiness-write-before-erase';${oldInsert()}SELECT pg_sleep(1);COMMIT;`,'readiness_authenticator');
  await asleep('readiness-write-before-erase');const deletion=sql(`DELETE FROM auth.users WHERE id=${q(erasureOwner)}`);await Promise.all([writer,deletion]);
  assert.equal(await sql(`SELECT count(*) FROM realm_source.events WHERE owner=${q(erasureOwner)}`),'0');
  await sql(`INSERT INTO auth.users(id) VALUES(${q(erasureOwner)})`);
  const deleting=sql(`BEGIN;SET application_name='readiness-erase-before-write';DELETE FROM auth.users WHERE id=${q(erasureOwner)};SELECT pg_sleep(1);COMMIT;`);
  await asleep('readiness-erase-before-write');const late=sql(oldInsert(),'readiness_authenticator');await assert.rejects(()=>late,/42501/);await deleting;
  assert.equal(await sql(`SELECT count(*) FROM realm_source.ingress WHERE owner=${q(erasureOwner)}`),'0');
  const bBefore=await val(`SELECT jsonb_build_object('source',(SELECT count(*) FROM realm_source.events WHERE owner=${q(b)}),'wallet',(SELECT wallet FROM realm8.state WHERE owner=${q(uuid('gateway-projection-b'))}))`);
  await sql(`DELETE FROM auth.users WHERE id IN (${q(a)},${q(largeOwner)})`);
  for(const owner of [a,largeOwner])assert.equal(await sql(`SELECT count(*) FROM realm_source.events WHERE owner=${q(owner)}`),'0');
  assert.equal(await sql(`SELECT count(*) FROM realm8.state WHERE owner IN (${q(projection)},${q(largeProjection)})`),'0');
  assert.equal(await sql('SELECT count(*) FROM realm_checkpoint.pages'),'0');assert.equal(await sql('SELECT count(*) FROM realm_ops.erasing'),'0');
  assert.equal(await sql(`SELECT count(*) FROM public.realm_villages WHERE user_id=${q(a)}`),'0');
  assert.deepEqual(await val(`SELECT jsonb_build_object('source',(SELECT count(*) FROM realm_source.events WHERE owner=${q(b)}),'wallet',(SELECT wallet FROM realm8.state WHERE owner=${q(uuid('gateway-projection-b'))}))`),bBefore);
  await denied('realm_source_read_v2',{},ta,[403]);
  await sql(`DELETE FROM auth.users WHERE id=${q(b)}`);await sql(`DELETE FROM auth.users WHERE id IN (${q(historicalOwner)},${q(cutoverOwner)})`);assert.equal(await sql('SELECT count(*) FROM auth.users'),'0');
 });

 writeFileSync('docs/design/realm-stage8b4/results.json',JSON.stringify({checks,metrics},null,2)+'\n');
}finally{gateway.kill('SIGTERM');await new Promise(resolve=>gateway.once('exit',resolve));unlinkSync(dir+'/gateway.pid');}
