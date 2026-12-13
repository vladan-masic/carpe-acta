import { describe, expect, it } from 'vitest';
import { AccountRealmStore, accountJournalKey } from '../src/realm/accountStore';
import { CloudError, SupabaseRealmStorage, type AccountAdapter, type CloudOperation } from '../src/realm/accountStorage';
import { initialRealm, reward, buySupply } from '../src/realm/model';
import { REALM_KEY, type RealmEnvelope } from '../src/realm/persistence';
import { simulateRealm } from './helpers/realmSimulation';
import type { SupabaseClient } from '@supabase/supabase-js';
const owner = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const other = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
let sequence = 0;
const uuid = () => `00000000-0000-4000-8000-${String(++sequence).padStart(12, '0')}`;
const earn = (state = initialRealm()) => reward(state, { id: uuid(), activityId: 'sample-task-1', action: 'complete' });
function memory() {
  const values = new Map<string, string>();
  return { getItem: (key: string) => values.get(key) ?? null, setItem: (key: string, value: string) => { values.set(key, value); }, removeItem: (key: string) => { values.delete(key); } };
}
class Server implements AccountAdapter {
  owner = owner;
  row: RealmEnvelope | null = null;
  receipts = new Map<string, string>();
  mode: 'normal' | 'offline' | 'lost-response' = 'normal';
  calls: CloudOperation[] = [];
  async read() { if (this.mode === 'offline') throw new CloudError('network'); return structuredClone(this.row); }
  async save(op: CloudOperation) {
    this.calls.push(structuredClone(op));
    if (this.mode === 'offline') throw new CloudError('network');
    if (op.owner !== this.owner) throw new CloudError('access');
    const receipt = this.receipts.get(op.mutation);
    if (receipt) { if (receipt !== JSON.stringify(op)) throw new CloudError('invalid'); return structuredClone(this.row!); }
    if ((this.row?.revision ?? 0) !== op.expected) throw new CloudError('conflict');
    this.row = { version: 1, revision: op.expected + 1, mutationId: op.mutation, state: structuredClone(op.state) };
    this.receipts.set(op.mutation, JSON.stringify(op));
    if (this.mode === 'lost-response') throw new CloudError('network');
    return structuredClone(this.row);
  }
}
function setup(server = new Server(), journal = memory(), guest = memory()) {
  const store = new AccountRealmStore(server, { journal: () => journal, guest: () => guest, uuid });
  return { store, server, journal, guest };
}
async function populated() { const fixture = setup(); await fixture.store.initialize(); await fixture.store.create(false); return fixture; }
describe('account village lifecycle', () => {
  it('requires explicit creation, keeps guests separate, and persists full snapshots', async () => {
    const { store, server, guest } = setup();
    const state = buySupply(earn(), 'wood');
    const raw = JSON.stringify({ version: 1, revision: 9, mutationId: 'guest', state }); guest.setItem(REALM_KEY, raw);
    await store.initialize(); expect(store.getSnapshot().status).toBe('empty'); expect(server.row).toBeNull();
    expect(await store.change(earn)).toBeNull();
    await store.create(true); expect(server.row?.state).toEqual(state); expect(guest.getItem(REALM_KEY)).toBe(raw);
    const device = setup(server).store; await device.initialize(); expect(device.getSnapshot().state).toEqual(JSON.parse(JSON.stringify(state)));
  });
  it('round-trips the complete endgame and outstanding adjustments without projecting fields', async () => {
    const { store, server, guest } = setup();
    let state = simulateRealm(true).state;
    for (const id of Object.keys(state.rewards.claims)) state = reward(state, { id: uuid(), activityId: id, action: 'undo' });
    expect(state.rewards.adjustment).toBeGreaterThan(0);
    guest.setItem(REALM_KEY, JSON.stringify({ version: 1, revision: 23, mutationId: 'guest', state }));
    await store.initialize(); await store.create(true);
    const device = setup(server).store; await device.initialize(); expect(device.getSnapshot().state).toEqual(JSON.parse(JSON.stringify(state)));
    expect(state.village.research).toHaveLength(5); expect(state.village.destinations).toHaveLength(5); expect(state.village.contracts).toHaveLength(5);
  });
  it('does not transfer or overwrite an existing village', async () => {
    const { store, server } = await populated(); const before = structuredClone(server.row);
    await store.create(true); await store.create(false); expect(server.row).toEqual(before);
  });
  it('preserves a failed transfer and guest data, retrying the exact operation', async () => {
    const { store, server, guest } = setup();
    const raw = JSON.stringify({ version: 1, revision: 5, mutationId: 'guest', state: earn() }); guest.setItem(REALM_KEY, raw);
    await store.initialize(); server.mode = 'offline'; await store.create(true);
    expect(store.getSnapshot().status).toBe('offline'); expect(guest.getItem(REALM_KEY)).toBe(raw);
    const candidate = JSON.parse(store.exportRecovery()).pending;
    server.mode = 'normal'; await store.retry(); expect(server.row?.state.xp).toBe(20);
    expect(server.calls[1]).toEqual(candidate); expect(guest.getItem(REALM_KEY)).toBe(raw);
  });
  it('preserves malformed guest data and never creates a village from it', async () => {
    const { store, server, guest } = setup(); guest.setItem(REALM_KEY, '{broken'); await store.initialize(); await store.create(true);
    expect(store.getSnapshot().status).toBe('recovery'); expect(server.row).toBeNull();
    expect(JSON.parse(store.exportRecovery()).guestRaw).toBe('{broken'); expect(guest.getItem(REALM_KEY)).toBe('{broken');
  });
  it('refreshes a clean device and rejects a stale device without merging', async () => {
    const { store: a, server } = await populated(); const b = setup(server).store; await b.initialize();
    await a.change(earn); await b.change(state => buySupply(state, 'wood'));
    expect(b.getSnapshot().status).toBe('conflict'); expect(JSON.parse(b.exportRecovery()).pending.expected).toBe(1);
    expect(await b.change(earn)).toBeNull(); expect(server.row?.revision).toBe(2);
    await b.reload(); expect(b.getSnapshot().state).toEqual(server.row?.state);
    await a.change(state => buySupply(state, 'wood')); await b.refresh(); expect(b.getSnapshot().state).toEqual(server.row?.state);
  });
  it('allows only one simultaneous save and keeps the loser recoverable', async () => {
    const { store: a, server } = await populated(); const b = setup(server).store; await b.initialize();
    await Promise.all([a.change(earn), b.change(earn)]);
    expect([a.getSnapshot().status, b.getSnapshot().status].sort()).toEqual(['cloud', 'conflict']); expect(server.row?.revision).toBe(2);
  });
  it('survives response loss and tab reload; old receipts do not replay after another device saves or resets', async () => {
    const { store, server, journal } = await populated(); server.mode = 'lost-response'; await store.change(earn);
    const operation = server.calls.at(-1); expect(store.getSnapshot().status).toBe('offline'); expect(store.getSnapshot().state.xp).toBe(0);
    server.mode = 'normal'; const b = setup(server).store; await b.initialize(); await b.change(initialRealm, true);
    const reloaded = setup(server, journal).store; await reloaded.initialize(); expect(reloaded.getSnapshot().pending).toBe(true);
    await reloaded.retry(); expect(server.calls.at(-1)).toEqual(operation); expect(server.row?.revision).toBe(3);
    expect(reloaded.getSnapshot().state).toEqual(initialRealm()); expect(journal.getItem(accountJournalKey(owner))).toBeNull();
  });
  it('keeps failed reload candidates and durable resets', async () => {
    const { store, server } = await populated(); await store.change(earn); server.mode = 'offline'; await store.change(initialRealm, true);
    await store.reload(); expect(JSON.parse(store.exportRecovery()).pending.state).toEqual(initialRealm());
    server.mode = 'normal'; await store.retry(); const b = setup(server).store; await b.initialize(); expect(b.getSnapshot().state).toEqual(initialRealm());
  });
  it('blocks writes when the journal is unavailable and retries safely', async () => {
    const { store, server, journal } = await populated(); const original = journal.setItem; journal.setItem = () => { throw Error('quota'); };
    await store.change(earn); expect(store.getSnapshot().reason).toBe('journal'); expect(server.row?.revision).toBe(1);
    journal.setItem = original; await store.retry(); expect(server.row?.revision).toBe(2);
  });
  it('preserves corrupt pending storage across automatic refresh', async () => {
    const { store, journal, server } = setup(); journal.setItem(accountJournalKey(owner), '{bad'); await store.initialize(); store.offline(); await store.refresh();
    expect(store.getSnapshot().reason).toBe('journal'); expect(server.row).toBeNull(); expect(JSON.parse(store.exportRecovery()).pendingRaw).toBe('{bad');
  });
  it('does not load another owner journal', async () => {
    const journal = memory(); journal.setItem(accountJournalKey(other), JSON.stringify({ secret: 'other account' }));
    const { store } = setup(new Server(), journal); await store.initialize(); expect(store.exportRecovery()).not.toContain('secret'); expect(store.getSnapshot().status).toBe('empty');
  });
  it('ignores late responses and mutations after sign-out', async () => {
    const { store, server } = await populated(); let resolve!: (value: RealmEnvelope) => void;
    server.save = () => new Promise(r => { resolve = r; }); const saving = store.change(earn); store.deactivate();
    resolve({ version: 1, revision: 2, mutationId: uuid(), state: earn() }); await saving;
    expect(store.getSnapshot().state.xp).toBe(0); expect(await store.change(earn)).toBeNull();
  });
  it('preserves confirmed and pending state if the cloud row disappears', async () => {
    const { store, server } = await populated(); await store.change(earn);
    server.mode = 'offline'; await store.change(state => buySupply(state, 'wood'));
    const pending = JSON.parse(store.exportRecovery()).pending;
    server.mode = 'normal'; server.row = null; await store.refresh();
    expect(store.getSnapshot().status).toBe('recovery'); expect(store.getSnapshot().state.xp).toBe(20);
    expect(JSON.parse(store.exportRecovery()).pending).toEqual(pending);
  });
  it('blocks offline mutations and refreshes after reconnect', async () => {
    const { store, server } = await populated(); store.offline(); expect(await store.change(earn)).toBeNull();
    await store.refresh(); expect(store.getSnapshot().status).toBe('cloud'); expect(server.row?.revision).toBe(1);
  });
});
describe('Supabase adapter boundary', () => {
  const client = (data: unknown, error: unknown = null) => ({ rpc: () => ({ abortSignal: async () => ({ data, error }) }) }) as unknown as SupabaseClient;
  it('rejects foreign operations before calling RPC', async () => {
    await expect(new SupabaseRealmStorage(client(null), owner).save({ owner: other, expected: 0, mutation: uuid(), state: initialRealm() })).rejects.toMatchObject({ code: 'access' });
  });
  it.each([['PT409', 'conflict'], ['42501', 'access'], ['PGRST202', 'unavailable'], ['22023', 'invalid'], ['', 'network']])('classifies %s as %s', async (code, expected) => {
    await expect(new SupabaseRealmStorage(client(null, { code }), owner).read()).rejects.toMatchObject({ code: expected });
  });
  it.each([{ version: 99 }, { version: 1, state: { hacked: true } }])('preserves invalid raw cloud data for recovery', async data => {
    await expect(new SupabaseRealmStorage(client(data), owner).read()).rejects.toMatchObject({ raw: data });
  });
});
