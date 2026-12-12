import type { SupabaseClient } from '@supabase/supabase-js';
import { parseRealm, validateRealm, type RealmEnvelope } from './persistence';
import type { Realm } from './model';

export type CloudReason = 'network' | 'access' | 'unavailable' | 'invalid' | 'unsupported' | 'conflict' | 'journal';
export class CloudError extends Error {
  constructor(public code: CloudReason, public raw?: unknown) { super(code); }
}
export type CloudOperation = { owner: string; expected: number; mutation: string; state: Realm };
export interface AccountAdapter {
  readonly owner: string;
  read(): Promise<RealmEnvelope | null>;
  save(operation: CloudOperation): Promise<RealmEnvelope>;
}
/** Owner is fixed for this adapter; the database also checks it against auth.uid(). */
export class SupabaseRealmStorage implements AccountAdapter {
  constructor(private client: SupabaseClient, readonly owner: string) {}
  private async rpc(name: string, args: Record<string, unknown>): Promise<unknown> {
    try {
      const { data, error } = await this.client.rpc(name, args).abortSignal(AbortSignal.timeout(15000));
      if (error) {
        const code = error.code === 'PT409' ? 'conflict' : error.code === '42501' || error.code === 'PGRST301' ? 'access'
          : error.code === 'PGRST202' || error.code === '42883' ? 'unavailable'
          : error.code === '22023' ? 'invalid' : 'network';
        throw new CloudError(code);
      }
      return data;
    } catch (error) { if (error instanceof CloudError) throw error; throw new CloudError('network'); }
  }
  private snapshot(data: unknown): RealmEnvelope {
    try { return parseRealm(JSON.stringify(data)); }
    catch (error) { throw new CloudError(error instanceof Error && error.message === 'unsupported' ? 'unsupported' : 'invalid', data); }
  }
  async read() {
    const data = await this.rpc('read_realm', { p_owner: this.owner });
    return data === null ? null : this.snapshot(data);
  }
  async save(operation: CloudOperation) {
    if (operation.owner !== this.owner) throw new CloudError('access');
    validateRealm(operation.state);
    return this.snapshot(await this.rpc('write_realm', { p_owner: this.owner, p_expected: operation.expected,
      p_mutation: operation.mutation, p_version: 1, p_state: operation.state }));
  }
}
