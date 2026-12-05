// provenance: candidate; ttl: 2027-06-30; subject: Divider drops the raw-markup prop and an `as` prop at run time, on hr and on div, without throwing or injecting, whatever the case of the key
// These live outside src/ on purpose: the source guard refuses the raw-markup prop under src/, and a hostile caller needs it.
import { render } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { Divider } from '../src/components/Divider/Divider.tsx';

afterEach(() => vi.restoreAllMocks());

const attrs = (el: Element): string[] => Array.from(el.attributes, (a) => `${a.name}=${a.value}`).sort();

describe('Divider refuses raw markup and `as`', () => {
  it('drops the raw-markup prop, in any case, on hr and on div, with one dev report', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
    const shapes = [{}, { orientation: 'vertical' as const }, { decorative: true }];
    for (const shape of shapes) {
      for (const key of ['dangerouslySetInnerHTML', 'DANGEROUSLYSETINNERHTML']) {
        const hostile: Record<string, unknown> = { [key]: { __html: '<b>x</b>' }, as: 'section' };
        const { container } = render(<Divider {...shape} {...hostile} />);
        const el = container.firstElementChild;
        expect(el?.childNodes.length).toBe(0);
        expect(attrs(el ?? container)).not.toContain('as=section');
        expect(el?.hasAttribute('as')).toBe(false);
      }
    }
    expect(spy).toHaveBeenCalled();
    expect(String(spy.mock.calls[0]?.[0])).toContain('dangerouslySetInnerHTML');
  });

  it('drops a spread style, on hr and on div, with an exact attribute list', () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const hostile: Record<string, unknown> = { style: { margin: 0 } };
    const base = 'class=ds-divider ds-divider--horizontal ds-divider--spacing-none';
    expect(attrs(render(<Divider {...hostile} />).container.firstElementChild ?? document.body)).toEqual([base]);
    expect(attrs(render(<Divider decorative {...hostile} />).container.firstElementChild ?? document.body)).toEqual([base, 'role=none']);
    expect(attrs(render(<Divider orientation="vertical" {...hostile} />).container.firstElementChild ?? document.body)).toEqual(['aria-orientation=vertical', 'class=ds-divider ds-divider--vertical ds-divider--spacing-none', 'role=separator']);
  });
});
