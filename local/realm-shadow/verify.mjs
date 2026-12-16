import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { userInfo } from 'node:os';
import { mkdirSync, writeFileSync } from 'node:fs';
import { initialRealm } from '../../src/realm/model.ts';
import { tips } from '../../src/data/tips.ts';
import { recover } from '../realm-capture/recovery.mjs';
import { ShadowOracle, periods } from './oracle.mjs';
import { Stream, uuid } from './fixtures.mjs';
import { Replay } from './replay.mjs';
const socket=process.argv[2];
if(!/^\/tmp\/carpe-realm8b3\.[A-Za-z0-9]+\/socket$/.test(socket))throw Error('Private disposable socket required');
const q=x=>"'"+String(x).replaceAll("'","''")+"'",j=x=>q(JSON.stringify(x))+'::jsonb';
const checks=[],comparisons=[],stats={oracleComparisons:0,concurrentCalls:0,syntheticAccounts:0};let largerHistory;
async function sql(text,{role=null,owner=null}={}){
  const login=role==='realm_shadow_worker'?'shadow_worker_login':role==='realm_source_worker'?'capture_worker_login':role==='authenticated'||role==='anon'?'capture_authenticator':userInfo().username;
  const pre=role?`BEGIN;SET LOCAL ROLE ${role};SET LOCAL request.jwt.claims=${q(JSON.stringify(owner?{sub:owner,role}:{role}))};`:'';
  return new Promise((resolve,reject)=>{const p=spawn('/usr/bin/psql',['-X','-h',socket,'-p','55483','-U',login,'-d','realm8_local','-Aqt','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose']);let out='',err='';
    p.stdout.on('data',b=>out+=b);p.stderr.on('data',b=>err+=b);p.on('error',reject);p.on('close',c=>c?reject(Error(err)):resolve(out.trim()));p.stdin.end(pre+text+(role?';COMMIT;':''));});
}
const val=async(s,options)=>JSON.parse((await sql(s,options)).split('\n').at(-1));
const denied=(f,re=/42501/)=>assert.rejects(f,re);
async function test(name,f){const start=Date.now();await f();checks.push({name,milliseconds:Date.now()-start});console.log('PASS '+name);}
const world=structuredClone(initialRealm());delete world.rewards;delete world.xp;delete world.village.stock.coins;
async function projections(owner,label,zone='UTC'){
  await sql(`INSERT INTO auth.users VALUES(${q(owner)}) ON CONFLICT DO NOTHING; INSERT INTO realm_source.ingress(owner) VALUES(${q(owner)}) ON CONFLICT DO NOTHING;`);
  const ids={strict:uuid(label+':strict'),reported:uuid(label+':reported')};
  for(const [variant,id] of Object.entries(ids))await sql(`BEGIN;SET LOCAL ROLE realm8_engine;
    INSERT INTO realm8.accounts(owner,login_name,zone,cutover) VALUES(${q(id)},${q('shadow_'+id.replaceAll('-',''))},${q(zone)},'2000-01-01');
    INSERT INTO realm8.state(owner,opening,opening_xp,wallet,xp,world,policy,baseline,baseline_digest) VALUES(${q(id)},0,0,0,0,${j(world)},'pilot-1','{"synthetic":true}','synthetic-empty');
    INSERT INTO realm_shadow.projections(id,source_owner,variant) VALUES(${q(id)},${q(owner)},${q(variant)});
    SELECT realm8.audit(${q(id)},'shadow-empty','{}');COMMIT;`);
  stats.syntheticAccounts++;return ids;
}
async function insert(stream){
  let text='BEGIN;';
  for(const e of stream.events){const {ever,...event}=e; text+=`INSERT INTO realm_source.events SELECT * FROM jsonb_populate_record(NULL::realm_source.events,${j(event)});INSERT INTO realm_source.outbox VALUES(${q(e.owner)},${e.seq});`;
    const evidence=stream.evidence.get(e.seq);if(evidence)text+=`INSERT INTO realm_source.shadow_focus_evidence SELECT * FROM jsonb_populate_record(NULL::realm_source.shadow_focus_evidence,${j(evidence)});`;
  }
  text+=`UPDATE realm_source.ingress SET seq=${stream.events.length} WHERE owner=${q(stream.owner)};COMMIT;`;await sql(text);
}
const deliver=owner=>val(`SELECT realm_source.drain(${q(owner)},100)`,{role:'realm_source_worker'});
const run=(id,batch=32)=>val(`SELECT realm_shadow.run(${q(id)},${batch})`,{role:'realm_shadow_worker'});
const diagnostic=id=>val(`SELECT realm_shadow.diagnostics(${q(id)})`,{role:'realm_shadow_worker'});
const summarySQL=id=>`SELECT (realm8.snapshot(${q(id)})-ARRAY['version','revision','world','legacy'])||jsonb_build_object(
 'entitlements',(SELECT coalesce(jsonb_agg(jsonb_build_object('key',key,'coins',coins,'xp',xp,'active',active,'day',day,'week',week) ORDER BY key),'[]') FROM realm8.entitlements WHERE owner=${q(id)}),
 'periods',(SELECT coalesce(jsonb_agg(jsonb_build_object('kind',kind,'day',day,'units',units,'tasks',tasks,'tips',tips) ORDER BY kind,day),'[]') FROM realm8.periods WHERE owner=${q(id)}))`;
const normalized=x=>({...x,entitlements:x.entitlements.sort((a,b)=>a.key.localeCompare(b.key,'en')),periods:x.periods.sort((a,b)=>(a.kind+a.day).localeCompare(b.kind+b.day,'en'))});
async function compare(stream,ids,zone='UTC',spends=new Map()){
  while(await deliver(stream.owner)<stream.events.length){}
  const oracles=Object.fromEntries(Object.keys(ids).map(v=>[v,new ShadowOracle(v,zone)]));
  // Each event commits separately; read the exact projection after every event, even in a batched transport.
  for(let from=0;from<stream.events.length;from+=32){
    let text='';
    for(const e of stream.events.slice(from,from+32))for(const id of Object.values(ids)){
      text+=`SELECT realm_shadow.run(${q(id)},1);`;
      if(spends.has(e.seq))text+=spendSQL(id,spends.get(e.seq));
      text+=summarySQL(id)+';';
    }
    const output=(await sql(text)).split('\n').filter(Boolean).map(JSON.parse);let at=0;
    for(const e of stream.events.slice(from,from+32))for(const [variant,id] of Object.entries(ids)){
      const ack=output[at++];assert.equal(ack.cursor,e.seq,JSON.stringify(ack));assert.equal(ack.processed,1);
      const oracle=oracles[variant];oracle.event(e,stream.evidence.get(e.seq));if(spends.has(e.seq))oracle.spend(Math.min(oracle.wallet,spends.get(e.seq)));
      const actual=normalized(output[at++]);assert.deepEqual(actual,oracle.comparable(),`${variant} event ${e.seq} ${e.kind}/${e.transition}`);stats.oracleComparisons++;
    }
  }
  return oracles;
}
function spendSQL(id,amount){return `BEGIN;SELECT 1 WHERE false;UPDATE realm8.state SET wallet=wallet-least(wallet,${amount}),spent=spent+least(wallet,${amount}),revision=revision+1 WHERE owner=${q(id)};DO $spend$ BEGIN PERFORM realm8.audit(${q(id)},'synthetic-notional-spend',jsonb_build_object('maximum',${amount}));END $spend$;COMMIT;`;}
await sql(`INSERT INTO realm_source.tip_catalog SELECT jsonb_array_elements_text(${j(tips.map(x=>x.id))});INSERT INTO realm8.tip_catalog SELECT jsonb_array_elements_text(${j(tips.map(x=>x.id))});`);

await test('Private roles, FORCE RLS, no spend/activation or source mutation privileges',async()=>{
  assert.equal(await sql('SHOW listen_addresses'),'');
  assert.equal(await sql("SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='realm_shadow' AND c.relkind='r' AND NOT(c.relrowsecurity AND c.relforcerowsecurity)"),'0');
  assert.equal(await sql("SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace,LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a WHERE n.nspname='realm_shadow' AND a.grantee=0 AND a.privilege_type='EXECUTE'"),'0');
  const o=uuid('security'),ids=await projections(o,'security');
  for(const role of ['anon','authenticated','realm_source_worker'])await denied(()=>sql(`SELECT realm_shadow.run(${q(ids.strict)},1)`,{role,owner:o}));
  for(const statement of ['SELECT * FROM realm8.state','SELECT * FROM realm_shadow.receipts','SELECT * FROM realm_source.events',`SELECT realm_shadow.resume(${q(ids.strict)})`,`SELECT realm8_api.command(${q(uuid('request'))},0,'supply','{"id":"wood"}')`])await denied(()=>sql(statement,{role:'realm_shadow_worker'}));
  await denied(()=>sql(`UPDATE realm_source.ingress SET seq=9 WHERE owner=${q(o)}`,{role:'realm_shadow_worker'}));
  await denied(()=>sql(`SET ROLE realm8_engine`,{role:'realm_shadow_worker'}));
  const anchor=await sql(`SELECT realm_shadow.anchor(${q(uuid('parent-reference'))})`);
  assert(anchor.startsWith('focus-parent:'));
  await denied(()=>sql(`SELECT realm8.apply_event(${q(ids.strict)},'task',${j({id:anchor})},'2026-01-01')`),/22P02/);
  assert.equal(await sql("SELECT count(*) FROM pg_roles WHERE rolname LIKE 'shadow_%' AND rolcanlogin AND rolname<>'shadow_worker_login'"),'0');
});

await test('Task/tip/focus identities, clipped and zero grants, support corrections and exact restoration',async()=>{
  const s=new Stream('deterministic');const ids=await projections(s.owner,'deterministic');
  let at=Date.parse('2026-03-02T08:00:00Z');const time=()=>new Date(at+=600000).toISOString();
  s.task('a',time());s.task('b',time());s.task('c',time());s.task('d',time());
  const t=s.task('open',time(),false);const f=s.focus('focus-a',t,time(),1500,{start:'2026-03-02T08:00:00Z'});
  s.tip('tip-a',tips[0].id,time());s.tip('tip-b',tips[1].id,time());
  s.task('a',time(),false);s.task('b',time(),false);s.correctFocus(f,time(),0);s.tip('tip-a',tips[0].id,time(),{active:false});
  at=Date.parse('2026-03-03T08:00:00Z');s.task('donor',time());s.task('a',time(),true);s.task('donor',time(),false);
  s.task('b',time(),true);s.correctFocus(f,time(),1500);s.tip('tip-a',tips[0].id,time());
  for(let n=0;n<4;n++){s.task('a',time(),false);s.task('a',time(),true);}
  s.task('historical',time(),true,{provenance:'import'});s.task('historical',time(),false);s.task('historical',time(),true);
  s.task('import-open',time(),false,{provenance:'import'});s.task('import-open',time(),true);
  s.task('deleted-open',time(),false);s.task('deleted-open',time(),false,{archive:true});s.task('deleted-open',time(),true);
  s.task('a',time(),true,{archive:true});s.correctFocus(f,time(),1500,{archive:true});
  await insert(s);const models=await compare(s,ids,'UTC',new Map([[8,999],[13,3]]));
  assert([...models.strict.claims.values()].some(c=>c.coins===0));
  assert.equal(models.strict.claims.has('task:'+uuid('historical')),false);
  assert.equal(models.strict.claims.has('task:'+uuid('import-open')),true);
  assert.equal(models.strict.claims.has('task:'+uuid('deleted-open')),false);
  assert.equal((await run(ids.strict)).processed,0);assert.equal((await diagnostic(ids.strict)).pending,0);
  for(const id of Object.values(ids)){
    const replay=new Replay();for(;;){const page=await auditPage(id,replay.revision);if(!page.length)break;replay.page(page);}
    assert.deepEqual([...replay.rows].sort(),await liveRows(id));
    assert.deepEqual(replay.state,await val(`SELECT realm8.snapshot(${q(id)})`));
  }
});

await test('Focus comparison on identical online, offline, delayed, overlapping and legacy streams',async()=>{
  const cases=[
    ['online',{}],['offline-start',{server:false}],['lost-confirmation',{serverStart:'2026-05-04T08:00:00Z',start:'2026-05-04T08:00:00Z',end:'2026-05-04T08:02:00Z'}],
    ['twelve-hour-disconnect',{serverStart:'2026-05-03T08:00:00Z',start:'2026-05-03T08:00:00Z',end:'2026-05-03T08:02:00Z'}],
    ['bounded-fabrication',{server:false}],['future-end',{server:false,start:'2026-05-05T08:00:00Z',end:'2026-05-05T08:02:00Z'}],
    ['older-than-seven-days',{server:false,start:'2026-04-20T08:00:00Z',end:'2026-04-20T08:02:00Z'}],['historical-import',{provenance:'import'}],['old-client',{provenance:'legacy_unverified'}]
  ];
  for(const [name,options] of cases){const s=new Stream('focus-'+name),ids=await projections(s.owner,'focus-'+name);
    const task=s.task(name+'-parent','2026-05-02T08:00:00Z',false);
    s.focus(name+'-session',task,'2026-05-04T09:00:00Z',120,options);await insert(s);const result=await compare(s,ids);
    comparisons.push({scenario:name,strictCoins:result.strict.wallet,reportedCoins:result.reported.wallet,strictXP:result.strict.xp,reportedXP:result.reported.xp});
  }
  const s=new Stream('overlap'),ids=await projections(s.owner,'overlap');const task=s.task('overlap-parent','2026-05-04T08:00:00Z',false);
  const first=s.focus('first',task,'2026-05-04T08:02:00Z',120);
  s.focus('overlap-two',task,'2026-05-04T08:03:00Z',120);
  s.focus('adjacent',task,'2026-05-04T08:04:00Z',120);
  s.correctFocus(first,'2026-05-04T08:05:00Z',0);
  s.focus('reclaim',task,'2026-05-04T08:06:00Z',120,{server:false,start:'2026-05-04T08:00:00Z',end:'2026-05-04T08:02:00Z'});
  await insert(s);const r=await compare(s,ids);for(const m of Object.values(r))assert.equal([...m.sources.values()].filter(f=>f.kind==='focus'&&f.eligible).length,2);
});

await test('Acceptance-day attribution, midnight/Monday/DST, delayed workers and all seven two-minute days',async()=>{
  for(const zone of ['UTC','Europe/Belgrade','America/New_York']){
    const s=new Stream('time-'+zone),ids=await projections(s.owner,'time-'+zone,zone);const task=s.task('time-'+zone,'2026-03-01T12:00:00Z',false);
    for(const [n,time] of ['2026-03-02T00:01:00Z','2026-03-08T06:59:00Z','2026-03-08T07:02:00Z','2026-03-29T00:59:00Z','2026-03-29T01:02:00Z','2026-10-25T00:59:00Z','2026-10-25T01:02:00Z','2026-11-01T05:59:00Z','2026-11-01T06:02:00Z'].entries())s.focus(zone+n,task,time,120);
    await insert(s);await compare(s,ids,zone);
  }
  assert.deepEqual(periods('2026-03-01T23:01:00Z','Europe/Belgrade'),{day:'2026-03-02',week:'2026-03-02'});
  const s=new Stream('seven-days'),ids=await projections(s.owner,'seven-days');const task=s.task('seven-parent','2026-06-01T07:00:00Z',false);
  for(let n=1;n<=7;n++)s.focus('seven-'+n,task,`2026-06-0${n}T08:00:00Z`,120);
  await insert(s);const r=await compare(s,ids);assert.equal(r.strict.wallet,40);assert.equal([...r.strict.claims].filter(([k])=>k.startsWith('focus:')).length,7);
});

await test('Deterministic randomized multiweek corrections, gross budgets, donor reversal and partial settlement',async()=>{
  const s=new Stream('random'),ids=await projections(s.owner,'random');let seed=0x8b3001;
  const rand=n=>{seed^=seed<<13;seed^=seed>>>17;seed^=seed<<5;return (seed>>>0)%n;};
  const taskIds=[],focusIds=[],tipIds=[];let t=Date.parse('2026-01-05T08:00:00Z');const spends=new Map();
  for(let n=0;n<480;n++){
    t+=rand(9)===0?86400000:1800000;const time=new Date(t).toISOString(),choice=rand(7);
    if(choice<=1||!taskIds.length){const label='random-task-'+n;taskIds.push(label);s.task(label,time,true);}
    else if(choice===2){const label=taskIds[rand(taskIds.length)],old=s.sources.get('task:'+uuid(label));s.task(label,time,!old.fact.active,{provenance:rand(3)?'api_v1':'legacy_unverified'});}
    else if(choice===3){focusIds.push(s.focus('random-focus-'+n,uuid(taskIds[rand(taskIds.length)]),time,[60,120,480,900,1500][rand(5)],{server:rand(3)!==0}));}
    else if(choice===4&&focusIds.length){const id=focusIds[rand(focusIds.length)],old=s.sources.get('focus:'+id);s.correctFocus(id,time,old.fact.active?0:old.fact.original.maximumSeconds);}
    else if(choice===5||!tipIds.length){const id='random-tip-'+n,cat=tips[rand(5)].id;tipIds.push([id,cat]);s.tip(id,cat,time);}
    else{const [id,cat]=tipIds[rand(tipIds.length)];s.tip(id,cat,time,{active:!s.sources.get('tip:'+id).fact.active});}
    if(n%19===0)spends.set(s.events.length,100000);
  }
  await insert(s);await compare(s,ids,'UTC',spends);
});

await test('Competing activity order, exhausted weekly budgets, original zero awards and threshold aggregation',async()=>{
  for(const order of [['task','focus','tip'],['focus','tip','task'],['tip','task','focus']]){
    const label=order.join('-'),s=new Stream('order-'+label),ids=await projections(s.owner,'order-'+label);
    const parent=s.task(label+'-parent','2026-06-01T06:00:00Z',false);
    for(let day=1;day<=7;day++){
      let t=Date.parse(`2026-06-0${day}T08:00:00Z`);const time=()=>new Date(t+=1800000).toISOString();
      for(const kind of order){
        if(kind==='task')for(let n=0;n<4;n++)s.task(`${label}-${day}-${n}`,time());
        if(kind==='focus')for(const [n,seconds] of [60,60,480,900].entries())s.focus(`${label}-f${day}-${n}`,parent,time(),seconds);
        if(kind==='tip')s.tip(`${label}-tip${day}`,tips[(day-1)%5].id,time());
      }
    }
    // Corrections after exhaustion cannot replenish either gross budget or upgrade a zero grant.
    s.task(`${label}-7-0`,'2026-06-07T23:00:00Z',false);s.task(`${label}-7-0`,'2026-06-08T08:00:00Z',true);
    await insert(s);const r=await compare(s,ids);
    for(const model of Object.values(r)){
      assert.equal(model.period('week','2026-06-01').units,40);assert.equal(model.wallet,80);
      assert.equal(model.claims.get('task:'+uuid(`${label}-7-0`)).coins,0);
      assert.equal(model.periods.has('week:2026-06-08'),false);
    }
  }
});

let requestNumber=0;
const now=()=>new Date().toISOString();
const task=(owner,label,status='next')=>({id:uuid(label),ownerId:owner,title:'Synthetic task',notes:'',difficulty:1,urgency:0,importance:0,deadline:null,minutes:5,status,previousStatus:'next',rank:0,completedAt:status==='done'?now():null,createdAt:now(),updatedAt:now(),subtasks:[]});
const sourceWrite=(owner,kind,action,payload,request=uuid('transport-'+requestNumber++),claim=owner)=>val(`SELECT realm_source_api.write_v1(${q(owner)},${q(request)},${q(kind)},${q(action)},${j(payload)})`,{role:'authenticated',owner:claim});
const sourceRead=owner=>val(`SELECT realm_source_api.read_v1(${q(owner)})`,{role:'authenticated',owner});
async function save(owner,tasks,imports=[],request,expected){expected??=(await sourceRead(owner)).tasks.revision;return sourceWrite(owner,'task','save',{tasks,imports,expected},request);}
async function actualStream(owner){
  const events=await val(`SELECT coalesce(jsonb_agg(to_jsonb(e) ORDER BY seq),'[]') FROM realm_source.events e WHERE owner=${q(owner)}`);
  const evidence=await val(`SELECT coalesce(jsonb_agg(to_jsonb(e)),'[]') FROM realm_source.shadow_focus_evidence e WHERE owner=${q(owner)}`);
  return {owner,events,evidence:new Map(evidence.map(e=>[e.seq,e]))};
}
await test('Actual versioned APIs: source saving independent of scoring, exact retries and ownership switching',async()=>{
  const owner=uuid('api'),ids=await projections(owner,'api'),other=uuid('api-other');await projections(other,'api-other');
  const a=task(owner,'api-a'),imported=task(owner,'api-import-done','done'),openImport=task(owner,'api-import-open');
  await save(owner,[a,imported,openImport],[imported.id,openImport.id]);
  assert.equal((await run(ids.strict)).processed,0);assert.equal((await diagnostic(ids.strict)).pending,3);
  assert.equal((await val(summarySQL(ids.strict))).wallet,0);
  const entry={user_id:owner,id:uuid('api-focus'),session_id:uuid('api-focus'),task_id:a.id,subtask_id:null,started_at:new Date(Date.now()-120000).toISOString(),ended_at:now(),focused_seconds:120,chosen_minutes:2,outcome:'task',created_at:now()};
  const req=uuid('api-focus-request'),ack=await sourceWrite(owner,'focus','confirm',{entry},req);
  assert.deepEqual(await sourceWrite(owner,'focus','confirm',{entry},req),ack);
  await denied(()=>sourceWrite(owner,'focus','confirm',{entry:{...entry,focused_seconds:121}},req),/22023/);
  assert.equal((await sourceRead(owner)).tasks.tasks.find(t=>t.id===a.id).status,'next');
  const timed={...entry,id:uuid('api-timed'),session_id:uuid('api-timed')};
  // Synthetic clock fixture exercises strict admission without a two-minute test sleep.
  await sql(`INSERT INTO realm_source.starts VALUES(${q(owner)},${q(timed.id)},${q(a.id)},clock_timestamp()-interval '180 seconds')`);
  await sourceWrite(owner,'focus','confirm',{entry:timed});
  a.status='done';a.completedAt=now();openImport.status='done';openImport.completedAt=now();await save(owner,[a,imported,openImport]);
  const n=(await actualStream(owner)).events.length;a.title='Changed synthetic title';a.rank=9;await save(owner,[openImport,imported,a]);await save(owner,[openImport,imported,a]);assert.equal((await actualStream(owner)).events.length,n);
  await sql(`UPDATE public.user_tasks SET status='next',completed_at=NULL WHERE user_id=${q(owner)} AND id=${q(a.id)}`,{role:'authenticated',owner});
  await sql(`UPDATE public.user_tasks SET status='done',completed_at=clock_timestamp() WHERE user_id=${q(owner)} AND id=${q(a.id)}`,{role:'authenticated',owner});
  const tipId='api-tip';await sourceWrite(owner,'tip','practice',{entries:[{id:tipId,tip:tips[0].id,completedAt:now()}]});
  await sourceWrite(owner,'tip','undo',{id:tipId,version:1});await sourceWrite(owner,'tip','restore',{id:tipId,version:2});
  await denied(()=>sourceWrite(owner,'task','save',{expected:0,tasks:[],imports:[]},uuid('switch'),other));
  assert.equal(await sql(`SELECT count(*) FROM public.user_tasks WHERE user_id=${q(owner)}`,{role:'authenticated',owner:other}),'0');
  const before=(await actualStream(owner)).events.length;
  await sql(`INSERT INTO shadow_test.faults VALUES(${q(owner)},'capture')`);
  const failed=task(owner,'capture-failed','done'),failedRequest=uuid('capture-failed-request');await denied(()=>save(owner,[a,imported,openImport,failed],[],failedRequest),/P0001/);
  assert.equal((await actualStream(owner)).events.length,before);assert.equal((await sourceRead(owner)).tasks.tasks.some(t=>t.id===failed.id),false);
  await sql(`DELETE FROM shadow_test.faults WHERE owner=${q(owner)}`);
  await deliver(owner);await sql(`INSERT INTO shadow_test.faults VALUES(${q(ids.strict)},'worker')`);
  assert.equal((await run(ids.strict)).failedSequence,1);
  // A failed scorer does not hold source locks or prevent this genuine source API retry.
  await save(owner,[a,imported,openImport,failed],[],failedRequest);
  assert.equal((await sourceRead(owner)).tasks.tasks.some(t=>t.id===failed.id),true);
  await sql(`DELETE FROM shadow_test.faults WHERE owner=${q(ids.strict)};SELECT realm_shadow.resume(${q(ids.strict)})`);
  await compare(await actualStream(owner),ids);
  assert.equal((await val(summarySQL(ids.strict))).entitlements.some(e=>e.key==='task:'+imported.id),false);
});

await test('Concurrent source devices, CAS bulk updates, identical and changed retries; concurrent workers',async()=>{
  const owner=uuid('concurrency'),ids=await projections(owner,'concurrency');
  const a=task(owner,'concurrent-a'),b=task(owner,'concurrent-b');await save(owner,[a,b]);
  a.status='done';a.completedAt=now();b.status='done';b.completedAt=now();
  const outcomes=await Promise.allSettled([save(owner,[a,b],[],uuid('device-a'),1),save(owner,[a,b],[],uuid('device-b'),1)]);stats.concurrentCalls+=2;
  assert.equal(outcomes.filter(x=>x.status==='fulfilled').length,1);assert.match(outcomes.find(x=>x.status==='rejected').reason.message,/PT409/);
  const payload={entries:[{id:'concurrent-tip',tip:tips[0].id,completedAt:now()}]},req=uuid('same-retry');
  const retry=await Promise.all(Array.from({length:6},()=>sourceWrite(owner,'tip','practice',payload,req)));stats.concurrentCalls+=6;
  assert(retry.every(x=>JSON.stringify(x)===JSON.stringify(retry[0])));
  await denied(()=>sourceWrite(owner,'tip','practice',{entries:[]},req),/22023/);
  const stream=await actualStream(owner);await Promise.all(Array.from({length:4},()=>deliver(owner)));stats.concurrentCalls+=4;
  const replies=await Promise.all(Array.from({length:12},()=>run(ids.strict,1)));stats.concurrentCalls+=12;
  assert.equal(replies.reduce((n,r)=>n+r.processed,0),stream.events.length);
  const oracle=new ShadowOracle();for(const e of stream.events)oracle.event(e,stream.evidence.get(e.seq));
  assert.deepEqual(normalized(await val(summarySQL(ids.strict))),oracle.comparable());
  assert.equal(Number(await sql(`SELECT count(*) FROM realm_shadow.receipts WHERE projection=${q(ids.strict)}`)),stream.events.length);
  assert.equal((await diagnostic(ids.strict)).attempts,0);
  const live=await Promise.all([
    ...Array.from({length:8},(_,n)=>sourceWrite(owner,'tip','practice',{entries:[{id:'live-'+n,tip:tips[n%3].id,completedAt:now()}]})),
    ...Array.from({length:8},()=>run(ids.reported,1))
  ]);stats.concurrentCalls+=live.length;
  const final=await actualStream(owner);while(await deliver(owner)<final.events.length){}while((await run(ids.reported)).processed){}
  const otherOracle=new ShadowOracle('reported');for(const e of final.events)otherOracle.event(e,final.evidence.get(e.seq));
  assert.deepEqual(normalized(await val(summarySQL(ids.reported))),otherOracle.comparable());
});

await test('Worker failures never undo sources; poison pauses in order, preserves evidence and resumes safely',async()=>{
  const s=new Stream('failure'),ids=await projections(s.owner,'failure');for(let n=0;n<5;n++)s.task('failure-'+n,`2026-07-0${n+1}T08:00:00Z`);
  await insert(s);await deliver(s.owner);await sql(`INSERT INTO shadow_test.faults VALUES(${q(ids.strict)},'worker')`);
  for(let n=1;n<=3;n++){const r=await run(ids.strict);assert.equal(r.cursor,0);assert.equal(r.failedSequence,1);assert.equal((await diagnostic(ids.strict)).attempts,n);}
  assert.equal((await run(ids.strict)).paused,true);assert.equal(await sql(`SELECT count(*) FROM realm_shadow.failures WHERE projection=${q(ids.strict)}`),'3');
  assert.equal(await sql(`SELECT count(*) FROM realm_source.events WHERE owner=${q(s.owner)}`),'5');
  assert.equal((await val(summarySQL(ids.strict))).wallet,0);assert.equal(await sql(`SELECT count(*) FROM realm8.audit_headers WHERE owner=${q(ids.strict)}`),'1');
  assert.equal((await run(ids.reported)).cursor,5); // Independent projection/account work is not stalled.
  await sql(`DELETE FROM shadow_test.faults WHERE owner=${q(ids.strict)};SELECT realm_shadow.resume(${q(ids.strict)})`);
  assert.equal((await run(ids.strict)).cursor,5);assert.equal(await sql(`SELECT count(*) FROM realm_shadow.failures WHERE projection=${q(ids.strict)}`),'3');
  assert.equal(await sql(`SELECT count(*) FROM realm_shadow.maintenance WHERE projection=${q(ids.strict)}`),'1');
  assert.deepEqual(normalized(await val(summarySQL(ids.strict))),normalized(await val(summarySQL(ids.reported))));
  const poison=new Stream('unsupported'),pids=await projections(poison.owner,'unsupported');poison.emit('unknown',uuid('unknown'),{eligible:false,active:false,deleted:false,original:{},current:{}},'2026-07-01','created');poison.task('after-poison','2026-07-02');
  await insert(poison);await deliver(poison.owner);for(let n=0;n<3;n++)await run(pids.strict);
  const d=await diagnostic(pids.strict);assert.equal(d.cursor,0);assert.equal(d.pending,2);assert.equal(d.lastFailure.code,'22023');assert.equal(d.paused,true);
  // Unsupported evidence remains intact. A reviewed handler upgrade is required; never skip it.
});

await test('Rollback, response loss and actual backend termination leave atomic retryable effects',async()=>{
  const s=new Stream('restart'),ids=await projections(s.owner,'restart');s.task('restart-task','2026-08-01');await insert(s);await deliver(s.owner);
  await sql(`BEGIN;SELECT realm_shadow.run(${q(ids.strict)},1);ROLLBACK;`);assert.equal((await diagnostic(ids.strict)).cursor,0);
  await sql(`INSERT INTO shadow_test.faults VALUES(${q(ids.strict)},'sleep')`);
  const interrupted=sql(`SET application_name='shadow-interruption-test';SET ROLE realm_shadow_worker;SELECT realm_shadow.run(${q(ids.strict)},1)`,{role:'realm_shadow_worker'}).then(()=>({ok:true}),error=>({error}));
  let pid;for(let n=0;n<80&&!pid;n++){pid=await sql("SELECT pid FROM pg_stat_activity WHERE application_name='shadow-interruption-test' AND wait_event='PgSleep'");if(!pid)await new Promise(r=>setTimeout(r,25));}
  assert(pid,'Worker reached the transactional interruption point');await sql(`SELECT pg_terminate_backend(${Number(pid)})`);assert((await interrupted).error);
  assert.equal((await diagnostic(ids.strict)).cursor,0);assert.equal((await val(summarySQL(ids.strict))).wallet,0);
  await sql(`DELETE FROM shadow_test.faults WHERE owner=${q(ids.strict)}`);
  await run(ids.strict); // Discard this successful response, then simulate transport retry.
  assert.equal((await run(ids.strict)).processed,0);assert.equal(await sql(`SELECT count(*) FROM realm_shadow.receipts WHERE projection=${q(ids.strict)}`),'1');
  assert.equal((await val(summarySQL(ids.strict))).wallet,20);
});

await test('Projection drift freezes scoring; reconstruction identifies and repairs the local test corruption',async()=>{
  const s=new Stream('drift'),ids=await projections(s.owner,'drift');s.task('drift-task','2026-08-01');s.task('drift-next','2026-08-02');await insert(s);await deliver(s.owner);await run(ids.strict,1);
  // Corrupt a bounded world field without violating wallet conservation, as an operator fault simulation.
  const before=await val(`SELECT realm8.snapshot(${q(ids.strict)})`);
  await sql(`UPDATE realm8.state SET world=jsonb_set(world,'{village,stock,wood}','999') WHERE owner=${q(ids.strict)}`);
  assert.equal((await diagnostic(ids.strict)).drift,true);assert.equal((await run(ids.strict)).code,'23514');assert.equal((await diagnostic(ids.strict)).cursor,1);
  const headers=await auditPage(ids.strict,-1);const rebuilt=recover(headers);assert.deepEqual(rebuilt.state,before);
  await sql(`UPDATE realm8.state SET world=${j(rebuilt.state.world)} WHERE owner=${q(ids.strict)};SELECT realm_shadow.resume(${q(ids.strict)})`);
  assert.equal((await run(ids.strict)).cursor,2);assert.equal((await diagnostic(ids.strict)).drift,false);
});

async function auditPage(id,after){return val(`SELECT coalesce(jsonb_agg(to_jsonb(h)||jsonb_build_object('rows',(SELECT coalesce(jsonb_agg(to_jsonb(r)-ARRAY['owner','revision'] ORDER BY entity,key),'[]') FROM realm8.audit_rows r WHERE r.owner=h.owner AND r.revision=h.revision)) ORDER BY h.revision),'[]') FROM (SELECT * FROM realm8.audit_headers WHERE owner=${q(id)} AND revision>${after} ORDER BY revision LIMIT 16) h`);}
async function liveRows(id){
  const keys={facts:"jsonb_build_array(kind,key)",periods:"jsonb_build_array(kind,day::text)",entitlements:"jsonb_build_array(key)",cycles:"jsonb_build_array(key,cycle::text)",allocations:"jsonb_build_array(donor,target,cycle::text)"};
  const union=Object.entries(keys).map(([table,key])=>`SELECT ${q(table)} AS entity,(${key})::text AS key,to_jsonb(t)-'owner' AS value FROM realm8.${table} t WHERE owner=${q(id)}`).join(' UNION ALL ');
  const rows=await val(`SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]') FROM (${union}) x`);return rows.map(r=>[r.entity+'\0'+r.key,r.value]).sort();
}
async function checkpoint(id){await sql(`SELECT realm8.checkpoint(${q(id)})`);return val(`SELECT to_jsonb(c)||jsonb_build_object('rows',(SELECT jsonb_agg(to_jsonb(r)-ARRAY['owner','revision'] ORDER BY entity,key) FROM realm8.checkpoint_rows r WHERE r.owner=c.owner AND r.revision=c.revision)) FROM realm8.checkpoints c WHERE owner=${q(id)} ORDER BY revision DESC LIMIT 1`);}
await test('Large history, bounded pages/checkpoints, digest tampering and complete deterministic reconstruction',async()=>{
  const s=new Stream('large-history'),ids=await projections(s.owner,'large-history');let time=Date.parse('2026-01-01T08:00:00Z');
  for(let n=0;n<1250;n++){s.task('large-'+n,new Date(time+=3600000),false);s.task('large-'+n,new Date(time+=3600000),true);}
  await insert(s);while(await deliver(s.owner)<s.events.length){}
  for(let n=0;n<8;n++)await run(ids.strict,32);const cp=await checkpoint(ids.strict);assert(cp.row_count<=1000);
  while((await run(ids.strict,32)).processed){}
  const before=await diagnostic(ids.strict);await denied(()=>checkpoint(ids.strict),/54000/);assert.deepEqual(await diagnostic(ids.strict),before);
  const manifest=await val(`SELECT jsonb_build_object('owner',owner,'hash',hash,'revision',revision) FROM realm8.audit_headers WHERE owner=${q(ids.strict)} ORDER BY revision DESC LIMIT 1`);
  const replay=new Replay(),tail=new Replay(cp),oracle=new ShadowOracle();let pages=0,maxRows=0;
  for(;;){const page=await auditPage(ids.strict,replay.revision);if(!page.length)break;pages++;replay.page(page);
    for(const h of page){maxRows=Math.max(maxRows,h.row_count);if(h.kind==='shadow-event'){const e=s.events[h.state.cursor-1];oracle.event(e,s.evidence.get(e.seq));assert.equal(h.state.wallet,oracle.wallet);assert.equal(h.state.xp,oracle.xp);assert.equal(h.state.adjustment,oracle.debt);stats.oracleComparisons++;}}
  }
  for(;;){const page=await auditPage(ids.strict,tail.revision);if(!page.length)break;tail.page(page);}
  replay.finish(manifest);tail.finish(manifest);assert.deepEqual(replay.state,tail.state);assert.deepEqual([...replay.rows].sort(),[...tail.rows].sort());
  assert.deepEqual(replay.state,await val(`SELECT realm8.snapshot(${q(ids.strict)})`));assert.deepEqual(normalized(await val(summarySQL(ids.strict))),oracle.comparable());
  const actualRows=await val(`SELECT jsonb_agg(jsonb_build_object('entity',entity,'key',key,'value',value) ORDER BY entity,key) FROM (SELECT DISTINCT ON(entity,key) entity,key,value FROM realm8.audit_rows WHERE owner=${q(ids.strict)} ORDER BY entity,key,revision DESC) x`);
  assert.deepEqual([...replay.rows].sort(),actualRows.map(r=>[r.entity+'\0'+r.key,r.value]).sort());
  assert.deepEqual([...replay.rows].sort(),await liveRows(ids.strict));
  const altered=structuredClone(cp);altered.state.wallet++;assert.throws(()=>new Replay(altered),/digest/);
  const page=await auditPage(ids.strict,-1);page[1].input.handler=99;assert.throws(()=>new Replay().page(page),/digest/);
  assert.throws(()=>new Replay().page([page[2]]),/gap/);assert.throws(()=>replay.finish({...manifest,revision:manifest.revision+1}),/manifest/);
  assert.throws(()=>replay.finish({...manifest,owner:ids.reported}),/manifest/);
  const storage=await val(`SELECT jsonb_build_object('sourceBytes',(SELECT sum(pg_column_size(e)) FROM realm_source.events e WHERE owner=${q(s.owner)}),'headerBytes',(SELECT sum(pg_column_size(h)) FROM realm8.audit_headers h WHERE owner=${q(ids.strict)}),'deltaBytes',(SELECT sum(pg_column_size(r)) FROM realm8.audit_rows r WHERE owner=${q(ids.strict)}),'receiptBytes',(SELECT sum(pg_column_size(r)) FROM realm_shadow.receipts r WHERE projection=${q(ids.strict)}),'projectionRows',${replay.rows.size})`);
  largerHistory={events:s.events.length,pages,checkpointRevision:cp.revision,checkpointRows:cp.row_count,maxDeltaRows:maxRows,storage};
});

mkdirSync('docs/design/realm-stage8b3',{recursive:true});
writeFileSync('docs/design/realm-stage8b3/results.json',JSON.stringify({checks,stats,focusComparison:comparisons,largerHistory},null,2)+'\n');
console.log(JSON.stringify(stats));
