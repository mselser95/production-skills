// provenance: candidate; ttl: 2027-06-30; subject: useRemote runs one request per key and round, aborts it on unmount, a new key and a reload, ignores a late answer, and turns a rejecting fetcher into the bug view
import { act, renderHook } from '@testing-library/react-native';
import { openRemote } from '../src/shared/openRemote.ts';
import { useRemote } from '../src/shared/useRemote.ts';
import type { Fetcher } from '../src/shared/useRemote.ts';
import { ACCOUNT, NETWORK, controllable, fail, ok } from './support/fakes.ts';
import type { Account } from '@ds-scope/api-client';

describe('useRemote', () => {
  it('starts loading, asks once, and becomes ready with the value', async () => {
    const c = controllable<Account>();
    const { result } = await renderHook(() => useRemote(['a', 1], c.fetcher));
    expect(openRemote(result.current).status).toBe('loading');
    expect(result.current.isLoading).toBe(true);
    expect(c.calls).toHaveLength(1);
    await act(async () => c.calls[0]?.resolve(ok(ACCOUNT)));
    expect(openRemote(result.current)).toEqual({ status: 'ready', value: ACCOUNT });
    expect(result.current.isLoading).toBe(false);
  });

  it('a failure becomes the error state with the client error', async () => {
    const c = controllable<Account>();
    const { result } = await renderHook(() => useRemote('k', c.fetcher));
    await act(async () => c.calls[0]?.resolve(fail(NETWORK)));
    expect(openRemote(result.current)).toEqual({ status: 'error', error: NETWORK });
  });

  it('a new key aborts the old request, reads as loading at once (never the old value), and ignores the old answer', async () => {
    const c = controllable<Account>();
    const { result, rerender } = await renderHook((p: { id: number }) => useRemote(['a', p.id], c.fetcher), { initialProps: { id: 1 } });
    await act(async () => c.calls[0]?.resolve(ok(ACCOUNT)));
    await rerender({ id: 2 });
    expect(c.calls[0]?.signal.aborted).toBe(true);
    expect(openRemote(result.current).status).toBe('loading');
    expect(c.calls).toHaveLength(2);
    await act(async () => c.calls[1]?.resolve(ok({ ...ACCOUNT, displayName: 'two' })));
    expect(openRemote(result.current)).toMatchObject({ status: 'ready', value: { displayName: 'two' } });
    await act(async () => c.calls[0]?.resolve(ok({ ...ACCOUNT, displayName: 'LATE' })));
    expect(openRemote(result.current)).toMatchObject({ value: { displayName: 'two' } });
  });

  it('an inline fetcher is not a new request on every render (only the key decides)', async () => {
    const c = controllable<Account>();
    const { rerender } = await renderHook(() => useRemote('k', (s) => c.fetcher(s)));
    await rerender({});
    await rerender({});
    expect(c.calls).toHaveLength(1);
  });

  it('reload aborts the request in flight and asks again', async () => {
    const c = controllable<Account>();
    const { result } = await renderHook(() => useRemote('k', c.fetcher));
    await act(async () => c.calls[0]?.resolve(ok(ACCOUNT)));
    await act(async () => result.current.reload());
    expect(c.calls).toHaveLength(2);
    expect(openRemote(result.current).status).toBe('loading');
    await act(async () => result.current.reload());
    expect(c.calls[1]?.signal.aborted).toBe(true);
    expect(c.calls).toHaveLength(3);
  });

  it('unmount aborts the request in flight', async () => {
    const c = controllable<Account>();
    const { unmount } = await renderHook(() => useRemote('k', c.fetcher));
    await unmount();
    expect(c.calls[0]?.signal.aborted).toBe(true);
  });

  it('a fetcher that rejects, and one that throws, are the bug state (the request error the client never produces)', async () => {
    const c = controllable<Account>();
    const rejecting = await renderHook(() => useRemote('k', c.fetcher));
    await act(async () => c.calls[0]?.reject(new Error('detail')));
    expect(openRemote(rejecting.result.current)).toEqual({ status: 'error', error: { kind: 'request', endpoint: 'unknown', reason: 'unusable-input' } });
    const throwing: Fetcher<Account> = () => {
      throw new Error('detail');
    };
    const t = await renderHook(() => useRemote('k2', throwing));
    expect(openRemote(t.result.current)).toMatchObject({ status: 'error' });
  });
});
