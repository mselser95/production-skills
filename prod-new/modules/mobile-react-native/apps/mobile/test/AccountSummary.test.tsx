// provenance: candidate; ttl: 2027-06-30; subject: the account screen shows the name and the balance exactly as the format package returns it, every error kind has its own text, and a retry is offered only where it can help
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import { formatMoney, orPlaceholder } from '@ds-scope/format';
import type { Account, ParseResult } from '@ds-scope/api-client';
import { AccountSummary } from '../src/features/account/AccountSummary.tsx';
import { WORDING } from '../src/features/account/ErrorNotice.tsx';
import { ACCOUNT, NETWORK, SCHEMA, TIMEOUT, fail, fakeSource, http, ok } from './support/fakes.ts';
import type { Pending } from './support/fakes.ts';

const money = (amount: string, currency: string): string => orPlaceholder(formatMoney(amount, currency, { locale: 'en-US' }));

async function setup() {
  const fake = fakeSource();
  const view = await render(<AccountSummary source={fake.source} accountId={4821} />);
  return { ...fake, view };
}
const settle = async (fake: { readonly calls: readonly Pending<Account>[] }, n: number, result: ParseResult<Account>) => {
  await act(async () => fake.calls[n]?.resolve(result));
};

describe('AccountSummary: the four states', () => {
  it('asks the source for the account it was given, with an abort signal', async () => {
    const fake = await setup();
    expect(fake.calls).toHaveLength(1);
    expect(fake.calls[0]?.id).toBe(4821);
    expect(fake.calls[0]?.signal.aborted).toBe(false);
  });

  it('loading: says so, and the Refresh button is busy but not disabled for the system', async () => {
    await setup();
    expect(screen.getByText('Loading the account.')).toBeTruthy();
    const refresh = screen.getByRole('button', { name: 'Refresh' });
    expect(refresh).toBeBusy();
    expect(refresh.props.focusable).not.toBe(false);
  });

  it('ready: the name, and the balance exactly as format returns it', async () => {
    const fake = await setup();
    await settle(fake, 0, ok(ACCOUNT));
    expect(screen.getByText('Operating account')).toBeTruthy();
    const shown = money('1234567.8900', 'EUR');
    expect(shown).not.toBe('—');
    expect(screen.getByTestId('account-balance')).toHaveTextContent(shown);
    expect(screen.queryByText('Loading the account.')).toBeNull();
    expect(screen.getByRole('button', { name: 'Refresh' })).not.toBeBusy();
  });

  it('ready: an 18-digit amount keeps every digit (a float would not)', async () => {
    const fake = await setup();
    await settle(fake, 0, ok({ ...ACCOUNT, balance: { amount: '123456789012345678.99', currency: 'USD' } }));
    const shown = money('123456789012345678.99', 'USD');
    expect(shown).toContain('123,456,789,012,345,678');
    expect(screen.getByTestId('account-balance')).toHaveTextContent(shown);
  });

  it('ready: the display name is text, shown as it came', async () => {
    const fake = await setup();
    await settle(fake, 0, ok({ ...ACCOUNT, displayName: '<b>x</b> {{y}} javascript:alert(1)' }));
    expect(screen.getByTestId('account-name')).toHaveTextContent('<b>x</b> {{y}} javascript:alert(1)');
  });

  it('has no empty state: one account is there or it is an error (isEmpty is false for any value)', async () => {
    const fake = await setup();
    await settle(fake, 0, ok({ ...ACCOUNT, displayName: ' ', balance: { amount: '0', currency: 'EUR' } }));
    expect(screen.queryByTestId('empty-text')).toBeNull();
    expect(screen.getByTestId('account-balance')).toHaveTextContent(money('0', 'EUR'));
  });

  it('Refresh asks again, shows loading, aborts the first request, then shows the new value', async () => {
    const fake = await setup();
    await settle(fake, 0, ok(ACCOUNT));
    await fireEvent.press(screen.getByRole('button', { name: 'Refresh' }));
    expect(fake.calls).toHaveLength(2);
    expect(screen.getByText('Loading the account.')).toBeTruthy();
    expect(fake.calls[0]?.signal.aborted).toBe(true);
    await settle(fake, 1, ok({ ...ACCOUNT, displayName: 'Renamed' }));
    expect(screen.getByText('Renamed')).toBeTruthy();
  });

  it('Refresh while loading does nothing (the busy button swallows the press)', async () => {
    const fake = await setup();
    await fireEvent.press(screen.getByRole('button', { name: 'Refresh' }));
    expect(fake.calls).toHaveLength(1);
  });

  it('unmounting aborts the request in flight', async () => {
    const fake = await setup();
    await fake.view.unmount();
    expect(fake.calls[0]?.signal.aborted).toBe(true);
  });
});

describe('AccountSummary: errors', () => {
  it.each([
    ['offline', NETWORK, true],
    ['timeout', TIMEOUT, true],
    ['server-unavailable', http(503), true],
    ['not-found', http(404), false],
    ['forbidden', http(403), false],
    ['sign-in', http(401), false],
    ['rejected', http(400), false],
    ['unexpected-data', SCHEMA, false],
  ] as const)('%s: its own wording, an alert, and a retry only if it can help (%s)', async (view, error, retry) => {
    const fake = await setup();
    await settle(fake, 0, fail(error));
    expect(screen.getByRole('alert')).toBeTruthy();
    expect(screen.getByText(WORDING[view].title)).toBeTruthy();
    expect(screen.getByText(WORDING[view].detail)).toBeTruthy();
    expect(screen.queryByTestId('retry-button') !== null).toBe(retry);
    expect(screen.queryByTestId('account-ready')).toBeNull();
  });

  it('the schema error shows none of the body or the issue path', async () => {
    const fake = await setup();
    await settle(fake, 0, fail(SCHEMA));
    const text = JSON.stringify(screen.toJSON());
    expect(text).not.toContain('$.balance.amount');
    expect(text).not.toContain('req-1');
  });

  it('retry after a network error asks again and shows the account when the server is back', async () => {
    const fake = await setup();
    await settle(fake, 0, fail(NETWORK));
    await fireEvent.press(screen.getByTestId('retry-button'));
    expect(fake.calls).toHaveLength(2);
    await settle(fake, 1, ok(ACCOUNT));
    expect(screen.getByText('Operating account')).toBeTruthy();
    expect(screen.queryByRole('alert')).toBeNull();
  });

  it('a fetcher that rejects is the bug view, with a fixed text', async () => {
    const fake = await setup();
    await act(async () => fake.calls[0]?.reject(new Error('secret detail in a message')));
    expect(screen.getByText(WORDING.bug.title)).toBeTruthy();
    expect(JSON.stringify(screen.toJSON())).not.toContain('secret detail');
  });
});
