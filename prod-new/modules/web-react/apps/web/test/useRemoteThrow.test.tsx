// provenance: candidate; ttl: 2027-06-30; subject: a fetcher that throws synchronously becomes the bug view, and the tree survives (kept apart: with a broken hook this test renders without end)
import { renderHook } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { openRemote } from '../src/openRemote.ts';
import { useRemote } from '../src/useRemote.ts';

describe('useRemote, a fetcher that throws', () => {
  it('turns a fetcher that THROWS synchronously into the same error state, and the tree survives', () => {
    const { result } = renderHook(() =>
      useRemote('k', () => {
        throw new Error('sync boom');
      }),
    );
    const s = openRemote(result.current);
    expect(s.status).toBe('error');
    if (s.status === 'error') expect(s.error.kind).toBe('request');
  });
});
