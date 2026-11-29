// provenance: candidate; ttl: 2027-06-30; subject: useRemote runs one request at a time, aborts on unmount and on a newer request, and ignores a stale response
import { act, renderHook } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { useRemote } from '../src/useRemote.ts';
import type { Fetcher } from '../src/useRemote.ts';
import { ACCOUNT, NETWORK, controllable, fail, ok } from './support/fakes.ts';
import type { Account } from '@ds-scope/api-client';

const other: Account = { ...ACCOUNT, displayName: 'Savings account' };

afterEach(() => {
  vi.restoreAllMocks();
});

describe('useRemote', () => {
  it('starts loading, then holds the value on success', async () => {
    const fake = controllable<Account>();
    const { result } = renderHook(() => useRemote(fake.fetcher));
    expect(result.current.status).toBe('loading');
    await act(async () => fake.calls[0]?.resolve(ok(ACCOUNT)));
    expect(result.current.status).toBe('ready');
    if (result.current.status === 'ready') expect(result.current.value).toEqual(ACCOUNT);
  });

  it('holds the typed error, then a retry succeeds', async () => {
    const fake = controllable<Account>();
    const { result } = renderHook(() => useRemote(fake.fetcher));
    await act(async () => fake.calls[0]?.resolve(fail(NETWORK)));
    expect(result.current.status).toBe('error');
    if (result.current.status === 'error') expect(result.current.error).toEqual(NETWORK);
    act(() => result.current.reload());
    expect(result.current.status).toBe('loading');
    expect(fake.calls).toHaveLength(2);
    await act(async () => fake.calls[1]?.resolve(ok(ACCOUNT)));
    expect(result.current.status).toBe('ready');
  });

  it('aborts the request on unmount, and a response that arrives later changes nothing and logs nothing', async () => {
    const logged = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const fake = controllable<Account>();
    const { unmount } = renderHook(() => useRemote(fake.fetcher));
    const first = fake.calls[0];
    expect(first?.signal.aborted).toBe(false);
    unmount();
    expect(first?.signal.aborted).toBe(true);
    await act(async () => first?.resolve(ok(ACCOUNT)));
    expect(logged).not.toHaveBeenCalled();
  });

  it('aborts the previous request when a new one starts', () => {
    const fake = controllable<Account>();
    const { result } = renderHook(() => useRemote(fake.fetcher));
    act(() => result.current.reload());
    expect(fake.calls[0]?.signal.aborted).toBe(true);
    expect(fake.calls[1]?.signal.aborted).toBe(false);
  });

  it('ignores a stale response that arrives AFTER the newer one settled', async () => {
    const fake = controllable<Account>();
    const { result } = renderHook(() => useRemote(fake.fetcher));
    act(() => result.current.reload());
    await act(async () => fake.calls[1]?.resolve(ok(other)));
    await act(async () => fake.calls[0]?.resolve(ok(ACCOUNT)));
    expect(result.current.status).toBe('ready');
    if (result.current.status === 'ready') expect(result.current.value.displayName).toBe('Savings account');
  });

  it('ignores a stale response that arrives while the newer request is still in flight', async () => {
    const fake = controllable<Account>();
    const { result } = renderHook(() => useRemote(fake.fetcher));
    act(() => result.current.reload());
    await act(async () => fake.calls[0]?.resolve(fail(NETWORK)));
    expect(result.current.status).toBe('loading');
    await act(async () => fake.calls[1]?.resolve(ok(other)));
    expect(result.current.status).toBe('ready');
  });

  it('starts a new request when the fetcher changes', () => {
    const one = controllable<Account>();
    const two = controllable<Account>();
    const { rerender } = renderHook(({ f }: { f: Fetcher<Account> }) => useRemote(f), { initialProps: { f: one.fetcher } });
    rerender({ f: two.fetcher });
    expect(one.calls[0]?.signal.aborted).toBe(true);
    expect(two.calls).toHaveLength(1);
  });

  it('turns a fetcher that rejects into an error state instead of an unhandled rejection', async () => {
    const fake = controllable<Account>();
    const { result } = renderHook(() => useRemote(fake.fetcher));
    await act(async () => fake.calls[0]?.reject(new Error('boom')));
    expect(result.current.status).toBe('error');
    if (result.current.status === 'error') expect(result.current.error.kind).toBe('request');
  });
});
