// provenance: candidate; ttl: 2027-06-30; subject: the account screen shows the name and the balance exactly as the format package returns it, and every error kind has its own text, and a retry only where it can help
import { render, screen } from '@testing-library/vue';
import { flushPromises } from '@vue/test-utils';
import { userEvent } from '@testing-library/user-event';
import { describe, expect, it } from 'vitest';
import { formatMoney, orPlaceholder } from '@ds-scope/format';
import AccountSummary from '../src/screens/AccountSummary.vue';
import type { Account, ParseResult } from '@ds-scope/api-client';
import { ACCOUNT, NETWORK, SCHEMA, TIMEOUT, fail, fakeSource, http, ok } from './support/fakes.ts';
import type { Pending } from './support/fakes.ts';

const money = (amount: string, currency: string): string => orPlaceholder(formatMoney(amount, currency, { locale: 'en-US' }));

function setup() {
  const fake = fakeSource();
  const { unmount } = render(AccountSummary, { props: { source: fake.source, accountId: 4821 } });
  return { ...fake, unmount };
}
const settle = async (fake: { readonly calls: readonly Pending<Account>[] }, n: number, result: ParseResult<Account>) => {
  fake.calls[n]?.resolve(result);
  await flushPromises();
};

describe('AccountSummary', () => {
  it('asks the source for the account it was given, with an abort signal', () => {
    const fake = setup();
    expect(fake.calls).toHaveLength(1);
    expect(fake.calls[0]?.id).toBe(4821);
    expect(fake.calls[0]?.signal.aborted).toBe(false);
  });

  it('loading: says so, and the Refresh button is busy but still focusable', () => {
    setup();
    expect(screen.getByText('Loading the account.')).toBeTruthy();
    const refresh = screen.getByRole('button', { name: 'Refresh' });
    expect(refresh.getAttribute('aria-busy')).toBe('true');
    expect(refresh.hasAttribute('disabled')).toBe(false);
  });

  it('ready: the name, and the balance exactly as format returns it', async () => {
    const fake = setup();
    await settle(fake, 0, ok(ACCOUNT));
    expect(screen.getByText('Operating account')).toBeTruthy();
    const shown = money('1234567.8900', 'EUR');
    expect(shown).not.toBe('—');
    expect(screen.getByText(shown)).toBeTruthy();
    expect(screen.queryByText('Loading the account.')).toBeNull();
  });

  it('ready: an 18-digit amount keeps every digit (a float would not), still exactly what format returns', async () => {
    const fake = setup();
    await settle(fake, 0, ok({ ...ACCOUNT, balance: { amount: '123456789012345678.99', currency: 'USD' } }));
    const shown = money('123456789012345678.99', 'USD');
    expect(shown).toContain('123,456,789,012,345,678');
    expect(screen.getByText(shown)).toBeTruthy();
    expect(document.body.textContent).not.toMatch(/NaN|e\+/);
  });

  it('ready: the display name is text, never markup', async () => {
    const fake = setup();
    await settle(fake, 0, ok({ ...ACCOUNT, displayName: '<img src=x onerror=alert(1)>' }));
    expect(screen.getByText('<img src=x onerror=alert(1)>')).toBeTruthy();
    expect(document.querySelector('img')).toBeNull();
  });

  it('has no empty state: one account is there or it is an error (isEmpty is false for any value)', async () => {
    const fake = setup();
    await settle(fake, 0, ok({ ...ACCOUNT, displayName: ' ', balance: { amount: '0', currency: 'EUR' } }));
    expect(screen.queryByText('There is no account to show.')).toBeNull();
    expect(screen.getByText(money('0', 'EUR'))).toBeTruthy();
  });

  it('Refresh asks again and shows loading, then the new value', async () => {
    const user = userEvent.setup();
    const fake = setup();
    await settle(fake, 0, ok(ACCOUNT));
    await user.click(screen.getByRole('button', { name: 'Refresh' }));
    expect(fake.calls).toHaveLength(2);
    expect(screen.getByText('Loading the account.')).toBeTruthy();
    expect(fake.calls[0]?.signal.aborted).toBe(true);
    await settle(fake, 1, ok({ ...ACCOUNT, displayName: 'Renamed' }));
    expect(screen.getByText('Renamed')).toBeTruthy();
  });

  it('unmounting aborts the request in flight', () => {
    const fake = setup();
    const signal = fake.calls[0]?.signal;
    expect(signal?.aborted).toBe(false);
    fake.unmount();
    expect(signal?.aborted).toBe(true);
  });
});

describe('AccountSummary errors', () => {
  it('network failure: its own text, a retry that works, and focus moved to the live region', async () => {
    const user = userEvent.setup();
    const fake = setup();
    await settle(fake, 0, fail(NETWORK));
    const alert = screen.getByRole('alert');
    expect(alert.textContent).toBe('Cannot reach the serverCheck your connection and try again.Try again');
    await user.click(screen.getByRole('button', { name: 'Try again' }));
    expect(document.activeElement).toBe(document.querySelector('[aria-live="polite"]'));
    expect(screen.queryByRole('alert')).toBeNull();
    expect(fake.calls).toHaveLength(2);
    await settle(fake, 1, ok(ACCOUNT));
    expect(screen.getByText('Operating account')).toBeTruthy();
    expect(document.activeElement).toBe(document.querySelector('[aria-live="polite"]'));
  });

  it('timeout: its own text and a retry', async () => {
    const fake = setup();
    await settle(fake, 0, fail(TIMEOUT));
    expect(screen.getByRole('alert').textContent).toContain('The server took too long to answer');
    expect(screen.getByRole('button', { name: 'Try again' })).toBeTruthy();
  });

  it('http 404: not found, NO retry', async () => {
    const fake = setup();
    await settle(fake, 0, fail(http(404)));
    expect(screen.getByRole('alert').textContent).toBe('Account not foundThere is no account with that number.');
    expect(screen.queryByRole('button', { name: 'Try again' })).toBeNull();
  });

  it('http 500: unavailable, with a retry', async () => {
    const fake = setup();
    await settle(fake, 0, fail(http(500)));
    expect(screen.getByRole('alert').textContent).toContain('The service is not available right now');
    expect(screen.getByRole('button', { name: 'Try again' })).toBeTruthy();
  });

  it('schema error: says the response was not understood, NO retry, and shows nothing from the error', async () => {
    const fake = setup();
    await settle(fake, 0, fail(SCHEMA));
    const alert = screen.getByRole('alert');
    expect(alert.textContent).toContain('The response was not understood');
    expect(screen.queryByRole('button', { name: 'Try again' })).toBeNull();
    expect(alert.textContent).not.toMatch(/kind|endpoint|requestId|issues|status|\$\.|req-1|\{|\[object/);
    expect(document.body.textContent).not.toContain('balance.amount');
  });

  it('the four families read differently from each other', async () => {
    const texts: string[] = [];
    for (const error of [NETWORK, http(500), http(404), SCHEMA]) {
      const fake = setup();
      await settle(fake, 0, fail(error));
      texts.push(screen.getByRole('alert').textContent ?? '');
      fake.unmount();
    }
    expect(new Set(texts).size).toBe(4);
  });

  it('an alert exists only in an error state', async () => {
    const fake = setup();
    expect(screen.queryByRole('alert')).toBeNull();
    await settle(fake, 0, ok(ACCOUNT));
    expect(screen.queryByRole('alert')).toBeNull();
  });
});
