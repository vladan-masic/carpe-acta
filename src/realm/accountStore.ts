import { initialRealm, type Realm } from './model';
import { parseRealm, validateRealm, REALM_KEY, RealmStorageError, type RealmEnvelope } from './persistence';
import { CloudError, type AccountAdapter, type CloudOperation, type CloudReason } from './accountStorage';

export type AccountStatus = 'loading' | 'empty' | 'cloud' | 'saving' | 'offline' | 'conflict' | 'recovery';
export type AccountView = { state: Realm; status: AccountStatus; reason?: CloudReason; pending: boolean; guest: 'none' | 'available' | 'recovery' };
export type AccountEnvironment = { journal: () => Pick<Storage, 'getItem' | 'setItem' | 'removeItem'>; guest: () => Pick<Storage, 'getItem'>; uuid: () => string };
export const accountJournalKey = (owner: string) => `carpe-acta.realm.pending.v1:${owner}`;
/** Cloud state is confirmed-only. An owner-scoped tab journal survives uncertain saves/reloads. */
export class AccountRealmStore {
  private view: AccountView = { state: initialRealm(), status: 'loading', pending: false, guest: 'none' };
  private base: RealmEnvelope | null = null;
  private pending?: CloudOperation;
  private observed: unknown = null;
  private journalRaw: string | null = null;
  private guestRaw: string | null = null;
  private guest: AccountView['guest'] = 'none';
  private busy = false;
  private journalBlocked = false;
  private active = true;
  private generation = 0;
  private listeners = new Set<() => void>();
  constructor(private adapter: AccountAdapter, private env: AccountEnvironment) {}
  getSnapshot = () => this.view;
  subscribe = (fn: () => void) => { this.listeners.add(fn); return () => { this.listeners.delete(fn); }; };
  private publish(status: AccountStatus, reason?: CloudReason) {
    if (!this.active) return;
    this.view = { state: this.base?.state ?? initialRealm(), status, reason, pending: Boolean(this.pending), guest: this.guest };
    this.listeners.forEach(fn => fn());
  }
  private fail(error: unknown) {
    const reason = error instanceof CloudError ? error.code : error instanceof RealmStorageError ? error.code === 'unsupported' ? 'unsupported' : 'invalid' : 'network';
    if (reason === 'journal') this.journalBlocked = true;
    if (error instanceof CloudError && error.raw !== undefined) this.observed = error.raw;
    this.publish(reason === 'conflict' ? 'conflict' : reason === 'network' ? 'offline' : 'recovery', reason);
  }
  deactivate = () => {
    this.active = false; this.generation++; this.busy = false; this.journalBlocked = false;
    this.base = null; this.pending = undefined; this.observed = null; this.journalRaw = null; this.guestRaw = null; this.guest = 'none';
    this.view = { state: initialRealm(), status: 'loading', pending: false, guest: 'none' };
  };
  private inspectGuest() {
    try {
      this.guestRaw = this.env.guest().getItem(REALM_KEY);
      if (this.guestRaw === null) this.guest = 'none';
      else { parseRealm(this.guestRaw); this.guest = 'available'; }
    } catch { this.guest = 'recovery'; }
  }
  initialize = async () => {
    this.active = true;
    try {
      this.journalRaw = this.env.journal().getItem(accountJournalKey(this.adapter.owner));
      if (this.journalRaw !== null) {
        let value: CloudOperation;
        try {
          value = JSON.parse(this.journalRaw);
          if (value.owner !== this.adapter.owner || !Number.isSafeInteger(value.expected) || value.expected < 0 ||
            typeof value.mutation !== 'string' || !/^[0-9a-f-]{36}$/i.test(value.mutation)) throw new Error();
          validateRealm(value.state);
        } catch { throw new CloudError('journal'); }
        this.pending = value;
      }
    } catch (error) { this.fail(error instanceof CloudError ? error : new CloudError('journal')); return; }
    this.journalBlocked = false;
    this.publish('loading');
    await this.refresh();
  };
  /** Automatic refresh never discards an uncertain operation. */
  refresh = async () => {
    if (!this.active || this.busy || this.journalBlocked) return;
    this.busy = true; const generation = this.generation;
    this.publish('loading');
    try {
      const next = await this.adapter.read();
      if (!this.active || generation !== this.generation) return;
      this.observed = next;
      if (!next && (this.base || (this.pending?.expected ?? 0) > 0)) throw new CloudError('invalid', null);
      if (this.pending) {
        this.base = next;
        const conflict = next && next.revision > this.pending.expected && next.mutationId !== this.pending.mutation;
        this.publish(conflict ? 'conflict' : 'offline', conflict ? 'conflict' : 'network'); return;
      }
      this.base = next; if (!next) this.inspectGuest(); this.publish(next ? 'cloud' : 'empty');
    } catch (error) { if (generation === this.generation) this.fail(error); }
    finally { if (generation === this.generation) this.busy = false; }
  };
  private async begin(state: Realm): Promise<Realm | null> {
    if (this.busy || !this.active || !['cloud', 'empty'].includes(this.view.status)) return null;
    try {
      validateRealm(state);
      this.pending = { owner: this.adapter.owner, expected: this.base?.revision ?? 0, mutation: this.env.uuid(), state };
      this.journalRaw = JSON.stringify(this.pending);
      this.env.journal().setItem(accountJournalKey(this.adapter.owner), this.journalRaw);
    } catch (error) { this.fail(error instanceof RealmStorageError ? error : new CloudError('journal')); return null; }
    return this.persist();
  }
  change = async (action: (state: Realm) => Realm, _reset = false) => {
    if (this.view.status !== 'cloud' || this.busy || !this.active || !this.base) return null;
    return this.begin(action(this.base.state));
  };
  create = async (transfer: boolean) => {
    if (this.view.status !== 'empty' || this.busy || !this.active) return null;
    try {
      if (!transfer) return this.begin(initialRealm());
      this.guestRaw = this.env.guest().getItem(REALM_KEY);
      if (this.guestRaw === null) throw new CloudError('invalid');
      return this.begin(parseRealm(this.guestRaw).state);
    } catch (error) { this.fail(error); return null; }
  };
  private async persist(): Promise<Realm | null> {
    if (!this.active || this.busy || !this.pending) return null;
    this.busy = true; const generation = this.generation, operation = this.pending;
    this.publish('saving');
    try {
      // Also retry writing the journal if browser storage previously failed.
      try { this.env.journal().setItem(accountJournalKey(this.adapter.owner), JSON.stringify(operation)); }
      catch { throw new CloudError('journal'); }
      const next = await this.adapter.save(operation);
      if (!this.active || generation !== this.generation) return null;
      this.observed = next;
      try { this.env.journal().removeItem(accountJournalKey(this.adapter.owner)); }
      catch { throw new CloudError('journal'); }
      this.journalRaw = null; this.pending = undefined; this.base = next; this.journalBlocked = false;
      this.publish('cloud'); return next.state;
    } catch (error) { if (generation === this.generation) this.fail(error); return null; }
    finally { if (generation === this.generation) this.busy = false; }
  }
  retry = async () => { if (this.pending) await this.persist(); else await this.initialize(); };
  /** UI requires explicit confirmation before abandoning a candidate. Read succeeds first. */
  reload = async () => {
    if (!this.active || this.busy) return;
    this.busy = true; const generation = this.generation; this.publish('loading');
    try {
      const next = await this.adapter.read();
      if (!this.active || generation !== this.generation) return;
      if (this.base && !next) throw new CloudError('invalid');
      try { this.env.journal().removeItem(accountJournalKey(this.adapter.owner)); } catch { throw new CloudError('journal'); }
      this.base = next; this.pending = undefined; this.journalRaw = null; this.observed = next; this.journalBlocked = false;
      if (!next) this.inspectGuest();
      this.publish(next ? 'cloud' : 'empty');
    } catch (error) { if (generation === this.generation) this.fail(error); }
    finally { if (generation === this.generation) this.busy = false; }
  };
  offline = () => { if (!this.busy && this.active && !['recovery', 'conflict'].includes(this.view.status)) this.publish('offline', 'network'); };
  exportRecovery = () => JSON.stringify({ format: 'carpe-acta.realm-account-recovery', version: 1,
    owner: this.adapter.owner, committed: this.base, pending: this.pending ?? null, observed: this.observed,
    pendingRaw: this.journalRaw, guestRaw: this.guestRaw, guestStatus: this.guest }, null, 2);
}
