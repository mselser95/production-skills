// provenance: candidate; ttl: 2027-06-30; subject: useRemote runs one request per key, aborts on unmount, on a new key and on a reload, ignores a stale response, never shows an old value for a new key, and turns a rejection or a throw into the bug view
import { flushPromises, mount } from '@vue/test-utils';
import { describe, expect, it } from 'vitest';
import { defineComponent, h, ref } from 'vue';
import { openRemote } from '../src/openRemote.ts';
import { useRemote } from '../src/useRemote.ts';
import type { Fetcher, Remote } from '../src/useRemote.ts';
import { ACCOUNT, controllable, ok } from './support/fakes.ts';
import type { Account } from '@ds-scope/api-client';

function host(fetcher: Fetcher<Account>, id = ref(1)) {
  let current: { value: Remote<Account> } | undefined;
  const C = defineComponent({
    setup() {
      current = useRemote(() => ['account', id.value], fetcher);
      return () => h('div');
    },
  });
  const wrapper = mount(C);
  return { wrapper, id, state: () => (current === undefined ? undefined : openRemote(current.value)), remote: () => current?.value };
}

describe('useRemote', () => {
  it('runs one request with a live signal, then holds the ready value', async () => {
    const c = controllable<Account>();
    const h1 = host(c.fetcher);
    expect(c.calls).toHaveLength(1);
    expect(c.calls[0]?.signal.aborted).toBe(false);
    expect(h1.state()).toEqual({ status: 'loading' });
    expect(h1.remote()?.isLoading).toBe(true);
    c.calls[0]?.resolve(ok(ACCOUNT));
    await flushPromises();
    expect(h1.state()).toEqual({ status: 'ready', value: ACCOUNT });
    expect(h1.remote()?.isLoading).toBe(false);
  });

  it('unmount aborts the request in flight', () => {
    const c = controllable<Account>();
    const h1 = host(c.fetcher);
    h1.wrapper.unmount();
    expect(c.calls[0]?.signal.aborted).toBe(true);
  });

  it('a new key aborts the old request, reads as loading at once and ignores the old response', async () => {
    const c = controllable<Account>();
    const h1 = host(c.fetcher);
    c.calls[0]?.resolve(ok(ACCOUNT));
    await flushPromises();
    h1.id.value = 2;
    expect(c.calls).toHaveLength(2);
    expect(c.calls[0]?.signal.aborted).toBe(true);
    expect(h1.state()).toEqual({ status: 'loading' });
    c.calls[1]?.resolve(ok({ ...ACCOUNT, id: 2 }));
    await flushPromises();
    expect(h1.state()).toEqual({ status: 'ready', value: { ...ACCOUNT, id: 2 } });
  });

  it('responses that arrive out of order: the current request wins', async () => {
    const c = controllable<Account>();
    const h1 = host(c.fetcher);
    h1.id.value = 2;
    c.calls[1]?.resolve(ok({ ...ACCOUNT, id: 2 }));
    await flushPromises();
    c.calls[0]?.resolve(ok({ ...ACCOUNT, id: 1 }));
    await flushPromises();
    expect(h1.state()).toEqual({ status: 'ready', value: { ...ACCOUNT, id: 2 } });
  });

  it('reload aborts and asks again, and shows loading', async () => {
    const c = controllable<Account>();
    const h1 = host(c.fetcher);
    c.calls[0]?.resolve(ok(ACCOUNT));
    await flushPromises();
    h1.remote()?.reload();
    expect(c.calls).toHaveLength(2);
    expect(c.calls[0]?.signal.aborted).toBe(true);
    expect(h1.state()).toEqual({ status: 'loading' });
  });

  it('a fetcher that rejects or throws becomes the bug view (an unusable-input request error)', async () => {
    const rejecting = host(() => Promise.reject(new Error('x')));
    await flushPromises();
    expect(rejecting.state()).toMatchObject({ status: 'error', error: { kind: 'request', reason: 'unusable-input' } });
    const throwing = host(() => {
      throw new Error('y');
    });
    expect(throwing.state()).toMatchObject({ status: 'error', error: { kind: 'request', reason: 'unusable-input' } });
  });
});
