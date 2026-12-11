import { describe, expect, it, vi } from 'vitest';
import { buildings, buySupply, completeContract, construct, explore, initialRealm, research, reward, trade, visitDestination, type Realm } from '../src/dev/realm/model';
import { activities } from '../src/dev/realm/rewards';
import { contracts, destinations, researchCatalog } from '../src/dev/realm/catalog';
import { parseRealm, REALM_KEY, RealmStorage, type RealmEnvelope } from '../src/dev/realm/persistence';
import { RealmStore } from '../src/dev/realm/realmStore';
import { buildingArtwork } from '../src/dev/realm/artwork';

export function lockQueue() {
  let tail = Promise.resolve();
  return { request: vi.fn((_name: string, work: () => unknown) => {
    const next = tail.then(work); tail = next.then(() => undefined, () => undefined); return next;
  }) } as unknown as Pick<LockManager, 'request'>;
}
function setup(raw: string | null = null, locked = true) {
  let value = raw, writes = 0, failRead = false, failWrite = false, uuid = 0;
  const locks = locked ? lockQueue() : undefined;
  const storage = { getItem: () => { if (failRead) throw new Error('blocked'); return value; }, setItem: (key: string, next: string) => {
    expect(key).toBe(REALM_KEY); if (failWrite) throw new Error('quota'); value = next; writes++;
  } };
  const adapter = () => new RealmStorage({ storage: () => storage, locks, uuid: () => `mutation-${++uuid}` });
  return { adapter, store: () => new RealmStore(adapter()), get raw() { return value; }, set raw(next) { value = next; }, get writes() { return writes; },
    readFailure: (next: boolean) => { failRead = next; }, writeFailure: (next: boolean) => { failWrite = next; } };
}
const encode = (state: Realm, revision = 0) => JSON.stringify({ version: 1, revision, mutationId: 'initial', state });
const award = (s: Realm, id = 'one', activityId = 'sample-task-1') => reward(s, { id, activityId, action: 'complete' });
function developed() {
  let s = initialRealm();
  for (const activity of activities) s = award(s, `grant-${activity.id}`, activity.id);
  for (const id of buildings) s.village.levels[id] = 5;
  s.village.stock = { ...s.village.stock, wood: 1000, stone: 1000, food: 1000, iron: 1000 };
  return s;
}
it('initializes once, restores across separate clients/restarts, and does not rewrite unchanged state', async () => {
  const env = setup(), a = env.store(); await a.initialize();
  expect(a.getSnapshot().status).toBe('saved'); expect(env.writes).toBe(1);
  await a.change(award); const saved = env.raw;
  const b = env.store(); await b.initialize(); expect(b.getSnapshot().state).toEqual(a.getSnapshot().state); expect(env.raw).toBe(saved);
  await b.change(s => reward(s, s.rewards.history[0])); await b.change(s => structuredClone(s));
  expect(env.writes).toBe(2); expect(parseRealm(env.raw!).revision).toBe(1);
});
it('saves construction, spending, journal, XP, exact event identity and every reward record atomically', async () => {
  const env = setup(), store = env.store(); await store.initialize();
  await store.change(s => award(s, 'id-Ž-完整-00001'));
  await store.change(s => buySupply(s, 'wood'));
  await store.change(s => construct(s, 'quarry'));
  const s = parseRealm(env.raw!).state;
  expect(s.village.stock).toEqual({ coins: 72, wood: 27, stone: 12, food: 8, iron: 0 });
  expect(s.xp).toBe(20); expect(s.sequence).toBe(2); expect(parseRealm(env.raw!).revision).toBe(3);
  expect(s.journal).toEqual([{ id: 2, kind: 'built', building: 'quarry' }]);
  expect(s.rewards.history[0].id).toBe('id-Ž-完整-00001');
  const restarted = env.store(); await restarted.initialize(); expect(restarted.getSnapshot().state).toEqual(s);
});
it.each(buildings)('restores every level and correct approved sprite for %s', async building => {
  for (let level = building === 'hall' ? 1 : 0; level <= 5; level++) {
    const s = developed(); s.village.levels[building] = level;
    const env = setup(encode(s)), store = env.store(); await store.initialize();
    const restored = store.getSnapshot().state;
    expect(restored).toEqual(s);
    expect(buildingArtwork(building, restored.village.levels[building])).toEqual(buildingArtwork(building, level));
    const src = buildingArtwork(building, level).src;
    expect(src).toContain(level < 3 ? `${building}-early` : level >= 5 ? `${building}-developed` : `${building}.png`);
  }
});
it('persists trades, all research, forest stages, destinations and contracts as one-time actions', async () => {
  const env = setup(encode(developed())), store = env.store(); await store.initialize();
  let expected = store.getSnapshot().state;
  const actions: ((s: Realm) => Realm)[] = [s => trade(s, 'wood', 'stone'), ...researchCatalog.map(item => (s: Realm) => research(s, item.id)),
    ...[0, 1, 2].map(() => (s: Realm) => explore(s, 'survey')), ...destinations.map(item => (s: Realm) => visitDestination(s, item.id)), ...contracts.map(item => (s: Realm) => completeContract(s, item.id))];
  for (const action of actions) { expected = action(expected); await store.change(action); expect(parseRealm(env.raw!).state).toEqual(expected); }
  const restart = env.store(); await restart.initialize();
  const writes = env.writes;
  for (const item of researchCatalog) await restart.change(s => research(s, item.id));
  for (const item of destinations) await restart.change(s => visitDestination(s, item.id));
  for (const item of contracts) await restart.change(s => completeContract(s, item.id));
  await restart.change(s => explore(s, 'gather'));
  expect(env.writes).toBe(writes); expect(parseRealm(env.raw!).revision).toBe(actions.length);
});
it('preserves adjustment, blocked spending and original entitlement on undo/reload/restore', async () => {
  const env = setup(), a = env.store(); await a.initialize(); await a.change(award);
  await a.change(s => buySupply(s, 'wood')); await a.change(s => reward(s, { id: 'undo', activityId: 'sample-task-1', action: 'undo' }));
  const b = env.store(); await b.initialize(); expect(b.getSnapshot().state.rewards.adjustment).toBe(5);
  const writes = env.writes; await b.change(s => buySupply(s, 'wood')); expect(env.writes).toBe(writes);
  await b.change(s => award(s, 'restore'));
  expect(b.getSnapshot().state.rewards).toMatchObject({ grossCoins: 80, grossXP: 20, adjustment: 0 });
  expect(b.getSnapshot().state.village.stock.coins).toBe(75);
  await b.change(s => award(s, 'different-event-same-claim'));
  expect(b.getSnapshot().state.village.stock.coins).toBe(75);
  expect(b.getSnapshot().state.rewards.history[0].outcome).toBe('duplicate');
});
it('never replenishes the 900/200 lifetime caps on reload, reversal or restoration', async () => {
  const env = setup(encode(developed())), a = env.store(); await a.initialize();
  await a.change(s => reward(s, { id: 'undo', activityId: 'sample-task-1', action: 'undo' }));
  const b = env.store(); await b.initialize(); await b.change(s => award(s, 'restore'));
  expect(b.getSnapshot().state.rewards).toMatchObject({ grossCoins: 900, grossXP: 200 });
  expect(b.getSnapshot().state.xp).toBe(200); expect(b.getSnapshot().state.village.stock.coins).toBe(900);
});
describe('untrusted data', () => {
  const invalid: [string, (e: RealmEnvelope) => void][] = [
    ['missing building', e => { delete (e.state.village.levels as Partial<Realm['village']['levels']>).mine; }],
    ['extra field', e => { Object.assign(e.state, { account: 'x' }); }],
    ['fraction', e => { e.state.village.stock.wood = 1.5; }],
    ['unsafe integer', e => { e.state.village.stock.wood = Number.MAX_SAFE_INTEGER + 1; }],
    ['negative', e => { e.state.village.stock.coins = -1; }],
    ['duplicate activity', e => { e.state.village.research = ['packing', 'packing']; }],
    ['unknown destination', e => { e.state.village.destinations = ['invented' as never]; }],
    ['counter mismatch', e => { e.state.rewards.grossCoins = 0; }],
    ['XP mismatch', e => { e.state.xp = 0; }],
    ['duplicate event', e => { e.state.rewards.history.push(e.state.rewards.history[0]); }],
    ['invalid outcome', e => { e.state.rewards.history[0].coins = 100; }],
    ['missing entitlement', e => { e.state.rewards.claims = {}; }],
    ['journal sequence', e => { e.state.journal = [{ id: 90, kind: 'built', building: 'hall' }]; }],
    ['unsafe revision', e => { e.revision = Number.MAX_SAFE_INTEGER + 1; }],
  ];
  it.each(invalid)('preserves %s without overwriting and exports the exact raw text', async (_label, corrupt) => {
    const value = JSON.parse(encode(award(initialRealm()))) as RealmEnvelope; corrupt(value);
    const raw = JSON.stringify(value), env = setup(raw), store = env.store(); await store.initialize();
    expect(store.getSnapshot()).toMatchObject({ status: 'recovery', reason: 'invalid' });
    await store.change(initialRealm, true); await store.retry(); expect(env.raw).toBe(raw); expect(env.writes).toBe(0);
    expect(JSON.parse(store.exportRecovery()).storedRaw).toBe(raw);
  });
  it.each(['{broken', '', '{"version":2,"future":"keep this"}'])('preserves corrupt/unsupported raw bytes: %s', async raw => {
    const env = setup(raw), store = env.store(); await store.initialize(); await store.reload();
    expect(store.getSnapshot().status).toBe('recovery'); expect(env.raw).toBe(raw); expect(env.writes).toBe(0);
    expect(JSON.parse(store.exportRecovery()).storedRaw).toBe(raw);
  });
  it('preserves the highest safe revision and exact large resource numbers; refuses overflow', async () => {
    const s = initialRealm(); s.village.stock.wood = Number.MAX_SAFE_INTEGER;
    const env = setup(encode(s, Number.MAX_SAFE_INTEGER)), store = env.store(); await store.initialize();
    expect(store.getSnapshot().state.village.stock.wood).toBe(Number.MAX_SAFE_INTEGER);
    await store.change(award); expect(store.getSnapshot().status).toBe('recovery'); expect(env.writes).toBe(0);
  });
});
it('shows saving until successful IO; write failures preserve old state and retry exactly once', async () => {
  const env = setup(), store = env.store(); await store.initialize(); env.writeFailure(true);
  const change = store.change(award); expect(store.getSnapshot().status).toBe('saving'); await change;
  expect(store.getSnapshot()).toMatchObject({ status: 'failed', state: initialRealm() });
  const recovery = JSON.parse(store.exportRecovery()); expect(recovery.pending.state.xp).toBe(20);
  expect(parseRealm(env.raw!).state).toEqual(initialRealm());
  env.writeFailure(false); await store.retry(); expect(store.getSnapshot().status).toBe('saved'); expect(store.getSnapshot().state.xp).toBe(20);
  const restart = env.store(); await restart.initialize(); expect(restart.getSnapshot().state).toEqual(store.getSnapshot().state);
});
it('handles initial quota and blocked reads without claiming saved; retry recovers', async () => {
  const env = setup(), store = env.store(); env.writeFailure(true); await store.initialize(); expect(store.getSnapshot().status).toBe('failed'); expect(env.raw).toBeNull();
  env.writeFailure(false); await store.retry(); expect(store.getSnapshot().status).toBe('saved');
  env.readFailure(true); store.check(); expect(store.getSnapshot().status).toBe('failed');
  expect(JSON.parse(store.exportRecovery()).storageReadFailed).toBe(true);
  env.readFailure(false); await store.retry(); expect(store.getSnapshot().status).toBe('saved');
});
it.each([null, encode(award(initialRealm()))])('fails closed without Web Locks and still exports existing data', async raw => {
  const env = setup(raw, false), store = env.store(); await store.initialize(); await store.change(award);
  expect(store.getSnapshot()).toMatchObject({ status: 'recovery', reason: 'locking' });
  expect(env.writes).toBe(0); expect(JSON.parse(store.exportRecovery()).storedRaw).toBe(raw);
  if (raw) expect(store.getSnapshot().state.xp).toBe(20);
});
it('serializes simultaneous actions: one commits, the stale action conflicts without merging', async () => {
  const env = setup(), a = env.store(), b = env.store(); await Promise.all([a.initialize(), b.initialize()]); expect(env.writes).toBe(1);
  await Promise.all([a.change(award), b.change(s => award(s, 'two', 'sample-task-2'))]);
  expect(a.getSnapshot().status).toBe('saved'); expect(b.getSnapshot().status).toBe('newer');
  expect(parseRealm(env.raw!).state.village.stock.coins).toBe(80); expect(parseRealm(env.raw!).revision).toBe(1);
  await b.retry(); expect(b.getSnapshot().status).toBe('newer');
  await b.reload(); await b.change(s => award(s, 'two', 'sample-task-2')); expect(parseRealm(env.raw!).state.village.stock.coins).toBe(160);
});
it('does not retry a failed candidate over a newer village', async () => {
  const env = setup(), a = env.store(), b = env.store(); await a.initialize(); await b.initialize();
  env.writeFailure(true); await a.change(award); env.writeFailure(false);
  await b.change(s => award(s, 'two', 'sample-task-2')); await a.retry();
  expect(a.getSnapshot().status).toBe('newer'); expect(parseRealm(env.raw!).state.rewards.history[0].id).toBe('two');
  expect(JSON.parse(a.exportRecovery()).pending.state.rewards.history[0].id).toBe('one');
});
it('reads current storage on delayed/out-of-order notifications and explicit reload', async () => {
  const env = setup(), a = env.store(), b = env.store(); await a.initialize(); await b.initialize();
  await a.change(award); await a.change(s => buySupply(s, 'food'));
  b.check(); expect(b.getSnapshot().status).toBe('newer'); await b.reload();
  b.check(); b.check(); expect(b.getSnapshot().status).toBe('saved'); expect(b.getSnapshot().state.village.stock.coins).toBe(75);
  env.raw = null; b.check(); await b.change(award); await b.reload();
  expect(b.getSnapshot()).toMatchObject({ status: 'recovery', reason: 'missing' }); expect(env.raw).toBeNull();
});
it('reset advances revision, survives restart, and prevents a stale tab from resurrecting progress', async () => {
  const env = setup(), a = env.store(), b = env.store(); await a.initialize(); await a.change(award); await b.initialize();
  const revision = parseRealm(env.raw!).revision; await a.change(initialRealm, true);
  expect(parseRealm(env.raw!)).toMatchObject({ revision: revision + 1, state: initialRealm() });
  await b.change(s => buySupply(s, 'wood')); expect(b.getSnapshot().status).toBe('newer');
  const restart = env.store(); await restart.initialize(); expect(restart.getSnapshot().state).toEqual(initialRealm());
  await b.reload(); expect(b.getSnapshot().state).toEqual(initialRealm());
});
it('failed reset preserves both durable and displayed progress, then retries safely', async () => {
  const env = setup(), store = env.store(); await store.initialize(); await store.change(award); const old = env.raw;
  env.writeFailure(true); await store.change(initialRealm, true); expect(store.getSnapshot().status).toBe('failed');
  expect(store.getSnapshot().state.xp).toBe(20); expect(env.raw).toBe(old);
  env.writeFailure(false); await store.retry(); expect(store.getSnapshot().state).toEqual(initialRealm());
});
it('rejects a replaced snapshot even if its revision matches the stale baseline', async () => {
  const env = setup(), store = env.store(); await store.initialize();
  const replacement = { ...JSON.parse(env.raw!), mutationId: 'replacement', state: award(initialRealm(), 'replacement-event') };
  env.raw = JSON.stringify(replacement); await store.change(award);
  expect(store.getSnapshot().status).toBe('newer'); expect(JSON.parse(env.raw!)).toEqual(replacement);
});
it('recovers after initial storage access is denied without destroying an existing village', async () => {
  const saved = encode(award(initialRealm())), env = setup(saved), store = env.store(); env.readFailure(true);
  await store.initialize(); expect(store.getSnapshot().status).toBe('failed'); env.readFailure(false); await store.retry();
  expect(store.getSnapshot().state.xp).toBe(20); expect(env.raw).toBe(saved); expect(env.writes).toBe(0);
});
