// provenance: candidate; ttl: 2027-06-30; subject: the ids a Card generates for its heading are the same in the server markup and after hydration, and each card points at its own heading
// This lives outside src/ on purpose: the server markup has to be put into the document, and the source guard refuses every HTML sink under src/.
import { act } from '@testing-library/react';
import { hydrateRoot } from 'react-dom/client';
import { renderToString } from 'react-dom/server';
import { describe, expect, it, vi } from 'vitest';
import { Card } from '../src/index.ts';

describe('Card ids across a server render and hydration', () => {
  it('the ids of the server markup are the ones after hydration, each card points at its own heading, and nothing is re-created or reported', async () => {
    const tree = (
      <>
        <Card heading="One" headingLevel={2}>
          a
        </Card>
        <Card heading="Two" headingLevel={3}>
          b
        </Card>
      </>
    );
    const host = document.createElement('div');
    host.innerHTML = renderToString(tree);
    document.body.appendChild(host);
    const pairs = (): { label: string | null; heading: string | undefined }[] =>
      [...host.querySelectorAll('article')].map((a) => ({ label: a.getAttribute('aria-labelledby'), heading: a.querySelector('h2, h3')?.id }));
    const served = pairs();
    const nodes = [...host.querySelectorAll('article')];
    expect(served.every((p) => p.label !== null && p.label === p.heading)).toBe(true);
    expect(new Set(served.map((p) => p.label)).size).toBe(2);
    const reported: unknown[] = [];
    const warned = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const root = hydrateRoot(host, tree, { onRecoverableError: (error) => reported.push(error) });
    await act(async () => {
      await Promise.resolve();
    });
    expect(pairs()).toEqual(served);
    expect([...host.querySelectorAll('article')]).toEqual(nodes);
    expect(reported).toEqual([]);
    expect(warned, 'React reports a hydration mismatch with console.error').not.toHaveBeenCalled();
    warned.mockRestore();
    act(() => root.unmount());
    host.remove();
  });
});
