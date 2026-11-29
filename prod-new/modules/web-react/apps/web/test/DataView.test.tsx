// provenance: candidate; ttl: 2027-06-30; subject: DataView renders exactly one branch per remote state, needs all four render props to compile, and offers a retry only where retrying can help
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { describe, expect, it, vi } from 'vitest';
import type { ApiError } from '@ds-scope/api-client';
import { DataView } from '../src/DataView.tsx';
import { makeRemote } from '../src/remote.ts';
import type { Remote, RemoteState } from '../src/remote.ts';
import { NETWORK, SCHEMA, TIMEOUT, http } from './support/fakes.ts';

const remote = <T,>(state: RemoteState<T>, reload: () => void = () => undefined): Remote<T> => makeRemote(state, reload);

function view(state: RemoteState<string[]>, reload?: () => void) {
  return (
    <DataView
      remote={remote(state, reload)}
      isEmpty={(items) => items.length === 0}
      loading={() => <p>LOADING</p>}
      empty={() => <p>EMPTY</p>}
      error={(info) => (
        <div>
          <p>{`ERROR ${info.view}`}</p>
          {info.retry === undefined ? null : <button onClick={info.retry}>RETRY</button>}
        </div>
      )}
      ready={(items) => <p>{`READY ${items.join(',')}`}</p>}
    />
  );
}
const failed = (error: ApiError): RemoteState<string[]> => ({ status: 'error', error });

describe('DataView branches', () => {
  it('loading renders only the loading branch and marks the region busy', () => {
    render(view({ status: 'loading' }));
    expect(screen.getByText('LOADING')).toBeTruthy();
    expect(screen.queryByText(/READY|EMPTY|ERROR/)).toBeNull();
    expect(document.querySelector('[aria-live="polite"]')?.getAttribute('aria-busy')).toBe('true');
  });

  it('ready renders the ready branch with the value, and the region is no longer busy', () => {
    render(view({ status: 'ready', value: ['a', 'b'] }));
    expect(screen.getByText('READY a,b')).toBeTruthy();
    expect(screen.queryByText(/LOADING|EMPTY|ERROR/)).toBeNull();
    expect(document.querySelector('[aria-live="polite"]')?.getAttribute('aria-busy')).toBe('false');
  });

  it('a ready value that isEmpty renders the empty branch, not the ready one', () => {
    render(view({ status: 'ready', value: [] }));
    expect(screen.getByText('EMPTY')).toBeTruthy();
    expect(screen.queryByText(/READY|LOADING|ERROR/)).toBeNull();
  });

  it('error renders the error branch with the view the client names for that kind', () => {
    render(view(failed(NETWORK)));
    expect(screen.getByText('ERROR offline')).toBeTruthy();
    expect(screen.queryByText(/READY|LOADING|EMPTY/)).toBeNull();
  });
});

describe('DataView retry', () => {
  it.each([
    ['a network failure', NETWORK, true],
    ['a timeout', TIMEOUT, true],
    ['a 500', http(500), true],
    ['a 503', http(503), true],
    ['a 404', http(404), false],
    ['a 403', http(403), false],
    ['a schema error', SCHEMA, false],
  ] as const)('%s: a retry is offered = %s', (_name, error, offered) => {
    render(view(failed(error)));
    expect(screen.queryByRole('button', { name: 'RETRY' }) !== null).toBe(offered);
  });

  it('retry calls reload once and moves focus to the live region first (the clicked button is about to leave the page)', async () => {
    const reload = vi.fn();
    const user = userEvent.setup();
    render(view(failed(NETWORK), reload));
    await user.click(screen.getByRole('button', { name: 'RETRY' }));
    expect(reload).toHaveBeenCalledTimes(1);
    expect(document.activeElement).toBe(document.querySelector('[aria-live="polite"]'));
  });
});

describe('DataView needs all of its render props', () => {
  // These functions are never called: `tsc -p tsconfig.json` (the typecheck script) is the test. A line that DID compile
  // would make its @ts-expect-error unused, which is itself an error.
  const r = remote<string>({ status: 'loading' });
  const no = (): null => null;
  function omitsLoading() {
    // @ts-expect-error the `loading` render prop is required
    return <DataView remote={r} isEmpty={() => false} empty={no} error={no} ready={no} />;
  }
  function omitsEmpty() {
    // @ts-expect-error the `empty` render prop is required
    return <DataView remote={r} isEmpty={() => false} loading={no} error={no} ready={no} />;
  }
  function omitsError() {
    // @ts-expect-error the `error` render prop is required
    return <DataView remote={r} isEmpty={() => false} loading={no} empty={no} ready={no} />;
  }
  function omitsReady() {
    // @ts-expect-error the `ready` render prop is required
    return <DataView remote={r} isEmpty={() => false} loading={no} empty={no} error={no} />;
  }
  function omitsIsEmpty() {
    // @ts-expect-error the `isEmpty` predicate is required: a screen must decide what empty means
    return <DataView remote={r} loading={no} empty={no} error={no} ready={no} />;
  }
  function complete() {
    return <DataView remote={r} isEmpty={() => false} loading={no} empty={no} error={no} ready={no} />;
  }
  it('five functions each omit one prop; one is complete (checked by the typecheck, not at run time)', () => {
    expect([omitsLoading, omitsEmpty, omitsError, omitsReady, omitsIsEmpty, complete].map((f) => typeof f)).toEqual(Array(6).fill('function'));
  });
});
