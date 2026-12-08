// provenance: candidate; ttl: 2027-06-30; subject: the app frame shows one title and the account summary, the start-up error replaces the app when the configuration is bad and never echoes it, and a crash shows one fixed message
import { Text } from 'react-native';
import { act, render, screen } from '@testing-library/react-native';
import { App, Root } from '../src/App.tsx';
import { AppBoundary, CRASH_MESSAGE } from '../src/AppBoundary.tsx';
import { readConfig } from '../src/shared/config.ts';
import { ACCOUNT, fakeSource, ok } from './support/fakes.ts';

describe('App', () => {
  it('has one title ("Account summary") and the account section', async () => {
    const fake = fakeSource();
    await render(<App source={fake.source} accountId={4821} />);
    expect(screen.getAllByRole('header').map((h) => h.props.children)).toEqual(['Account summary', 'Account']);
    expect(screen.getByTestId('account-summary')).toBeTruthy();
    await act(async () => fake.calls[0]?.resolve(ok(ACCOUNT)));
    expect(screen.getByText('Operating account')).toBeTruthy();
  });
});

describe('Root', () => {
  it('a valid configuration builds the source once and shows the app', async () => {
    const fake = fakeSource();
    const create = jest.fn(() => fake.source);
    await render(<Root config={readConfig({ EXPO_PUBLIC_API_BASE_URL: 'https://api.example.test/v1' }, { allowLocalHttp: false })} createSource={create} accountId={4821} />);
    expect(create).toHaveBeenCalledWith({ apiBaseUrl: 'https://api.example.test/v1' });
    expect(screen.getByTestId('account-summary')).toBeTruthy();
  });

  it.each([
    [undefined, 'The build has no API address. Set EXPO_PUBLIC_API_BASE_URL and build again.'],
    ['http://secret-host.test/', 'The API address in this build is not https.'],
    ['nonsense', 'The API address in this build is not a usable URL.'],
  ])('a bad configuration (%p) shows the start-up error, makes no source, and never echoes the value', async (value, text) => {
    const create = jest.fn(() => fakeSource().source);
    await render(<Root config={readConfig({ EXPO_PUBLIC_API_BASE_URL: value }, { allowLocalHttp: false })} createSource={create} accountId={4821} />);
    expect(screen.getByTestId('startup-error')).toBeTruthy();
    expect(screen.getByText(text)).toBeTruthy();
    expect(screen.getByRole('alert')).toBeTruthy();
    expect(create).not.toHaveBeenCalled();
    expect(JSON.stringify(screen.toJSON())).not.toContain('secret-host');
  });
});

describe('AppBoundary', () => {
  it('shows one fixed message for a render error and none of the error', async () => {
    const spy = jest.spyOn(console, 'error').mockImplementation(() => undefined);
    const Boom = (): never => {
      throw new Error('token=abc123 https://internal.example.test');
    };
    await render(
      <AppBoundary>
        <Boom />
      </AppBoundary>,
    );
    expect(screen.getByText(CRASH_MESSAGE)).toBeTruthy();
    expect(JSON.stringify(screen.toJSON())).not.toMatch(/abc123|internal/);
    spy.mockRestore();
  });

  it('passes its children through when nothing throws', async () => {
    await render(
      <AppBoundary>
        <Text>fine</Text>
      </AppBoundary>,
    );
    expect(screen.getByText('fine')).toBeTruthy();
    expect(screen.queryByTestId('crash')).toBeNull();
  });
});
