import { initialRealm, type Realm } from './model';
import { parseRealm, RealmStorage, RealmStorageError, type RealmSnapshot, type RecoveryReason } from './persistence';
export type SaveStatus = 'saving' | 'saved' | 'failed' | 'newer' | 'recovery';
export type RealmView = { state: Realm; status: SaveStatus; reason?: RecoveryReason };
type Pending = { base: RealmSnapshot; state: Realm; reset: boolean };
/** A failed action remains a recoverable candidate, never a partially applied village. */
export class RealmStore {
  private view: RealmView = { state: initialRealm(), status: 'saving' };
  private base?: RealmSnapshot;
  private pending?: Pending;
  private observedRaw: string | null = null;
  private listeners = new Set<() => void>();
  private busy = false;
  private initialized?: Promise<void>;
  constructor(private storage: RealmStorage) {}
  getSnapshot = () => this.view;
  subscribe = (listener: () => void) => { this.listeners.add(listener); return () => { this.listeners.delete(listener); }; };
  private publish(view: RealmView) { this.view = view; this.listeners.forEach(listener => listener()); }
  private fail(error: unknown) {
    const reason = error instanceof RealmStorageError ? error.code : 'storage';
    this.publish({ state: this.view.state, status: reason === 'conflict' ? 'newer' : reason === 'storage' ? 'failed' : 'recovery', reason });
  }
  initialize = () => this.initialized ??= this.load(true);
  private async load(initial: boolean) {
    if (this.busy) return;
    this.busy = true;
    this.publish({ ...this.view, status: 'saving', reason: undefined });
    try {
      this.observedRaw = this.storage.readRaw();
      // Even browsers without locks may inspect/export an existing valid village.
      if (!this.storage.coordinated && this.observedRaw !== null) {
        this.publish({ state: parseRealm(this.observedRaw).state, status: 'recovery', reason: 'locking' });
        return;
      }
      const next = await this.storage.load(initial && !this.base && this.observedRaw === null);
      this.base = next; this.pending = undefined; this.observedRaw = next.raw;
      this.publish({ state: next.envelope.state, status: 'saved' });
    } catch (error) { this.fail(error); }
    finally { this.busy = false; if (this.view.status === 'saved') this.check(); }
  }
  /** Explicitly accepts the stored snapshot, discarding an unsaved candidate. */
  reload = () => this.load(false);
  async change(action: (state: Realm) => Realm, reset = false): Promise<Realm | null> {
    if (this.busy || this.view.status !== 'saved' || !this.base) return null;
    const state = action(this.base.envelope.state);
    this.pending = { base: this.base, state, reset };
    return this.persist();
  }
  private async persist(): Promise<Realm | null> {
    if (this.busy || !this.pending) return null;
    this.busy = true;
    const pending = this.pending;
    this.publish({ ...this.view, status: 'saving', reason: undefined });
    try {
      const next = await this.storage.save(pending.base, pending.state, pending.reset);
      this.base = next; this.pending = undefined; this.observedRaw = next.raw;
      this.publish({ state: next.envelope.state, status: 'saved' });
      return next.envelope.state;
    } catch (error) { this.fail(error); return null; }
    finally { this.busy = false; if (this.view.status === 'saved') this.check(); }
  }
  retry = async () => {
    if (this.pending) await this.persist();
    else await this.load(!this.base && this.observedRaw === null);
  };
  /** Storage events are hints only; old/new event payloads can arrive out of order. */
  check = () => {
    if (this.busy) return; // save/load re-read under the lock; queued events recheck afterwards.
    try {
      const raw = this.storage.readRaw();
      this.observedRaw = raw;
      if (!this.base || raw === this.base.raw) return;
      if (raw === null) throw new RealmStorageError('missing');
      parseRealm(raw);
      this.fail(new RealmStorageError('conflict'));
    } catch (error) { this.fail(error); }
  };
  exportRecovery = (): string => {
    let raw: string | null = this.observedRaw, readError = false;
    try { raw = this.storage.readRaw(); } catch { readError = true; }
    return JSON.stringify({ format: 'carpe-acta.realm-recovery', version: 1, storageReadFailed: readError,
      storedRaw: raw, lastObservedRaw: this.observedRaw, committed: this.base?.envelope ?? null,
      currentState: this.view.state, pending: this.pending ? { base: this.pending.base.envelope, state: this.pending.state, reset: this.pending.reset } : null }, null, 2);
  };
}
