// @vitest-environment jsdom
import { afterEach, expect, it, vi } from 'vitest';
import { cleanup, render } from '@testing-library/react';
import { RealmPage } from '../src/realm/RealmPage';
// Existing presentation/persistence cases exercise the browser-local guest scope.
vi.mock('../src/auth/client', () => ({ getSupabaseClient: () => null }));
import { realmCopy } from '../src/realm/copy';
import { resources } from '../src/realm/model';
import { resourceArtwork } from '../src/realm/ResourceArtwork';

afterEach(() => { cleanup(); localStorage.clear(); });
it.each(['en', 'sr-Latn'] as const)('retains localized resource and hero information alongside decorative artwork in %s', locale => {
  localStorage.setItem('carpe-acta-locale', locale);
  const { container } = render(<RealmPage/>);
  const c = realmCopy[locale];
  for (const key of resources) {
    const balance = container.querySelector(`.realm-balance.realm-${key}`)!;
    expect(balance.textContent).toContain(c.resources[key]);
    expect(balance.querySelector('img')?.getAttribute('src')).toBe(resourceArtwork[key]);
  }
  for (const image of container.querySelectorAll('.realm-resource-icon, .realm-hero-portrait')) {
    expect(image.getAttribute('alt')).toBe('');
    expect(image.getAttribute('aria-hidden')).toBe('true');
  }
  expect(container.querySelector('.realm-hero-profile')?.textContent).toContain(c.heroName);
  expect(container.querySelector('progress')?.getAttribute('aria-label')).toBe(c.xp);
  expect(container.querySelectorAll('.realm-cost .realm-resource-icon').length).toBeGreaterThan(0);
  expect(container.querySelectorAll('.realm-supply-grid .realm-resource-icon')).toHaveLength(8);
  expect(container.querySelectorAll('.realm-resource-line .realm-resource-icon').length).toBeGreaterThan(0);
});
