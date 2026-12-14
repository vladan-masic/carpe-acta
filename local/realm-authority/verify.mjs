import './loader.mjs';
import { Oracle } from './oracle.mjs';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { writeFileSync } from 'node:fs';
import { userInfo } from 'node:os';
import * as model from '../../src/realm/model.ts';
import { activities } from '../../src/realm/rewards.ts';
import { parseRealm } from '../../src/realm/persistence.ts';
import { researchCatalog, destinations, contracts } from '../../src/realm/catalog.ts';
import { tips } from '../../src/data/tips.ts';
import { simulateRealm } from '../../tests/helpers/realmSimulation.ts';

// Deliberately fixed local socket/database; does not read any environment/database URL.
const socket = process.argv[2] || '/tmp/carpe-realm8b1-socket';
if (!/^\/tmp\/carpe-realm8b1(?:-socket|\.[A-Za-z0-9]+\/socket)$/.test(socket)) throw Error('Only an isolated Stage 8B.1 local socket is allowed');
const connection = ['-X', '-h', socket, '-p', '55481', '-d', 'realm8_local'];
const q = v => "'" + String(v).replaceAll("'", "''") + "'";
const j = v => q(JSON.stringify(v)) + '::jsonb';
async function sql(statement, user = userInfo().username) {
  return await new Promise((resolve, reject) => {
    const child = spawn('/usr/bin/psql', [...connection, '-U', user, '-Aqt', '-v', 'ON_ERROR_STOP=1', '-v', 'VERBOSITY=verbose'], { stdio: ['pipe', 'pipe', 'pipe'] });
    let out = '', err = '';
    child.stdout.on('data', b => out += b); child.stderr.on('data', b => err += b);
    child.on('error', reject);
    child.on('close', code => code === 0 ? resolve(out.trim()) : reject(new Error(err)));
    child.stdin.end(statement);
  });
}
async function value(statement, user) { return JSON.parse(await sql(statement, user)); }
async function rejects(operation, pattern) { await assert.rejects(operation, pattern); }
const checks = [], owned = [];
let parityCases = 0, parityAllowed = 0, parityDenied = 0;
async function test(name, run) { const start = Date.now(); await run(); checks.push({ name, milliseconds: Date.now() - start }); console.log('PASS ' + name); }
const cutover = '2026-12-14T00:00:00Z';
const when = (day = 0) => new Date(Date.parse(cutover) + day * 86400000 + 12 * 3600000).toISOString();
function legacyRich() { let s = model.initialRealm(); for (const a of activities) s = model.reward(s, { id: a.id, activityId: a.id, action: 'complete' }); return s; }
function world(s) { const x = structuredClone(s); delete x.rewards; delete x.xp; delete x.village.stock.coins; return x; }
class Account {
  async init(state = model.initialRealm(), zone = 'UTC', activate = true) {
    this.id = randomUUID(); this.user = 'r8_' + this.id.replaceAll('-', ''); this.state = state;
    this.envelope = { version: 1, revision: 7, mutationId: randomUUID(), state };
    parseRealm(JSON.stringify(this.envelope)); // Shared full V1 validation before trusted local admission.
    await sql(`CREATE ROLE ${this.user} LOGIN IN ROLE realm8_client;`);
    owned.push(this);
    await sql(`SELECT realm8_api.install_fixture(${q(this.id)},${q(this.user)},${j(this.envelope)},${q(zone)},${q(cutover)});`);
    this.preview = await value('SELECT realm8_api.preview()', this.user);
    this.activationID = randomUUID();
    if (activate) await this.activate();
    return this;
  }
  async activate(id = this.activationID, digest = this.preview.digest) {
    const result = await value(`SELECT realm8_api.activate(${q(id)},7,${q(digest)})`, this.user); this.current = result.state; return result;
  }
  async read() { this.current = await value('SELECT realm8_api.read()', this.user); return this.current; }
  async enqueue(kind, payload, day = 0, id = randomUUID()) {
    await sql(`SELECT realm8_api.enqueue_fixture(${q(this.id)},${q(id)},${q(kind)},${j(payload)},${q(when(day))})`); return id;
  }
  async refresh() { this.current = await value('SELECT realm8_api.refresh()', this.user); return this.current; }
  async event(kind, payload, day = 0, id) { await this.enqueue(kind, payload, day, id); return this.refresh(); }
  async command(action, args, expected = this.current.revision, id = randomUUID()) {
    const result = await value(`SELECT realm8_api.command(${q(id)},${expected},${q(action)},${j(args)})`, this.user); this.current = result.state; return result;
  }
  async fact(kind, id) { return value(`SELECT to_jsonb(f) FROM realm8.facts f WHERE owner=${q(this.id)} AND kind=${q(kind)} AND key=${q(id)}`); }
  async correct(kind, id, setting, day = 0) {
    const f = await this.fact(kind, id);
    return this.event(kind + '_correct', { id, version: f.version, ...(kind === 'focus' ? { seconds: setting } : { active: setting }) }, day);
  }
  async claim(key) { return value(`SELECT to_jsonb(e) FROM realm8.entitlements e WHERE owner=${q(this.id)} AND key=${q(key)}`); }
  async focus(task, seconds, day = 0, offset = 0, id = randomUUID()) {
    const end = new Date(Date.parse(when(day)) - offset * 1000).toISOString();
    const start = new Date(Date.parse(end) - seconds * 1000).toISOString();
    const payload = { id, task, start, end, seconds };
    await this.event('focus', payload, day); return payload;
  }
}
const fresh = (...args) => new Account().init(...args);
async function historical(a, day = 0) { const id = randomUUID(); await a.event('historical_task', { id }, day); return id; }

await sql(`INSERT INTO realm8.tip_catalog(id) SELECT jsonb_array_elements_text(${j(tips.map(t => t.id))}) ON CONFLICT DO NOTHING;`);
await test('Local server, hardened function settings, table RLS and role separation', async () => {
  const config = await value(`SELECT jsonb_build_object('version',current_setting('server_version'),'listen',current_setting('listen_addresses'),'db',current_database())`);
  assert.equal(config.listen, ''); assert.equal(config.db, 'realm8_local');
  assert.equal(await sql(`SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='realm8' AND c.relkind='r' AND NOT(c.relrowsecurity AND c.relforcerowsecurity)`), '0');
  assert.equal(await sql(`SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname IN ('realm8','realm8_api') AND NOT ('search_path=""'=ANY(p.proconfig))`), '0');
  assert.equal(await sql(`SELECT pg_has_role('realm8_client','realm8_engine','MEMBER') OR pg_has_role('realm8_client','realm8_fixture','MEMBER')`), 'f');
  assert.equal(await sql(`SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace, LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a WHERE n.nspname IN ('realm8','realm8_api') AND a.grantee=0 AND a.privilege_type='EXECUTE'`), '0');
});
await test('Exact legacy preservation, immutable recovery, once-only migration, reset/import denial', async () => {
  const s = simulateRealm(true).state; const a = await fresh(s);
  assert.deepEqual(a.current.world, world(s)); assert.equal(a.current.wallet, s.village.stock.coins); assert.equal(a.current.xp, s.xp);
  const recovery = await value('SELECT realm8_api.recovery()', a.user); assert.deepEqual(recovery.original, a.envelope);
  await a.activate(); await rejects(() => a.activate(randomUUID()), /23505/);
  await rejects(() => a.activate(a.activationID, 'changed'), /22023/);
  for (const action of ['reset', 'import', 'reward', 'replace', 'activate']) await rejects(() => a.command(action, { id: 'x' }), /22023/);
  assert.deepEqual((await a.read()).world, world(s));
  const b = await fresh(model.initialRealm(), 'UTC', false);
  await rejects(() => b.activate(randomUUID(), 'stale'), /PT409/);
  const race = await Promise.allSettled([b.activate(randomUUID()), b.activate(randomUUID())]); assert.equal(race.filter(x => x.status === 'fulfilled').length, 1);
  const raw = legacyRich(); raw.village.stock.coins = 0;
  const adjusted = model.reward(raw, { id: randomUUID(), activityId: activities[0].id, action: 'undo' });
  assert(adjusted.rewards.adjustment > 0);
  const c = await fresh(adjusted); assert.equal(c.current.wallet, 0); assert.equal(c.current.adjustment, 0);
  assert.equal((await value('SELECT realm8_api.recovery()', c.user)).original.state.rewards.adjustment, adjusted.rewards.adjustment);
  await rejects(() => sql(`UPDATE realm8.state SET opening=opening+1 WHERE owner=${q(c.id)}`), /23514/);
  await rejects(() => sql(`DELETE FROM realm8.state WHERE owner=${q(c.id)}`), /23514/);
});
await test('Original task rank, housekeeping, reopen/restore and zero entitlement immutability', async () => {
  const a = await fresh(); const ids = Array.from({ length: 4 }, randomUUID);
  for (const id of ids) await a.event('task', { id });
  assert.equal(a.current.wallet, 26); assert.equal(a.current.xp, 13);
  assert.deepEqual(await Promise.all(ids.map(async id => (await a.claim('task:' + id)).coins)), [8,4,2,0]);
  await a.event('archive', { id: ids[0], kind: 'task', version: 1 }); assert.equal(a.current.wallet, 26);
  await a.correct('task', ids[0], false, 7); assert.equal(a.current.wallet, 18);
  await a.event('task', { id: ids[0] }, 7); assert.equal(a.current.wallet, 18); // stale done upsert cannot restore.
  await a.correct('task', ids[0], true, 7); assert.equal(a.current.wallet, 26);
  await a.correct('task', ids[3], false, 7); await a.correct('task', ids[3], true, 7);
  assert.equal((await a.claim('task:' + ids[3])).coins, 0);
  assert.equal(await sql(`SELECT count(*) FROM realm8.entitlements WHERE owner=${q(a.id)} AND key='support:2026-12-21'`), '0');
});
await test('Spent task/support reversal, partial repayment, restoration and repeated cycles', async () => {
  const a = await fresh(); const first = randomUUID(); await a.event('task', { id: first }); // 20
  for (let i=0;i<4;i++) await a.command('supply', { id: 'wood' });
  const assets = a.current.world;
  await a.correct('task', first, false); assert.equal(a.current.wallet, 0); assert.equal(a.current.adjustment, 20);
  const second = randomUUID(); await a.event('task', { id: second }); // 4 original, 2 repay; support restored cancels its 12 debt.
  assert.equal(a.current.wallet, 2); assert.equal(a.current.adjustment, 6);
  await a.correct('task', first, true); assert.equal(a.current.wallet, 4); assert.equal(a.current.adjustment, 0);
  assert.deepEqual(a.current.world, assets);
  for (let i=0;i<12;i++) { await a.correct('task', first, false); await a.correct('task', first, true); }
  assert.equal(a.current.wallet, 4); assert.equal(a.current.spent, 20);
});
await test('Focus aggregate thresholds, no three-day restriction, overlap reservations and corrections', async () => {
  const a = await fresh(); const task = await historical(a); const sessions = [];
  for (let i=0;i<5;i++) sessions.push(await a.focus(task,120,0,i*120));
  assert.equal(a.current.wallet, 20); assert.equal(a.current.xp, 10);
  await a.event('focus', sessions[0]); assert.equal(a.current.wallet, 20);
  const overlap = await a.focus(task,600,0,60); assert.equal(a.current.wallet, 20);
  assert.equal((await a.fact('focus',overlap.id)).eligible,false);
  await a.correct('focus',sessions[0].id,0); assert.equal(a.current.wallet,16);
  await a.correct('focus',sessions[0].id,120); assert.equal(a.current.wallet,20);
  const reuse = await a.focus(task,120,0,0); assert.equal((await a.fact('focus',reuse.id)).eligible,false);
  for(let d=1;d<7;d++) await a.focus(task,120,d);
  assert.equal(a.current.wallet,44); // day 0 8 + six days 4 + support 12
  assert.equal(await sql(`SELECT count(*) FROM realm8.entitlements WHERE owner=${q(a.id)} AND key LIKE 'support:%'`),'1');
  const b = await fresh(); const bt = await historical(b); const bf = await b.focus(bt,1500);
  assert.equal(b.current.wallet,24);
  await b.event('archive',{id:bf.id,kind:'focus',version:1});assert.equal(b.current.wallet,24);
  for(let i=0;i<4;i++) await b.command('supply',{id:'wood'});
  await b.correct('focus',bf.id,60); assert.equal(b.current.wallet,0); assert.equal(b.current.adjustment,20);
  await b.correct('focus',bf.id,1500); assert.equal(b.current.wallet,4); assert.equal(b.current.adjustment,0);
});
await test('Tip identities, undo, exact restore, one/day three/week and catalog validation', async () => {
  const a=await fresh(); const tip=tips[0].id;
  await a.event('tip',{id:'a',tip}); await a.correct('tip','a',false); assert.equal(a.current.wallet,0);
  await a.event('tip',{id:'b',tip},1); assert.equal(a.current.wallet,0);
  await a.event('tip',{id:'c',tip:tips[1].id},1); assert.equal(a.current.wallet,2);
  await a.event('tip',{id:'d',tip:tips[2].id},1); assert.equal(a.current.wallet,2);
  await a.event('tip',{id:'e',tip:tips[2].id},2); await a.event('tip',{id:'f',tip:tips[3].id},3);
  assert.equal(a.current.wallet,4); await a.correct('tip','a',true,3); assert.equal(a.current.wallet,6);
  await a.event('tip',{id:'next-week',tip},7); assert.equal(a.current.wallet,8);
  const b=await fresh(); await b.enqueue('tip',{id:'bad',tip:'not-in-catalog'});
  await rejects(()=>b.refresh(),/22023/); assert.equal((await b.read()).wallet,0);
});
await test('Order-dependent daily allocation, exhausted weekly budget and no cap replenishment', async()=>{
  for(const focusFirst of [false,true]) {
    const a=await fresh(); const task=await historical(a); await a.event('task',{id:randomUUID()});
    const ids=[randomUUID(),randomUUID(),randomUUID()];
    if(focusFirst) { await a.focus(task,1500,1); await a.event('tip',{id:'tip',tip:tips[0].id},1); }
    for(const id of ids) await a.event('task',{id},1);
    if(!focusFirst) { await a.focus(task,1500,1); await a.event('tip',{id:'tip',tip:tips[0].id},1); }
    assert.deepEqual(await Promise.all(ids.map(async id=>(await a.claim('task:'+id)).coins)),focusFirst?[8,2,0]:[8,4,2]);
    assert.equal(await sql(`SELECT units FROM realm8.periods WHERE owner=${q(a.id)} AND kind='day' AND day='2026-12-15'`),'12');
    for(let d=2;d<5;d++) { await a.focus(task,1500,d); for(let i=0;i<3;i++) await a.event('task',{id:randomUUID()},d); }
    assert.equal(a.current.wallet,80); const zero=randomUUID(); await a.event('task',{id:zero},5);
    assert.equal((await a.claim('task:'+zero)).coins,0);
    await a.correct('task',ids[0],false,6); await a.event('task',{id:randomUUID()},6); await a.correct('task',ids[0],true,6);
    assert.equal(a.current.wallet,80);
    await a.correct('task',zero,false,7); await a.correct('task',zero,true,7); assert.equal(a.current.wallet,80);
  }
});
await test('Actual concurrent CAS, identical retries, altered payload and uncertain response recovery', async()=>{
  const a=await fresh(legacyRich()); const requests=[randomUUID(),randomUUID()];
  const results=await Promise.allSettled(requests.map(id=>a.command('supply',{id:'wood'},0,id)));
  assert.equal(results.filter(r=>r.status==='fulfilled').length,1); assert.match(results.find(r=>r.status==='rejected').reason.message,/PT409/);
  const winner=requests[results.findIndex(r=>r.status==='fulfilled')]; await a.command('supply',{id:'wood'},0,winner);
  assert.equal(a.current.wallet,895);
  await rejects(()=>a.command('supply',{id:'stone'},0,winner),/22023/);
  const id=randomUUID(); const same=await Promise.all([a.command('supply',{id:'food'},1,id),a.command('supply',{id:'food'},1,id)]);
  assert.equal(same[0].appliedRevision,2); assert.equal(same[1].appliedRevision,2); assert.equal((await a.read()).wallet,890);
  const eventId=randomUUID(), task=randomUUID();
  await a.enqueue('task',{id:task},0,eventId); // treat first acknowledgment as lost
  await a.enqueue('task',{id:task},0,eventId);
  await rejects(()=>a.enqueue('task',{id:randomUUID()},0,eventId),/22023/);
  await Promise.all([a.refresh(),a.refresh()]); assert.equal((await a.read()).wallet,910);
  await a.event('task',{id:task}); assert.equal(a.current.wallet,910);
});
await test('Owner isolation, private helper denial, raw state injection and immutable records',async()=>{
  const a=await fresh(legacyRich()),b=await fresh();
  assert.equal((await b.read()).wallet,0); assert.equal((await a.read()).wallet,900);
  for(const statement of [
    `SELECT * FROM realm8.state WHERE owner=${q(a.id)}`,
    `UPDATE realm8.state SET wallet=900 WHERE owner=${q(b.id)}`,
    `SELECT realm8.entitle(${q(b.id)},'fraud','2026-12-14','2026-12-14',40)`,
    `SELECT realm8_api.enqueue_fixture(${q(a.id)},${q(randomUUID())},'task','{}',now())`,
    `SET ROLE realm8_engine`,
  ]) await rejects(()=>sql(statement,b.user),/42501/);
  await rejects(()=>a.command('supply',{id:'wood',wallet:999999}),/22023/);
  await rejects(()=>a.command('supply',{id:'coins'}),/22023/);
  await rejects(()=>a.command('build',{id:'__proto__'}),/22023/);
  await rejects(()=>sql(`UPDATE realm8.transactions SET kind='tamper' WHERE owner=${q(a.id)}`),/23514/);
  await rejects(()=>sql(`UPDATE realm8.policy SET day_units=999`),/23514/);
  // Even accidental SELECT grants cannot expose rows: no client RLS policy exists.
  await sql('BEGIN; GRANT USAGE ON SCHEMA realm8 TO realm8_client; GRANT SELECT ON realm8.state TO realm8_client; COMMIT;');
  try { assert.equal(await sql('SELECT count(*) FROM realm8.state',b.user),'0'); }
  finally { await sql('REVOKE SELECT ON realm8.state FROM realm8_client; REVOKE USAGE ON SCHEMA realm8 FROM realm8_client;'); }
});


await test('Concurrent last weekly units, immutable zero grants and original rank order',async()=>{
  const a=await fresh();const task=await historical(a);
  for(let i=0;i<3;i++) await a.event('task',{id:randomUUID()}); // 26 including support
  await a.focus(task,1500,1);await a.event('tip',{id:'t',tip:tips[0].id},1);
  await a.event('task',{id:randomUUID()},1);await a.event('task',{id:randomUUID()},1); // 50
  await a.focus(task,1500,2);await a.event('task',{id:randomUUID()},2); // 70
  await a.event('task',{id:randomUUID()},3);assert.equal(a.current.wallet,78);
  const ids=[randomUUID(),randomUUID()];await Promise.all(ids.map(id=>a.enqueue('task',{id},3)));
  await Promise.all([a.refresh(),a.refresh()]);assert.equal((await a.read()).wallet,80);
  const claims=await Promise.all(ids.map(id=>a.claim('task:'+id)));assert.deepEqual(claims.map(c=>c.coins).sort(),[0,2]);
  const zero=claims.findIndex(c=>c.coins===0);await a.correct('task',ids[zero],false,7);await a.correct('task',ids[zero],true,7);
  assert.equal((await a.claim('task:'+ids[zero])).coins,0);
});
await test('Anonymous identity, forged claims, integer overflow and deferred constraints',async()=>{
  const a=await fresh(legacyRich());
  await sql('DO $$ BEGIN CREATE ROLE r8_unmapped LOGIN IN ROLE realm8_client; EXCEPTION WHEN duplicate_object THEN NULL; END $$;');
  await rejects(()=>value('SELECT realm8_api.read()','r8_unmapped'),/42501/);
  const b=await fresh();
  const forged=await value(`SET request.jwt.claim.sub=${q(a.id)}; SELECT realm8_api.read()`,b.user);assert.equal(forged.wallet,0);
  await rejects(()=>sql(`BEGIN; UPDATE realm8.state SET wallet=wallet+1 WHERE owner=${q(a.id)}; COMMIT;`),/23514/);
  await rejects(()=>sql(`UPDATE realm8.state SET wallet=9007199254740992 WHERE owner=${q(a.id)}`),/23514/);
  const w=world(legacyRich());w.village.stock.wood=Number.MAX_SAFE_INTEGER;
  await rejects(()=>sql(`SELECT realm8.reduce(${j(w)},900,200,'supply','{"id":"wood"}')`),/23514/);
  const malformed=structuredClone(a.envelope);malformed.state.village.stock.coins=901;
  await rejects(()=>sql(`SELECT realm8_api.install_fixture(${q(randomUUID())},'unused',${j(malformed)},'UTC',${q(cutover)})`),/22023/);
  assert.equal((await a.read()).wallet,900);
});
await test('Replay baseline plus ordered economic transactions reproduces wallet, XP and complete world',async()=>{
  const a=await fresh(legacyRich(),'Pacific/Kiritimati');const task=randomUUID();
  await a.event('task',{id:task});await a.command('build',{id:'hall'});await a.command('supply',{id:'food'});
  await a.focus(task,600);await a.command('forest',{id:'survey'});await a.correct('task',task,false);await a.correct('task',task,true);
  const recovery=await value('SELECT realm8_api.recovery()',a.user);
  const b=await fresh(recovery.original.state,recovery.config.zone);
  assert.equal(recovery.config.policy,'pilot-1');assert.equal(recovery.config.zone,'Pacific/Kiritimati');
  for(const tx of recovery.transactions.slice(1)) {
    if(tx.kind==='command') await b.command(tx.input.action,tx.input.args,b.current.revision);
    else {
      const e=tx.input;
      await sql(`SELECT realm8_api.enqueue_fixture(${q(b.id)},${q(randomUUID())},${q(e.kind)},${j(e.payload)},${q(e.acceptedAt)})`);await b.refresh();
    }
    const s=b.current;
    for(const field of ['world','wallet','xp','spent','adjustment','revision','cursor']) assert.deepEqual(s[field],tx.after_state[field]);
  }
  assert.deepEqual(b.current.world,a.current.world);
});

// Pure independent SQL reducer tests. No fixture/source authority is granted to clients.
await sql(`CREATE SCHEMA IF NOT EXISTS realm8_test;
CREATE OR REPLACE FUNCTION realm8_test.reduce(w jsonb,c bigint,x bigint,a text,p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN RETURN jsonb_build_object('ok',realm8.reduce(w,c,x,a,p)); EXCEPTION WHEN OTHERS THEN RETURN jsonb_build_object('error',SQLERRM); END $$;`);
function tsAction(s, action, args) {
  const id=args.id;
  const f={build:()=>model.construct(s,id),supply:()=>model.buySupply(s,id),trade:()=>model.trade(s,args.from,args.to),research:()=>model.research(s,id),forest:()=>model.explore(s,id),destination:()=>model.visitDestination(s,id),contract:()=>model.completeContract(s,id)};
  return f[action]();
}
const cases=[];
function reason(s,action,args) {
 const id=args.id; return ({build:()=>model.buildReason(s,id),supply:()=>model.supplyReason(s,id),trade:()=>model.tradeQuote(s,args.from,args.to).reason,research:()=>model.researchReason(s,id),forest:()=>model.exploreReason(s),destination:()=>model.destinationReason(s,id),contract:()=>model.contractReason(s,id)})[action]();
}
function add(s,action,args) { const next=tsAction(s,action,args); cases.push({s,action,args,next,allowed:next!==s}); }
await test('SQL / TypeScript complete chapter trace parity through real owner commands',async()=>{
  for(const early of [true,false]) {
    let s=legacyRich(); const a=await fresh(s); const trace=simulateRealm(early).trace.filter(t=>t.action!=='reward');
    for(const step of trace) {
      const args={id:step.action==='forest'?'gather':step.id}; const next=tsAction(s,step.action,args); assert.notEqual(next,s);
      await a.command(step.action,args); assert.deepEqual(a.current.world,world(next)); assert.equal(a.current.wallet,next.village.stock.coins); assert.equal(a.current.xp,next.xp);
      add(s,step.action,args); s=next;
    }
    assert.equal(a.current.spent,early?763:783);
  }
});
await test('SQL / TypeScript all categories, gates, prices, yields and denied actions',async()=>{
  // Exhaustive construction/material boundaries, discounts, all catalog items and hero thresholds.
  const rich=legacyRich();
  for(let hall=1;hall<=5;hall++) for(let workshop=0;workshop<=5;workshop++) for(const discount of [[],['foundations'],['foundations','masonry']]) {
    const s=structuredClone(rich); s.village.levels.hall=hall; s.village.levels.workshop=workshop; s.village.research=discount;
    s.village.stock={coins:900,wood:1000,stone:1000,food:1000,iron:1000};
    for(const building of model.buildings) for(let level=0;level<=5;level++) {
      if(building==='hall'&&level===0) continue;
      const t=structuredClone(s); t.village.levels[building]=level; add(t,'build',{id:building});
    }
  }
  for(let level=0;level<=5;level++) for(const learned of [[],['packing'],['packing','caravans']]) {
    const s=structuredClone(rich); for(const b of model.buildings) s.village.levels[b]=level; s.village.levels.hall=Math.max(1,level); s.village.research=learned;
    s.village.stock={coins:900,wood:1000,stone:1000,food:1000,iron:1000};
    for(const material of ['wood','stone','food','iron']) add(s,'supply',{id:material});
    for(const from of ['wood','stone','food','iron']) for(const to of ['wood','stone','food','iron']) add(s,'trade',{from,to});
    for(const item of researchCatalog) add(s,'research',{id:item.id});
    for(const item of destinations) add(s,'destination',{id:item.id});
    for(const item of contracts) add(s,'contract',{id:item.id});
  }
  for(const xp of [0,49,50,99,100,149,150,200,1000]) for(let stage=0;stage<=3;stage++) for(const route of ['gather','survey']) {
    const s=structuredClone(rich); s.xp=xp; s.village.levels.hall=5; s.village.explored=stage; s.village.stock.food=100; s.village.stock.iron=100; add(s,'forest',{id:route});
  }
  for(const complete of [false,true]) for(const xp of [0,49,50,99,100,149,150,1000]) for(const trailcraft of [false,true]) {
    const s=structuredClone(simulateRealm(true).state); s.xp=xp; s.village.stock={coins:900,wood:1000,stone:1000,food:1000,iron:1000};
    if(!complete) {s.village.destinations=[];s.village.contracts=[];s.village.research=trailcraft?['trailcraft']:[];}
    for(const item of researchCatalog) add(s,'research',{id:item.id});
    for(const item of destinations) add(s,'destination',{id:item.id});
    for(const item of contracts) add(s,'contract',{id:item.id});
  }
  // For successful quotes, exact stock must succeed and one missing unit must fail.
  for(const c of cases.slice().filter(c=>c.allowed).filter((_,i)=>i%17===0)) {
    const consumed={}; for(const r of model.resources) consumed[r]=Math.max(0,c.s.village.stock[r]-c.next.village.stock[r]);
    if(c.action==='trade'||c.action==='forest'||c.action==='destination'||c.action==='contract') continue; // outcomes can net costs
    const exact=structuredClone(c.s); exact.village.stock={...consumed}; add(exact,c.action,c.args);
    for(const r of model.resources) if(consumed[r]>0) { const short=structuredClone(exact);short.village.stock[r]--;add(short,c.action,c.args); }
  }
  for(let offset=0;offset<cases.length;offset+=100) {
    const batch=cases.slice(offset,offset+100);
    const rows=await sql(batch.map((c,i)=>`SELECT jsonb_build_object('i',${i},'r',realm8_test.reduce(${j(world(c.s))},${c.s.village.stock.coins},${c.s.xp},${q(c.action)},${j(c.args)}));`).join('\n'));
    for(const line of rows.split('\n')) {
      const {i,r}=JSON.parse(line), c=batch[i]; parityCases++;
      if(!c.allowed) {assert.equal(r.error,reason(c.s,c.action,c.args),`denied reason ${c.action} ${JSON.stringify(c.args)}`);parityDenied++;}
      else {assert(!r.error,`${c.action} ${JSON.stringify(c.args)} ${r.error}`);assert.deepEqual(r.ok.world,world(c.next));assert.equal(r.ok.wallet,c.next.village.stock.coins);parityAllowed++;}
    }
  }
});


let generatedTransitions=0;
async function arithmeticTrace(steps) {
  const a=await fresh(); const oracle=new Oracle(); const statements=[];
  for (const step of steps) {
    const [op,key,n=0,d=0]=step;
    const date=new Date(Date.parse(cutover)+d*86400000).toISOString().slice(0,10);
    const week=new Date(Date.parse(cutover)+Math.floor(d/7)*7*86400000).toISOString().slice(0,10);
    if(op==='grant') { oracle.grant(key,n,date,week); statements.push(`PERFORM realm8.entitle(o,${q(key)},${q(date)},${q(week)},${n});`); }
    else if(op==='spend') { oracle.spend(n); statements.push(`UPDATE realm8.state SET wallet=wallet-${n},spent=spent+${n} WHERE owner=o AND wallet>=${n};`); }
    else { oracle.toggle(key,op==='restore'); statements.push(`PERFORM realm8.toggle(o,${q(key)},${op==='restore'});`); }
    statements.push(`PERFORM realm8.assert_state(o);
      IF (SELECT wallet<>${oracle.wallet} OR xp<>${oracle.xp} OR spent<>${oracle.spent} FROM realm8.state WHERE owner=o)
        OR (SELECT coalesce(sum(debt),0) FROM realm8.cycles WHERE owner=o AND NOT closed)<>${oracle.debt}
      THEN RAISE EXCEPTION 'oracle mismatch at step ${generatedTransitions}'; END IF;`);
    generatedTransitions++;
  }
  await sql(`BEGIN; DO $$ DECLARE o uuid:=${q(a.id)}; BEGIN PERFORM 1 FROM realm8.state WHERE owner=o FOR UPDATE;
    ${statements.join('\n')} END $$; COMMIT;`);
  await a.read(); return a;
}
await test('SQL exact correction examples: partial/full repayment, donor reversal and multiple debts',async()=>{
  const partial=await arithmeticTrace([['grant','a',4],['spend','',6],['reverse','a'],['grant','b',5],['restore','a']]);
  assert.equal(partial.current.wallet,12); assert.equal(partial.current.adjustment,0);
  const full=await arithmeticTrace([['grant','a',4],['spend','',8],['reverse','a'],['grant','b',4],['grant','c',4],['restore','a'],['restore','a']]);
  assert.equal(full.current.wallet,16);
  const donor=await arithmeticTrace([['grant','a',4],['spend','',8],['reverse','a'],['grant','b',4],['spend','',4],['reverse','b'],['restore','a'],['spend','',4],['restore','b']]);
  assert.equal(donor.current.wallet,0); assert.equal(donor.current.adjustment,0); assert.equal(donor.current.spent,16);
  const capped=await arithmeticTrace([['grant','a',6],['grant','b',5],['grant','clipped',4],['grant','zero',4],['spend','',24],['reverse','clipped'],['reverse','zero'],['grant','donor',4,1],['restore','clipped'],['restore','zero']]);
  assert.equal((await capped.claim('clipped')).coins,2); assert.equal((await capped.claim('zero')).coins,0);
  assert.equal(capped.current.wallet,8);
});
await test('Adversarial SQL transitions checked against independent oracle after every operation',async()=>{
  for(let seed=1;seed<=24;seed++) {
    let rng=seed;const rand=()=>{rng^=rng<<13;rng^=rng>>>17;rng^=rng<<5;return rng>>>0;}; const steps=[];
    for(let i=0;i<250;i++) {
      const key='key-'+(rand()%32), op=rand()%4;
      steps.push([['grant','reverse','restore','spend'][op],key,op===0?rand()%7:rand()%17,Math.floor(i/12)]);
    }
    await arithmeticTrace(steps);
  }
});
await test('Concurrent final-cap allocation and overlapping focus admission are serialized',async()=>{
  const a=await fresh(); const task=await historical(a); await a.focus(task,1500); // ordinary 12
  const ids=[randomUUID(),randomUUID(),randomUUID()];
  await Promise.all(ids.map(id=>a.enqueue('task',{id})));
  await Promise.all([a.refresh(),a.refresh(),a.refresh()]);
  assert.equal((await a.read()).wallet,36); // ordinary24 + support12
  const grants=await Promise.all(ids.map(async id=>(await a.claim('task:'+id)).coins));
  assert.equal(grants.reduce((n,x)=>n+x,0),12); assert.deepEqual(grants.sort((x,y)=>y-x),[8,4,0]);
  const b=await fresh();const bt=await historical(b);const payload={task:bt,start:'2026-12-14T11:50:00Z',end:when(),seconds:600};
  await Promise.all([b.enqueue('focus',{...payload,id:randomUUID()}),b.enqueue('focus',{...payload,id:randomUUID()})]);
  await Promise.all([b.refresh(),b.refresh()]);assert.equal((await b.read()).wallet,20);
  assert.equal(await sql(`SELECT count(*) FROM realm8.facts WHERE owner=${q(b.id)} AND kind='focus' AND eligible`),'1');
  // Spend versus correction: either serial ordering is safe, with a stale command or explicit fresh affordability check.
  const c=await fresh(); const ct=randomUUID();await c.event('task',{id:ct});
  await c.enqueue('task_correct',{id:ct,version:1,active:false});
  const revision=c.current.revision;
  const race=await Promise.allSettled([c.command('supply',{id:'wood'},revision),c.refresh()]);
  assert.equal(race[1].status,'fulfilled');if(race[0].status==='rejected')assert.match(race[0].reason.message,/PT409/);
  await c.read();assert.equal(c.current.wallet,0);assert.equal(c.current.adjustment,c.current.spent);
});
await test('Invalid source payloads, historical/no-start sessions, rollback and durable queued evidence',async()=>{
  for(const payload of [{id:randomUUID(),version:null,active:false},{id:randomUUID(),version:0,active:false}]) {
    const a=await fresh();payload.id=randomUUID();await a.event('task',{id:payload.id});
    const before=await a.read();await a.enqueue('task_correct',payload);
    await rejects(()=>a.refresh(),/22023|PT409/);assert.deepEqual(await a.read(),before);
    assert.equal(await sql(`SELECT count(*) FROM realm8.events WHERE owner=${q(a.id)}`),'2');
  }
  const a=await fresh();const task=await historical(a);
  const invalid=[{start:null,end:when(),seconds:120},{start:'2026-12-14T12:00:00Z',end:'2026-12-14T12:02:00Z',seconds:120},{start:'2026-12-01T11:58:00Z',end:'2026-12-01T12:00:00Z',seconds:120},{start:'2026-12-14T11:59:00Z',end:when(),seconds:120}];
  for(const p of invalid) await a.event('focus',{id:randomUUID(),task,...p});assert.equal(a.current.wallet,0);
  const bf=await a.focus(task,120);const before=await a.read();
  await a.enqueue('focus',{...bf,seconds:121});await rejects(()=>a.refresh(),/22023/);assert.deepEqual(await a.read(),before);
  const b=await fresh();await b.enqueue('task',{id:randomUUID().toUpperCase()});await rejects(()=>b.refresh(),/22023/);
  const c=await fresh();await c.enqueue('task',{id:randomUUID(),coins:1000});await rejects(()=>c.refresh(),/22023/);
  // Process failure leaves source enqueue committed and recovery unchanged; no automatic poison-event skip.
  assert.equal((await value('SELECT realm8_api.recovery()',c.user)).transactions.length,1);
});
await test('Fixed account timezone, DST dates, weekly support and gross issuance period boundaries',async()=>{
  const a=await fresh(model.initialRealm(),'Europe/Belgrade'); const task=randomUUID();
  // Local Monday 00:30 is Sunday UTC; periods derive from trusted acceptance time, not client metadata.
  await sql(`SELECT realm8_api.enqueue_fixture(${q(a.id)},${q(randomUUID())},'task',${j({id:task})},'2026-12-20T23:30:00Z')`);await a.refresh();
  assert.equal((await a.claim('task:'+task)).day,'2026-12-21');assert.equal((await a.claim('task:'+task)).week,'2026-12-21');
  await rejects(()=>a.command('set_timezone',{id:'Pacific/Kiritimati'}),/22023/);
  // Spring-forward repeated/missing wall-clock times never control duration; intervals are UTC instants.
  assert.equal(await sql(`SELECT extract(epoch FROM '2027-03-28T01:10:00Z'::timestamptz-'2027-03-28T00:50:00Z'::timestamptz)::int`),'1200');
});


await test('Affordable authoritative commands remain available during partial adjustment settlement',async()=>{
  const a=await fresh();const first=randomUUID();await a.event('task',{id:first});
  for(let i=0;i<4;i++)await a.command('supply',{id:'wood'});
  await a.correct('task',first,false);assert.equal(a.current.adjustment,20);
  const next=randomUUID();await a.event('task',{id:next},1); // 4 spendable, task debt 4; support restored
  await a.focus(next,120,1);assert.equal(a.current.wallet,6);assert.equal(a.current.adjustment,2);
  await a.command('supply',{id:'food'});assert.equal(a.current.wallet,1);assert.equal(a.current.adjustment,2);
});

const report={generatedTransitions,status:'PASS',scope:'isolated local PostgreSQL; no hosted connection or production integration',checks,parityCases,parityAllowed,parityDenied,accounts:owned.length};
writeFileSync(new URL('../../docs/design/realm-stage8b1/results.json',import.meta.url),JSON.stringify(report,null,2)+'\n');
console.log(JSON.stringify(report,null,2));
