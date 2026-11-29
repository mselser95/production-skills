// provenance: candidate; ttl: 2027-06-30; subject: a source that rejects or throws shows the bug view (never a blank page, never a crash), and the startup error page never echoes a value
import { act, render, screen } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { StartupError } from '../src/StartupError.tsx';
import { AccountSummary } from '../src/screens/AccountSummary.tsx';
import type { Source } from '../src/source.ts';
import { fakeSource } from './support/fakes.ts';

describe('a source that breaks its promise is a defect, shown as the bug view', () => {
  it('a rejection reaches the bug view with no retry', async () => {
    const fake = fakeSource();
    render(<AccountSummary source={fake.source} accountId={4821} />);
    await act(async () => fake.calls[0]?.reject(new Error('boom')));
    expect(screen.getByRole('alert').textContent).toContain('Something went wrong in the app');
    expect(screen.getByRole('alert').textContent).not.toContain('boom');
    expect(screen.queryByRole('button', { name: 'Try again' })).toBeNull();
  });

  it('a synchronous throw reaches the same view and the tree survives', () => {
    const source: Source = {
      ...fakeSource().source,
      getAccount: () => {
        throw new Error('sync boom');
      },
    };
    render(<AccountSummary source={source} accountId={4821} />);
    expect(screen.getByRole('alert').textContent).toContain('Something went wrong in the app');
  });
});

describe('the startup error page', () => {
  it.each(['api-base-url-missing', 'api-base-url-invalid', 'api-base-url-insecure'] as const)('%s: fixed text, and a value passed alongside is never rendered', (problem) => {
    const extra = { problem, value: 'https://user:hunter2@api.example.test/v1?token=abc' };
    render(<StartupError {...extra} />);
    const text = document.body.textContent ?? '';
    expect(text).not.toContain('hunter2');
    expect(text).not.toContain('://');
    expect(text).not.toContain('token=');
  });
});
