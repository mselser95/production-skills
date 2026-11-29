// provenance: candidate; ttl: 2027-06-30; subject: useRemote runs one request per key, aborts on unmount, on a new key and on a reload, ignores a stale response, never shows an old value for a new key, and turns a rejection or a throw into the bug view
import { act, renderHook } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { openRemote } from '../src/openRemote.ts';
import type { Remote } from '../src/remote.ts';
import { useRemote } from '../src/useRemote.ts';
import { ACCOUNT, NETWORK, controllable, fail, ok } from './support/fakes.ts';
import type { Account } from '@ds-scope/api-client';

const other: Account = { ...ACCOUNT, displayName: 'Savings account' };
const state = <T,>(r: Remote<T>) => openRemote(r);

afterEach(() => {
  vi.restoreAllMocks();
});

describe('useRemote', () => {
  it('starts loading, then holds the value on success', async () => {
    const fake = controllable<Account>();
    const { result } = renderHook(() => useRemote('k', fake.fetcher));
    expect(state(result.current).status).toBe('loading');
    expect(result.current.isLoading).toBe(true);
    await act(async () => fake.calls[0]?.resolve(ok(ACCOUNT)));
    const s = state(result.current);
    expect(s.status).toBe('ready');
    expect(result.current.isLoading).toBe(false);
    if (s.status === 'ready') expect(s.value).toEqual(ACCOUNT);
  });

  it('holds the typed error, then a retry succeeds', async () => {
    const fake = controllable<Account>();
    const { result } = renderHook(() => useRemote('k', fake.fetcher));
    await act(async () => fake.calls[0]?.resolve(fail(NETWORK)));
    const s = state(result.current);
    expect(s.status).toBe('error');
    if (s.status === 'error') expect(s.error).toEqual(NETWORK);
    act(() => result.current.reload());
    expect(state(result.current).status).toBe('loading');
    expect(fake.calls).toHaveLength(2);
    await act(async () => fake.calls[1]?.resolve(ok(ACCOUNT)));
    expect(state(result.current).status).toBe('ready');
  });

  it('aborts the request on unmount, and a response that arrives later changes nothing and logs nothing', async () => {
    const logged = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const fake = controllable<Account>();
    const { unmount } = renderHook(() => useRemote('k', fake.fetcher));
    const first = fake.calls[0];
    expect(first?.signal.aborted).toBe(false);
    unmount();
    expect(first?.signal.aborted).toBe(true);
    await act(async () => first?.resolve(ok(ACCOUNT)));
    expect(logged).not.toHaveBeenCalled();
  });

  it('aborts the previous request when a reload starts a new one', () => {
    const fake = controllable<Account>();
    const { result } = renderHook(() => useRemote('k', fake.fetcher));
    act(() => result.current.reload());
    expect(fake.calls[0]?.signal.aborted).toBe(true);
    expect(fake.calls[1]?.signal.aborted).toBe(false);
  });

  it('ignores a stale response that arrives AFTER the newer one settled', async () => {
    const fake = controllable<Account>();
    const { result } = renderHook(() => useRemote('k', fake.fetcher));
    act(() => result.current.reload());
    await act(async () => fake.calls[1]?.resolve(ok(other)));
    await act(async () => fake.calls[0]?.resolve(ok(ACCOUNT)));
    const s = state(result.current);
    expect(s.status).toBe('ready');
    if (s.status === 'ready') expect(s.value.displayName).toBe('Savings account');
  });

  it('ignores a stale response that arrives while the newer request is still in flight', async () => {
    const fake = controllable<Account>();
    const { result } = renderHook(() => useRemote('k', fake.fetcher));
    act(() => result.current.reload());
    await act(async () => fake.calls[0]?.resolve(fail(NETWORK)));
    expect(state(result.current).status).toBe('loading');
    await act(async () => fake.calls[1]?.resolve(ok(other)));
    expect(state(result.current).status).toBe('ready');
  });

  it('turns a fetcher that rejects into an error state instead of an unhandled rejection', async () => {
    const fake = controllable<Account>();
    const { result } = renderHook(() => useRemote('k', fake.fetcher));
    await act(async () => fake.calls[0]?.reject(new Error('boom')));
    const s = state(result.current);
    expect(s.status).toBe('error');
    if (s.status === 'error') expect(s.error.kind).toBe('request');
  });
});

describe('useRemote: the key decides, not the function identity', () => {
  it('an inline arrow (a new function on every render) renders many times and sends exactly one request', async () => {
    const fake = controllable<Account>();
    const { result, rerender } = renderHook(() => useRemote(['account', 1], (signal) => fake.fetcher(signal)));
    for (let n = 0; n < 5; n += 1) rerender();
    expect(fake.calls).toHaveLength(1);
    await act(async () => fake.calls[0]?.resolve(ok(ACCOUNT)));
    rerender();
    expect(fake.calls).toHaveLength(1);
    expect(state(result.current).status).toBe('ready');
  });

  it('a changed key aborts the old request and starts exactly one new one', () => {
    const fake = controllable<Account>();
    const { rerender } = renderHook(({ id }: { id: number }) => useRemote(['account', id], (signal) => fake.fetcher(signal)), { initialProps: { id: 1 } });
    rerender({ id: 2 });
    expect(fake.calls).toHaveLength(2);
    expect(fake.calls[0]?.signal.aborted).toBe(true);
    expect(fake.calls[1]?.signal.aborted).toBe(false);
    rerender({ id: 2 });
    expect(fake.calls).toHaveLength(2);
  });

  it('the latest function is the one that runs (it is kept in a ref): a fetcher that reads a new closure value after a reload sees it', () => {
    const seen: string[] = [];
    const { result, rerender } = renderHook(({ tag }: { tag: string }) => useRemote('k', () => { seen.push(tag); return new Promise(() => undefined); }), { initialProps: { tag: 'a' } });
    rerender({ tag: 'b' });
    act(() => result.current.reload());
    expect(seen).toEqual(['a', 'b']);
  });

  it('for the very next render after the key changes the hook is loading: no frame shows the old value', async () => {
    const fake = controllable<Account>();
    const frames: string[] = [];
    const { rerender } = renderHook(
      ({ id }: { id: number }) => {
        const r = useRemote(['account', id], (signal) => fake.fetcher(signal));
        const s = openRemote(r);
        frames.push(`${String(id)}:${s.status}${s.status === 'ready' ? ':' + s.value.displayName : ''}`);
        return r;
      },
      { initialProps: { id: 1 } },
    );
    await act(async () => fake.calls[0]?.resolve(ok(ACCOUNT)));
    rerender({ id: 2 });
    expect(frames.filter((f) => f.startsWith('2:'))).not.toContain('2:ready:Operating account');
    expect(frames.filter((f) => f.startsWith('2:')).every((f) => f === '2:loading')).toBe(true);
  });

  it('a reload shows loading in its very next render too, not the previous answer', async () => {
    const fake = controllable<Account>();
    const { result } = renderHook(() => useRemote('k', fake.fetcher));
    await act(async () => fake.calls[0]?.resolve(ok(ACCOUNT)));
    act(() => result.current.reload());
    expect(state(result.current).status).toBe('loading');
  });
});
