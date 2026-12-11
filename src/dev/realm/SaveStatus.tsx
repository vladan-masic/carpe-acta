import { useState } from 'react';
import type { Locale } from '../../i18n/locales';
import { persistenceCopy } from './persistenceCopy';
import type { RealmStore, RealmView } from './realmStore';
export function SaveStatus({ store, view, locale }: { store: RealmStore; view: RealmView; locale: Locale }) {
  const c = persistenceCopy[locale];
  const compact = view.status === 'saved';
  const [fallback, setFallback] = useState('');
  function download() {
    const data = store.exportRecovery();
    try {
      const url = URL.createObjectURL(new Blob([data], { type: 'application/json' }));
      const link = document.createElement('a');
      link.href = url; link.download = 'carpe-acta-realm-recovery.json'; link.click();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
    } catch { setFallback(data); }
  }
  return <section className={`realm-save ${compact ? 'realm-save-compact' : 'realm-paper'}`} aria-label={c.label}>
    <div role="status" aria-live="polite" aria-atomic="true" aria-label={c.label}><strong>{c[view.status]}</strong>{!compact && <p>{view.reason ? c[view.reason] : c.help}</p>}</div>
    {compact ? <details className="realm-save-options"><summary>{c.options}</summary><p>{c.help}</p><button onClick={download}>{c.export}</button></details> : <div className="realm-save-actions">
      {view.status === 'failed' && <button onClick={() => void store.retry()}>{c.retry}</button>}
      {['failed', 'newer'].includes(view.status) && <button onClick={() => void store.reload()}>{c.reload}</button>}
      <button onClick={download}>{c.export}</button>
    </div>}
    {fallback && <label>{c.exportFailed}<textarea aria-label={c.recoveryData} readOnly value={fallback} onFocus={event => event.target.select()}/></label>}
  </section>;
}
