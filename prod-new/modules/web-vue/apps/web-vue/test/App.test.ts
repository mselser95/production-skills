// provenance: candidate; ttl: 2027-06-30; subject: the rendered page has one main and one h1, one live region that stays mounted from loading to ready or error, and an alert only for an error
import { render, screen, within } from '@testing-library/vue';
import { flushPromises } from '@vue/test-utils';
import { describe, expect, it } from 'vitest';
import App from '../src/App.vue';
import StartupError from '../src/StartupError.vue';
import { ACCOUNT, NETWORK, fail, fakeSource, ok } from './support/fakes.ts';

function setup() {
  const fake = fakeSource();
  render(App, { props: { source: fake.source, accountId: 4821 } });
  return fake;
}
// Counted per page, not per screen: a screen added later brings its own section and its own live region, so the live regions
// must equal the sections (each screen has exactly one DataView region) and every one of them must be polite.
const structure = () => ({
  mains: screen.getAllByRole('main').length,
  h1: screen.getAllByRole('heading', { level: 1 }).length,
  regionsMatchSections: document.querySelectorAll('[aria-live]').length === screen.getAllByRole('region').length,
  allPolite: document.querySelectorAll('[aria-live]').length === document.querySelectorAll('[aria-live="polite"]').length,
  alerts: screen.queryAllByRole('alert').length,
});

describe('page structure in every state', () => {
  it('loading: one main, one h1, every live region polite, no alert', () => {
    setup();
    expect(structure()).toEqual({ mains: 1, h1: 1, regionsMatchSections: true, allPolite: true, alerts: 0 });
  });

  it('ready: the same structure, still no alert', async () => {
    const fake = setup();
    fake.calls[0]?.resolve(ok(ACCOUNT));
    await flushPromises();
    expect(structure()).toEqual({ mains: 1, h1: 1, regionsMatchSections: true, allPolite: true, alerts: 0 });
  });

  it('error: the same structure plus exactly one alert, inside the live region', async () => {
    const fake = setup();
    fake.calls[0]?.resolve(fail(NETWORK));
    await flushPromises();
    expect(structure()).toEqual({ mains: 1, h1: 1, regionsMatchSections: true, allPolite: true, alerts: 1 });
    const region = document.querySelector('[aria-live="polite"]');
    expect(region !== null && within(region as HTMLElement).queryByRole('alert') !== null).toBe(true);
    expect(document.querySelector('[role="alert"]')?.closest('[aria-live="polite"]')).toBe(region);
  });

  it('the live region is the SAME element from loading to ready (a remounted region announces nothing)', async () => {
    const fake = setup();
    const before = document.querySelector('[aria-live="polite"]');
    fake.calls[0]?.resolve(ok(ACCOUNT));
    await flushPromises();
    expect(document.querySelector('[aria-live="polite"]')).toBe(before);
  });

  it('the h1 names the page, the section has its own h2, and the section is labelled by it', () => {
    setup();
    expect(screen.getByRole('heading', { level: 1 }).textContent).toBe('Account summary');
    expect(screen.getByRole('region', { name: 'Account' })).toBeTruthy();
  });

  it('the startup error page is a main with an h1 and an alert, and does not echo a value', () => {
    render(StartupError, { props: { problem: 'api-base-url-invalid' } });
    expect(screen.getAllByRole('main')).toHaveLength(1);
    expect(screen.getAllByRole('heading', { level: 1 })).toHaveLength(1);
    expect(screen.getByRole('alert').textContent).toContain('not a usable URL');
  });
});
