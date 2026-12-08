// provenance: candidate; ttl: 2027-06-30; subject: DataView renders exactly one of its slots for the state of the remote, announces a change of state to a screen reader, and hands the error slot a view name and no error object
import { AccessibilityInfo, Text } from 'react-native';
import { act, render, screen } from '@testing-library/react-native';
import { ANNOUNCEMENT, DataView } from '../src/shared/DataView.tsx';
import type { ErrorInfo } from '../src/shared/DataView.tsx';
import { makeRemote } from '../src/shared/remote.ts';
import type { Remote } from '../src/shared/remote.ts';
import { NETWORK, http } from './support/fakes.ts';

const reload = jest.fn();
function view(remote: Remote<string>, isEmpty: (v: string) => boolean = () => false) {
  const seen: ErrorInfo[] = [];
  const el = (
    <DataView
      remote={remote}
      isEmpty={isEmpty}
      loading={() => <Text>L</Text>}
      empty={() => <Text>E</Text>}
      error={(info) => {
        seen.push(info);
        return <Text>X</Text>;
      }}
      ready={(v) => <Text>{`R:${v}`}</Text>}
    />
  );
  return { el, seen };
}

describe('DataView', () => {
  beforeEach(() => {
    reload.mockClear();
    jest.spyOn(AccessibilityInfo, 'announceForAccessibility').mockImplementation(() => undefined);
  });

  it('loading: the loading slot only, and the region is busy', async () => {
    const v = view(makeRemote({ status: 'loading' }, reload));
    await render(v.el);
    expect(screen.getByText('L')).toBeTruthy();
    expect(screen.queryByText('E')).toBeNull();
    expect(screen.getByTestId('data-region').props.accessibilityState).toEqual({ busy: true });
    expect(screen.getByTestId('data-region').props.accessibilityLiveRegion).toBe('polite');
  });

  it('ready: the ready slot with the value; empty: the empty slot', async () => {
    await render(view(makeRemote({ status: 'ready', value: 'a' }, reload)).el);
    expect(screen.getByText('R:a')).toBeTruthy();
    await render(view(makeRemote({ status: 'ready', value: '' }, reload), (s) => s === '').el);
    expect(screen.getByText('E')).toBeTruthy();
  });

  it('error: the view name, a retry that reloads for a retryable error, and no retry otherwise; never the error object', async () => {
    const a = view(makeRemote({ status: 'error', error: NETWORK }, reload));
    await render(a.el);
    expect(a.seen[0]?.view).toBe('offline');
    a.seen[0]?.retry?.();
    expect(reload).toHaveBeenCalledTimes(1);
    expect(Object.keys(a.seen[0] ?? {}).sort()).toEqual(['retry', 'view']);
    const b = view(makeRemote({ status: 'error', error: http(404) }, reload));
    await render(b.el);
    expect(b.seen[0]?.retry).toBeUndefined();
  });

  it('announces a CHANGE of state with fixed text, and not the first render', async () => {
    const spy = jest.spyOn(AccessibilityInfo, 'announceForAccessibility');
    const { rerender } = await render(view(makeRemote({ status: 'loading' }, reload)).el);
    expect(spy).not.toHaveBeenCalled();
    await act(async () => rerender(view(makeRemote({ status: 'ready', value: 'a' }, reload)).el));
    expect(spy).toHaveBeenCalledWith(ANNOUNCEMENT.ready);
    await act(async () => rerender(view(makeRemote({ status: 'error', error: NETWORK }, reload)).el));
    expect(spy).toHaveBeenLastCalledWith(ANNOUNCEMENT.error);
    expect(spy).toHaveBeenCalledTimes(2);
  });
});
