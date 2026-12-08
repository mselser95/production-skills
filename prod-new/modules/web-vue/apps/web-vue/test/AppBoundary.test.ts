// provenance: candidate; ttl: 2027-06-30; subject: an error thrown while a screen renders is caught by the App, replaced by one fixed message with no detail of the error, and the page keeps its one main and one h1
import { render, screen } from '@testing-library/vue';
import { flushPromises } from '@vue/test-utils';
import { describe, expect, it, vi } from 'vitest';
import App from '../src/App.vue';
import { fakeSource } from './support/fakes.ts';

vi.mock('../src/screens/AccountSummary.vue', () => ({
  default: {
    setup: () => () => {
      throw new Error('secret-internal-detail');
    },
  },
}));

describe('the error boundary', () => {
  it('shows one fixed alert, nothing of the error, and keeps the page frame', async () => {
    const logged = vi.spyOn(console, 'warn').mockImplementation(() => undefined);
    render(App, { props: { source: fakeSource().source, accountId: 4821 } });
    await flushPromises();
    expect(screen.getByRole('alert').textContent).toBe('Something went wrong in the app. Reload the page to try again.');
    expect(document.body.textContent).not.toContain('secret-internal-detail');
    expect(screen.getAllByRole('main')).toHaveLength(1);
    expect(screen.getAllByRole('heading', { level: 1 })).toHaveLength(1);
    logged.mockRestore();
  });
});
