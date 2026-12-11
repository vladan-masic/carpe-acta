import { useEffect, useState, useSyncExternalStore } from 'react';
import { REALM_KEY, RealmStorage } from './persistence';
import { RealmStore } from './realmStore';
export function useRealmStore() {
  const [store] = useState(() => new RealmStore(new RealmStorage({ storage: () => window.localStorage, locks: navigator.locks, uuid: () => crypto.randomUUID() })));
  const view = useSyncExternalStore(store.subscribe, store.getSnapshot);
  useEffect(() => {
    const check = () => store.check();
    const onStorage = (event: StorageEvent) => { if (event.key === REALM_KEY || event.key === null) check(); };
    window.addEventListener('storage', onStorage);
    window.addEventListener('focus', check);
    window.addEventListener('pageshow', check);
    document.addEventListener('visibilitychange', check);
    void store.initialize();
    return () => { window.removeEventListener('storage', onStorage); window.removeEventListener('focus', check); window.removeEventListener('pageshow', check); document.removeEventListener('visibilitychange', check); };
  }, [store]);
  return { store, ...view };
}
