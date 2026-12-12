import { useRef, useState } from 'react';
import type { Locale } from '../i18n/locales';
import { accountCopy } from './accountCopy';
import { persistenceCopy } from './persistenceCopy';
import type { AccountRealmStore, AccountView } from './accountStore';
export function AccountSaveStatus({ store, view, locale }: { store: AccountRealmStore; view: AccountView; locale: Locale }) {
  const c = accountCopy[locale], p = persistenceCopy[locale], compact = view.status === 'cloud';
  const [fallback, setFallback] = useState('');
  const section = useRef<HTMLElement>(null);
  const dialog = useRef<HTMLDialogElement>(null);
  const trigger = useRef<HTMLButtonElement>(null);
  function download() {
    const data = store.exportRecovery();
    try {
      const url = URL.createObjectURL(new Blob([data], { type: 'application/json' }));
      const link = document.createElement('a'); link.href = url; link.download = 'carpe-acta-realm-account-recovery.json'; link.click();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
    } catch { setFallback(data); }
  }
  const busy = view.status === 'saving' || view.status === 'loading';
  const explanation = view.status === 'empty' ? view.guest === 'none' ? c.noGuest : view.guest === 'recovery' ? c.guestRecovery : c.emptyHelp : view.reason === 'conflict' ? c.conflictHelp : view.reason ? c[view.reason] : c.help;
  return <section ref={section} tabIndex={-1} className={`realm-save ${compact ? 'realm-save-compact' : 'realm-paper'}`} aria-label={c.label}>
    <div role="status" aria-live="polite" aria-atomic="true" aria-label={c.label}><strong>{c[view.status]}</strong>{!compact && <p>{explanation}</p>}</div>
    {compact ? <details className="realm-save-options"><summary>{p.options}</summary><p>{c.help}</p><button onClick={download}>{p.export}</button></details> : <div className="realm-save-actions">
      {view.status === 'empty' && <>{view.guest === 'available' && <button onClick={() => void store.create(true)}>{c.transfer}</button>}<button onClick={() => void store.create(false)}>{c.fresh}</button></>}
      {!busy && view.status !== 'empty' && <><button onClick={() => void store.retry()}>{c.retry}</button><button ref={trigger} onClick={() => view.pending || view.status === 'recovery' ? dialog.current?.showModal() : void store.reload()}>{c.reload}</button></>}
      <button onClick={download}>{p.export}</button>
    </div>}
    {fallback && <label>{p.exportFailed}<textarea aria-label={p.recoveryData} readOnly value={fallback} onFocus={event => event.target.select()}/></label>}
    <dialog className="realm-reset" ref={dialog} aria-labelledby="realm-cloud-confirm" aria-describedby="realm-cloud-confirm-description" onClose={() => (trigger.current ?? section.current)?.focus()}><h2 id="realm-cloud-confirm">{c.reload}</h2><p id="realm-cloud-confirm-description">{c.confirm}</p><form method="dialog"><button autoFocus>{c.cancel}</button><button onClick={() => void store.reload()}>{c.accept}</button></form></dialog>
  </section>;
}
