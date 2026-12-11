import { contracts, destinations, researchCatalog } from './catalog';
import { buildings, initialRealm, MAX_LEVEL, resources, type Realm } from './model';
import { activities, applyReward, initialLedger, REWARD_CAP } from './rewards';

// Keep the established key so existing saves at the same origin remain compatible.
export const REALM_KEY = 'carpe-acta.dev.realm.v1';
export type RealmEnvelope = { version: 1; revision: number; mutationId: string; state: Realm };
export type RecoveryReason = 'invalid' | 'unsupported' | 'storage' | 'locking' | 'missing' | 'conflict';
export class RealmStorageError extends Error {
  constructor(public code: RecoveryReason) { super(code); }
}
function requireValid(value: unknown): asserts value {
  if (!value) throw new RealmStorageError('invalid');
}
function record(value: unknown): asserts value is Record<string, unknown> {
  requireValid(value !== null && typeof value === 'object' && !Array.isArray(value));
}
function shape(value: unknown, keys: readonly string[]): asserts value is Record<string, unknown> {
  record(value);
  requireValid(Object.keys(value).length === keys.length && keys.every(key => Object.prototype.hasOwnProperty.call(value, key)));
}
const integer = (value: unknown, max = Number.MAX_SAFE_INTEGER): value is number => typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 && value <= max;
const identity = (value: unknown): value is string => typeof value === 'string' && value.length > 0;
function ids(value: unknown, allowed: readonly string[]) {
  requireValid(Array.isArray(value) && value.every(id => allowed.includes(id)) && new Set(value).size === value.length);
}
/** Reject, never repair or truncate. All current domain quantities are exact safe integers. */
export function validateRealm(value: unknown): asserts value is Realm {
  shape(value, ['village', 'rewards', 'xp', 'sequence', 'journal']);
  const v = value.village, r = value.rewards;
  shape(v, ['stock', 'levels', 'explored', 'research', 'destinations', 'contracts']);
  shape(v.stock, resources); shape(v.levels, buildings);
  const stock = v.stock, levels = v.levels;
  requireValid(resources.every(key => integer(stock[key])) && buildings.every(key => integer(levels[key], MAX_LEVEL)));
  requireValid((v.levels.hall as number) >= 1 && integer(v.explored, 3));
  ids(v.research, researchCatalog.map(item => item.id));
  ids(v.destinations, destinations.map(item => item.id));
  ids(v.contracts, contracts.map(item => item.id));
  requireValid(integer(value.xp, REWARD_CAP.xp) && integer(value.sequence));
  shape(r, ['claims', 'history', 'grossCoins', 'grossXP', 'adjustment']);
  record(r.claims);
  requireValid(integer(r.grossCoins, REWARD_CAP.coins) && integer(r.grossXP, REWARD_CAP.xp) && integer(r.adjustment, r.grossCoins));
  for (const [id, claim] of Object.entries(r.claims)) {
    requireValid(activities.some(item => item.id === id));
    shape(claim, ['active', 'coins', 'xp']);
    requireValid(typeof claim.active === 'boolean' && integer(claim.coins, REWARD_CAP.coins) && integer(claim.xp, REWARD_CAP.xp));
  }
  requireValid(Array.isArray(r.history) && value.sequence >= r.history.length);
  const eventIds = new Set<string>();
  let replay = initialLedger(), wallet = { coins: 0, xp: 0 };
  // Reward history alone can reconstruct entitlements, caps, outcomes and XP.
  // Spending is recorded in the village; it cannot be reconstructed from reward events.
  for (const row of [...r.history].reverse()) {
    shape(row, ['id', 'activityId', 'action', 'outcome', 'coins', 'xp']);
    requireValid(identity(row.id) && identity(row.activityId) && !eventIds.has(row.id));
    requireValid(row.action === 'complete' || row.action === 'undo');
    eventIds.add(row.id);
    const result = applyReward(replay, wallet, { id: row.id, activityId: row.activityId, action: row.action });
    const expected = result.ledger.history[0];
    requireValid(row.outcome === expected.outcome && row.coins === expected.coins && row.xp === expected.xp);
    // Identity checks use the set above; keep replay linear without copying old rows.
    replay = { ...result.ledger, history: [] }; wallet = result.wallet;
  }
  requireValid(r.grossCoins === replay.grossCoins && r.grossXP === replay.grossXP && value.xp === wallet.xp);
  requireValid(Object.keys(r.claims).length === Object.keys(replay.claims).length);
  for (const [id, claim] of Object.entries(replay.claims)) {
    const stored = r.claims[id]; record(stored);
    requireValid(stored.active === claim.active && stored.coins === claim.coins && stored.xp === claim.xp);
  }
  requireValid((v.stock.coins as number) <= wallet.coins && r.adjustment <= r.grossCoins - wallet.coins && (r.adjustment === 0 || v.stock.coins === 0));
  requireValid(Array.isArray(value.journal) && value.journal.length <= 8);
  let previous = Infinity;
  for (const event of value.journal) {
    record(event);
    shape(event, event.kind === 'built' ? ['id', 'kind', 'building'] : ['id', 'kind', 'stage']);
    requireValid(integer(event.id) && event.id > 0 && event.id <= value.sequence && event.id < previous);
    previous = event.id;
    requireValid(event.kind === 'built' ? buildings.includes(event.building as typeof buildings[number]) : event.kind === 'returned' && integer(event.stage, v.explored as number) && event.stage > 0);
  }
}
export function parseRealm(raw: string): RealmEnvelope {
  let value: unknown;
  try { value = JSON.parse(raw); } catch { throw new RealmStorageError('invalid'); }
  record(value);
  if (value.version !== 1) throw new RealmStorageError('unsupported');
  shape(value, ['version', 'revision', 'mutationId', 'state']);
  requireValid(integer(value.revision) && identity(value.mutationId));
  validateRealm(value.state);
  return value as RealmEnvelope;
}
export type RealmEnvironment = {
  storage: () => Pick<Storage, 'getItem' | 'setItem'>;
  locks?: Pick<LockManager, 'request'>;
  uuid: () => string;
};
export type RealmSnapshot = { raw: string; envelope: RealmEnvelope };
export class RealmStorage {
  constructor(private env: RealmEnvironment) {}
  get coordinated() { return Boolean(this.env.locks); }
  readRaw(): string | null {
    try { return this.env.storage().getItem(REALM_KEY); } catch { throw new RealmStorageError('storage'); }
  }
  private locked<T>(work: () => T): Promise<T> {
    if (!this.env.locks) return Promise.reject(new RealmStorageError('locking'));
    return this.env.locks.request(REALM_KEY, work);
  }
  private write(envelope: RealmEnvelope): RealmSnapshot {
    const raw = JSON.stringify(envelope);
    parseRealm(raw); // Also refuse unsafe arithmetic/overflow in a transition.
    try { this.env.storage().setItem(REALM_KEY, raw); } catch { throw new RealmStorageError('storage'); }
    return { raw, envelope };
  }
  async load(allowInitialize: boolean): Promise<RealmSnapshot> {
    return this.locked(() => {
      const raw = this.readRaw();
      if (raw !== null) return { raw, envelope: parseRealm(raw) };
      if (!allowInitialize) throw new RealmStorageError('missing');
      return this.write({ version: 1, revision: 0, mutationId: this.env.uuid(), state: initialRealm() });
    });
  }
  async save(base: RealmSnapshot, state: Realm, reset = false): Promise<RealmSnapshot> {
    return this.locked(() => {
      const raw = this.readRaw();
      if (raw === null) throw new RealmStorageError('missing');
      const current = parseRealm(raw);
      // Compare the complete baseline as well as revision: reset, replacement and ABA
      // writes must never resurrect an old village. No silent merge or action replay.
      if (raw !== base.raw) throw new RealmStorageError('conflict');
      if (!reset && JSON.stringify(state) === JSON.stringify(current.state)) return { raw, envelope: current };
      return this.write({ version: 1, revision: current.revision + 1, mutationId: this.env.uuid(), state });
    });
  }
}
