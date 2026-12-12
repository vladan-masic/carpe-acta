// @vitest-environment jsdom
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { RealmPage } from '../src/realm/RealmPage';
// Existing presentation/persistence cases exercise the browser-local guest scope.
vi.mock('../src/auth/client', () => ({ getSupabaseClient: () => null }));
import { REALM_KEY, parseRealm } from '../src/realm/persistence';
import { initialRealm, reward } from '../src/realm/model';
import { persistenceCopy } from '../src/realm/persistenceCopy';
import { realmCopy } from '../src/realm/copy';
beforeEach(() => {
  localStorage.clear();
  vi.spyOn(URL, 'createObjectURL').mockImplementation(() => { throw new Error('Download unavailable'); });
  vi.stubGlobal('matchMedia', () => ({ matches: false }));
  vi.spyOn(navigator, 'locks', 'get').mockReturnValue({ request: async (_name: string, work: () => unknown) => work() } as LockManager);
});
// jsdom has no Web Locks; define the browser capability for these integration tests.
HTMLDialogElement.prototype.showModal = function () { this.open = true; };
Object.defineProperty(navigator, 'locks', { configurable: true, get: () => undefined });
afterEach(() => { cleanup(); localStorage.clear(); vi.restoreAllMocks(); vi.unstubAllGlobals(); });
async function ready(locale: 'en' | 'sr-Latn' = 'en') {
  await waitFor(() => expect(screen.getByRole('status', { name: persistenceCopy[locale].label }).textContent).toContain(persistenceCopy[locale].saved));
}
it.each(['en', 'sr-Latn'] as const)('announces successful saves, preserves progress on remount and confirms reset in %s', async locale => {
  localStorage.setItem('carpe-acta-locale', locale); const c = realmCopy[locale], p = persistenceCopy[locale];
  const view = render(<RealmPage/>); await ready(locale);
  expect(screen.getByRole('status', { name: p.label }).getAttribute('aria-live')).toBe('polite');
  await act(async () => fireEvent.click(screen.getByRole('button', { name: c.simulate, exact: true })));
  const raw = localStorage.getItem(REALM_KEY)!; expect(parseRealm(raw).state.xp).toBe(20);
  view.unmount(); render(<RealmPage/>); await ready(locale); expect(localStorage.getItem(REALM_KEY)).toBe(raw);
  const modal = vi.spyOn(HTMLDialogElement.prototype, 'showModal').mockImplementation(function (this: HTMLDialogElement) { this.open = true; });
  fireEvent.click(screen.getByRole('button', { name: c.reset })); expect(modal).toHaveBeenCalled();
  expect(screen.getByRole('dialog').getAttribute('aria-describedby')).toBe('realm-reset-description');
  expect(screen.getByText(p.reset)).toBeTruthy(); expect(localStorage.getItem(REALM_KEY)).toBe(raw);
  await act(async () => fireEvent.click(screen.getByRole('button', { name: c.confirm })));
  expect(parseRealm(localStorage.getItem(REALM_KEY)!).state).toEqual(initialRealm());
  expect(parseRealm(localStorage.getItem(REALM_KEY)!).revision).toBe(2);
});
it.each(['en', 'sr-Latn'] as const)('keeps unsupported data exportable and controls accessible in %s', async locale => {
  localStorage.setItem('carpe-acta-locale', locale); localStorage.setItem(REALM_KEY, '{"version":99,"precious":"<script>unaltered</script>"}');
  const c = persistenceCopy[locale]; render(<RealmPage/>);
  await waitFor(() => expect(screen.getByRole('status', { name: c.label }).textContent).toContain(c.recovery));
  expect(document.querySelector('.realm-game-controls')?.hasAttribute('disabled')).toBe(true);
  expect((screen.getByRole('button', { name: realmCopy[locale].reset }) as HTMLButtonElement).disabled).toBe(true);
  fireEvent.click(screen.getByRole('button', { name: c.export }));
  const data = screen.getByRole('textbox', { name: c.recoveryData }) as HTMLTextAreaElement;
  expect(JSON.parse(data.value).storedRaw).toBe(localStorage.getItem(REALM_KEY));
  expect(document.querySelector('script')).toBeNull();
});
it('shows write failure, exports the pending action and confirms only a successful retry', async () => {
  render(<RealmPage/>); await ready();
  const set = vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => { throw new Error('quota'); });
  await act(async () => fireEvent.click(screen.getByRole('button', { name: 'Complete', exact: true })));
  expect(screen.getByRole('status', { name: 'Local village save' }).textContent).toContain('Save failed');
  expect(screen.getByRole('status', { name: realmCopy.en.simulator }).textContent).toBe('');
  fireEvent.click(screen.getByRole('button', { name: 'Export recovery copy' }));
  expect(JSON.parse((screen.getByRole('textbox', { name: 'Recovery data' }) as HTMLTextAreaElement).value).pending.state.xp).toBe(20);
  set.mockRestore(); await act(async () => fireEvent.click(screen.getByRole('button', { name: 'Retry save' })));
  await ready(); expect(parseRealm(localStorage.getItem(REALM_KEY)!).state.xp).toBe(20);
});
it('treats storage events as hints, ignores obsolete payloads, and safely loads the current saved village', async () => {
  render(<RealmPage/>); await ready(); const initial = localStorage.getItem(REALM_KEY)!;
  const next = { ...JSON.parse(initial), revision: 1, mutationId: 'other-tab', state: reward(initialRealm(), { id: 'remote', activityId: 'sample-task-1', action: 'complete' }) };
  localStorage.setItem(REALM_KEY, JSON.stringify(next));
  act(() => window.dispatchEvent(new StorageEvent('storage', { key: REALM_KEY, newValue: initial })));
  expect(screen.getByRole('status', { name: 'Local village save' }).textContent).toContain('Newer village state detected');
  await act(async () => fireEvent.click(screen.getByRole('button', { name: 'Load saved village' }))); await ready();
  act(() => window.dispatchEvent(new StorageEvent('storage', { key: REALM_KEY, newValue: 'outdated' })));
  expect(screen.getByRole('status', { name: 'Local village save' }).textContent).toContain('Saved locally');
  expect(screen.getByText('Reward history (1)')).toBeTruthy();
});
it.each(['en', 'sr-Latn'] as const)('keeps saved status compact with export in a disclosure in %s', async locale => {
  localStorage.setItem('carpe-acta-locale', locale); const c = persistenceCopy[locale];
  render(<RealmPage/>); await ready(locale);
  const status = screen.getByRole('status', { name: c.label });
  expect(status.textContent).toBe(c.saved);
  expect(status.closest('section')?.classList.contains('realm-save-compact')).toBe(true);
  expect((screen.getByRole('button', { name: c.export }).closest('details') as HTMLDetailsElement).open).toBe(false);
  const raw = localStorage.getItem(REALM_KEY);
  fireEvent.click(screen.getByText(c.options));
  fireEvent.click(screen.getByRole('button', { name: c.export }));
  expect(JSON.parse((screen.getByRole('textbox', { name: c.recoveryData }) as HTMLTextAreaElement).value).storedRaw).toBe(raw);
  expect(localStorage.getItem(REALM_KEY)).toBe(raw);
});
for (const locale of ['en', 'sr-Latn'] as const) it.each(['unsupported', 'invalid'] as const)('offers only meaningful recovery controls for %s in ' + locale, async reason => {
  const raw = reason === 'unsupported' ? '{"version":99,"keep":"original"}' : '{broken';
  localStorage.setItem('carpe-acta-locale', locale); localStorage.setItem(REALM_KEY, raw);
  const c = persistenceCopy[locale]; const write = vi.spyOn(Storage.prototype, 'setItem');
  render(<RealmPage/>);
  await waitFor(() => expect(screen.getByRole('status', { name: c.label }).textContent).toContain(c[reason]));
  expect(screen.queryByRole('button', { name: c.reload })).toBeNull();
  expect(screen.queryByRole('button', { name: c.retry })).toBeNull();
  expect(screen.getByRole('button', { name: c.export })).toBeTruthy();
  expect(document.querySelector('.realm-game-controls')?.hasAttribute('disabled')).toBe(true);
  expect(screen.getByRole('status', { name: c.label }).closest('section')?.classList.contains('realm-paper')).toBe(true);
  expect(localStorage.getItem(REALM_KEY)).toBe(raw); expect(write).not.toHaveBeenCalled();
});
it.each(['en', 'sr-Latn'] as const)('uses public navigation and clear fictional simulation labeling in %s', async locale => {
  localStorage.setItem('carpe-acta-locale', locale);
  render(<RealmPage/>); await ready(locale);
  const c = realmCopy[locale];
  expect(screen.getByRole('link', { name: c.realm }).getAttribute('href')).toBe('/realm');
  expect(screen.getByRole('link', { name: c.realm }).getAttribute('aria-current')).toBe('page');
  expect(screen.getByRole('link', { name: c.tasks }).getAttribute('href')).toBe('/tasks');
  expect(screen.getByText(c.prototype)).toBeTruthy();
  expect(screen.getByText(c.isolated)).toBeTruthy();
  expect(document.querySelector('a[href^="/__"]')).toBeNull();
});
