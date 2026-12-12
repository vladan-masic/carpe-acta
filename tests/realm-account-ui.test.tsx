// @vitest-environment jsdom
import { StrictMode } from 'react';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { RealmPage } from '../src/realm/RealmPage';
import { initialRealm, reward } from '../src/realm/model';
import { REALM_KEY, type RealmEnvelope } from '../src/realm/persistence';
import { accountCopy } from '../src/realm/accountCopy';
import { realmCopy } from '../src/realm/copy';
const context = vi.hoisted(() => ({ auth: {} as any }));
vi.mock('../src/hooks/useAuth', () => ({ useAuth: () => context.auth }));
let rows: Record<string, RealmEnvelope | null>;
let error: { code: string } | null;
const a = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', b = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const earned = reward(initialRealm(), { id: 'qa-event', activityId: 'sample-task-1', action: 'complete' });
const session = (id: string) => ({ user: { id, email: `${id}@qa.invalid`, user_metadata: {} } });
const rpc = vi.fn((name: string, args: any) => ({ abortSignal: async () => {
  if (error) return { data: null, error };
  if (name === 'write_realm') rows[args.p_owner] = { version: 1, revision: args.p_expected + 1, mutationId: args.p_mutation, state: args.p_state };
  return { data: rows[args.p_owner] ?? null, error: null };
} }));
beforeEach(() => {
  rows = {}; error = null; localStorage.clear(); sessionStorage.clear(); rpc.mockClear();
  context.auth = { session: session(a), client: { rpc }, loading: false, recovering: false, error: null, clearError: vi.fn() };
  vi.stubGlobal('matchMedia', () => ({ matches: false }));
  Object.defineProperty(navigator, 'locks', { configurable: true, get: () => ({ request: async (_: string, fn: () => unknown) => fn() }) });
  HTMLDialogElement.prototype.showModal = function () { this.open = true; };
});
afterEach(() => { cleanup(); vi.restoreAllMocks(); vi.unstubAllGlobals(); });
it('removes account state and recovery text immediately on account switch and sign-out', async () => {
  rows[a] = { version: 1, revision: 1, mutationId: 'qa', state: earned };
  const app = render(<RealmPage/>); await screen.findByText('Saved to account'); expect(screen.getByText('Reward history (1)')).toBeTruthy();
  fireEvent.change(screen.getByRole('combobox', { name: 'Theme' }), { target: { value: 'dark' } });
  context.auth = { ...context.auth, session: session(b) }; app.rerender(<RealmPage/>);
  expect(screen.queryByText('Reward history (1)')).toBeNull(); await screen.findByText('Choose your account village');
  expect(document.documentElement.dataset.theme).toBe('dark');
  context.auth = { ...context.auth, session: null }; app.rerender(<RealmPage/>);
  await screen.findByText('Saved locally'); expect(screen.queryByText('Reward history (1)')).toBeNull();
  expect(JSON.parse(localStorage.getItem(REALM_KEY)!).state.xp).toBe(0);
});
it('does not expose guest or account gameplay while authentication initializes', () => {
  context.auth.loading = true; render(<RealmPage/>);
  expect(screen.getByRole('status').textContent).toBe('Checking your account…'); expect(document.querySelector('.realm-game-controls')).toBeNull();
});
it('survives Strict Mode effect cleanup without applying obsolete reads', async () => {
  rows[a] = { version: 1, revision: 2, mutationId: 'qa', state: earned };
  render(<StrictMode><RealmPage/></StrictMode>); await screen.findByText('Saved to account');
  expect(screen.getByText('Reward history (1)')).toBeTruthy();
});
it.each(['en', 'sr-Latn'] as const)('uses explicit transfer and accessible localized status in %s', async locale => {
  localStorage.setItem('carpe-acta-locale', locale); const c = accountCopy[locale];
  const raw = JSON.stringify({ version: 1, revision: 1, mutationId: 'guest', state: earned }); localStorage.setItem(REALM_KEY, raw);
  render(<RealmPage/>); await screen.findByText(c.empty);
  expect(document.querySelector('.realm-game-controls')?.hasAttribute('disabled')).toBe(true);
  await act(async () => fireEvent.click(screen.getByRole('button', { name: c.transfer })));
  const status = screen.getByRole('status', { name: c.label }); expect(status.textContent).toBe(c.cloud);
  expect(status.getAttribute('aria-live')).toBe('polite'); expect(status.closest('section')?.classList.contains('realm-save-compact')).toBe(true);
  expect(localStorage.getItem(REALM_KEY)).toBe(raw); expect(rows[a]?.state).toEqual(earned);
});
it.each(['en', 'sr-Latn'] as const)('blocks conflicts, preserves the action, and requires discard confirmation in %s', async locale => {
  localStorage.setItem('carpe-acta-locale', locale); const c = accountCopy[locale];
  rows[a] = { version: 1, revision: 1, mutationId: 'qa', state: initialRealm() };
  render(<RealmPage/>); await screen.findByText(c.cloud); error = { code: 'PT409' };
  await act(async () => fireEvent.click(screen.getByRole('button', { name: realmCopy[locale].simulate, exact: true })));
  expect(screen.getByText(c.conflict)).toBeTruthy(); expect(document.querySelector('.realm-game-controls')?.hasAttribute('disabled')).toBe(true);
  fireEvent.click(screen.getByRole('button', { name: c.reload })); expect(screen.getByRole('dialog', { name: c.reload })).toBeTruthy();
  expect(screen.getByText(c.confirm)).toBeTruthy(); expect(sessionStorage.length).toBe(1);
});
it('keeps a missing migration recoverable, with no guest fallback or writes', async () => {
  error = { code: 'PGRST202' }; render(<RealmPage/>); await screen.findByText(accountCopy.en.unavailable);
  expect(document.querySelector('.realm-game-controls')?.hasAttribute('disabled')).toBe(true);
  expect(localStorage.getItem(REALM_KEY)).toBeNull(); expect(rpc.mock.calls.every(call => call[0] === 'read_realm')).toBe(true);
});
it('offers a fresh village without a misleading transfer when guest data is missing or invalid', async () => {
  const app = render(<RealmPage/>); await screen.findByText(accountCopy.en.noGuest);
  expect(screen.queryByRole('button', { name: accountCopy.en.transfer })).toBeNull(); app.unmount();
  localStorage.setItem(REALM_KEY, '{broken'); render(<RealmPage/>); await screen.findByText(accountCopy.en.guestRecovery);
  expect(screen.queryByRole('button', { name: accountCopy.en.transfer })).toBeNull();
  await act(async () => fireEvent.click(screen.getByRole('button', { name: accountCopy.en.fresh })));
  await screen.findByText(accountCopy.en.cloud); expect(localStorage.getItem(REALM_KEY)).toBe('{broken');
});
it('ignores an account read that finishes after switching accounts', async () => {
  let resolve!: (value: unknown) => void;
  rpc.mockImplementationOnce(() => ({ abortSignal: () => new Promise<any>(r => { resolve = r; }) }));
  const app = render(<RealmPage/>); await waitFor(() => expect(resolve).toBeDefined());
  context.auth = { ...context.auth, session: session(b) }; app.rerender(<RealmPage/>); await screen.findByText(accountCopy.en.empty);
  await act(async () => resolve({ data: { version: 1, revision: 1, mutationId: 'old-owner', state: earned }, error: null }));
  expect(screen.queryByText('Reward history (1)')).toBeNull(); expect(screen.getByText(accountCopy.en.empty)).toBeTruthy();
});
