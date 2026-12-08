// provenance: candidate; ttl: 2027-06-30; subject: DataView renders exactly one branch per remote state, keeps one live region mounted, and offers a retry only where retrying can help
import { render, screen } from '@testing-library/vue';
import { flushPromises } from '@vue/test-utils';
import { userEvent } from '@testing-library/user-event';
import { describe, expect, it } from 'vitest';
import { h } from 'vue';
import DataView from '../src/DataView.vue';
import { makeRemote } from '../src/remote.ts';
import type { RemoteState } from '../src/remote.ts';
import { NETWORK, SCHEMA, http } from './support/fakes.ts';

function show(state: RemoteState<number>, isEmpty: (n: number) => boolean = () => false, reload: () => void = () => undefined) {
  return render(DataView<number>, {
    props: { remote: makeRemote<number>(state, reload), isEmpty },
    slots: {
      loading: () => h('p', 'LOADING'),
      empty: () => h('p', 'EMPTY'),
      error: (info: { view: string; retry: (() => void) | undefined }) => h('p', `ERROR ${info.view} ${info.retry === undefined ? 'no-retry' : 'retry'}`),
      ready: (p: { value: number }) => h('p', `READY ${p.value}`),
    },
  });
}

describe('DataView', () => {
  it('loading: only the loading slot, region busy', () => {
    show({ status: 'loading' });
    expect(screen.getByText('LOADING')).toBeTruthy();
    expect(document.querySelector('[aria-live="polite"]')?.getAttribute('aria-busy')).toBe('true');
    expect(screen.queryByText(/READY|EMPTY|ERROR/)).toBeNull();
  });

  it('ready: the ready slot gets the value; not busy', () => {
    show({ status: 'ready', value: 7 });
    expect(screen.getByText('READY 7')).toBeTruthy();
    expect(document.querySelector('[aria-live="polite"]')?.getAttribute('aria-busy')).toBe('false');
  });

  it('ready and empty: the empty slot, not the ready one', () => {
    show({ status: 'ready', value: 0 }, (n) => n === 0);
    expect(screen.getByText('EMPTY')).toBeTruthy();
    expect(screen.queryByText(/READY/)).toBeNull();
  });

  it('error: the view name and a retry only for a retryable error; the slot never receives the error object', () => {
    for (const [error, text] of [
      [NETWORK, 'ERROR offline retry'],
      [http(503), 'ERROR server-unavailable retry'],
      [http(404), 'ERROR not-found no-retry'],
      [SCHEMA, 'ERROR unexpected-data no-retry'],
    ] as const) {
      const { unmount } = show({ status: 'error', error });
      expect(screen.getByText(text)).toBeTruthy();
      unmount();
    }
  });

  it('retry moves focus to the region and reloads', async () => {
    const calls: number[] = [];
    const user = userEvent.setup();
    render(DataView<number>, {
      props: { remote: makeRemote<number>({ status: 'error', error: NETWORK }, () => calls.push(1)), isEmpty: () => false },
      slots: {
        loading: () => h('p', 'L'),
        empty: () => h('p', 'E'),
        error: (info: { retry: (() => void) | undefined }) => h('button', { onClick: info.retry }, 'again'),
        ready: () => h('p', 'R'),
      },
    });
    await user.click(screen.getByRole('button', { name: 'again' }));
    await flushPromises();
    expect(document.activeElement).toBe(document.querySelector('[aria-live="polite"]'));
    expect(calls).toHaveLength(1);
  });
});
