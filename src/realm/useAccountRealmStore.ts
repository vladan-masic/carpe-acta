import { useEffect, useState, useSyncExternalStore } from 'react';
import type { SupabaseClient } from '@supabase/supabase-js';
import { AccountRealmStore } from './accountStore';
import { SupabaseRealmStorage } from './accountStorage';
export function useAccountRealmStore(client: SupabaseClient, owner: string) {
  const [store] = useState(() => new AccountRealmStore(new SupabaseRealmStorage(client, owner), {
    journal: () => window.sessionStorage, guest: () => window.localStorage, uuid: () => crypto.randomUUID(),
  }));
  const view = useSyncExternalStore(store.subscribe, store.getSnapshot);
  useEffect(() => {
    const refresh = () => { if (document.visibilityState !== 'hidden') void store.refresh(); };
    const offline = () => store.offline();
    window.addEventListener('focus', refresh); window.addEventListener('pageshow', refresh);
    window.addEventListener('online', refresh); window.addEventListener('offline', offline);
    document.addEventListener('visibilitychange', refresh);
    void store.initialize();
    return () => {
      store.deactivate();
      window.removeEventListener('focus', refresh); window.removeEventListener('pageshow', refresh);
      window.removeEventListener('online', refresh); window.removeEventListener('offline', offline);
      document.removeEventListener('visibilitychange', refresh);
    };
  }, [store]);
  return { store, ...view };
}
