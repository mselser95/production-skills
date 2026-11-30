// provenance: candidate; ttl: 2027-06-30; subject: an icon button whose icon is visible TEXT has an accessible name that contains it (WCAG 2.5.3, Label in Name), and a symbol is passed as a graphic, not as text
import { render } from '@testing-library/react';
import type { ReactElement } from 'react';
import { describe, expect, it } from 'vitest';
import { IconButton } from '../src/index.ts';
import { rows } from './rows/IconButton.rows.tsx';
import { glyphNameFinding } from './support/a11y.ts';
import { spyBag } from './support/rendered.ts';

const finding = (node: ReactElement): string | null => {
  const view = render(node);
  const button = view.container.querySelector('button');
  const out = button === null ? 'no button' : glyphNameFinding(button);
  view.unmount();
  return out;
};

describe('the icon of an icon button, when it is text, is part of the name', () => {
  it('every IconButton row obeys it, and at least one row exercises a text glyph', () => {
    const texts: string[] = [];
    for (const row of rows.filter((r) => r.component === 'IconButton')) {
      const view = render(row.render(spyBag().factory));
      for (const button of view.container.querySelectorAll('button')) {
        if ((button.querySelector('.ds-button__icon')?.textContent ?? '').trim() !== '') texts.push(row.state);
        expect(glyphNameFinding(button), row.state).toBeNull();
      }
      view.unmount();
    }
    expect(texts.length).toBeGreaterThan(0);
  });

  it('a text glyph the name does not contain is a finding; one it contains (case and spacing aside) is not', () => {
    expect(finding(<IconButton aria-label="Next page">Go</IconButton>)).toContain('not contained');
    expect(finding(<IconButton aria-label="Go to next page">Go</IconButton>)).toBeNull();
    expect(finding(<IconButton aria-label="GO  on">go</IconButton>)).toBeNull();
    expect(finding(<IconButton aria-label="Previous">1</IconButton>)).toContain('not contained');
    expect(finding(<IconButton aria-label="Page 1">1</IconButton>)).toBeNull();
  });

  it('a symbol as text is a finding whatever the name (a scan cannot decide it); a graphic is not text', () => {
    for (const name of ['Add', '+ Add', 'Plus']) expect(finding(<IconButton aria-label={name}>+</IconButton>), name).toContain('symbol');
    expect(finding(<IconButton aria-label="Close">×</IconButton>)).toContain('symbol');
    expect(finding(<IconButton aria-label="Add"><svg aria-hidden="true" focusable="false" /></IconButton>)).toBeNull();
  });

  it('the name can come from aria-labelledby', () => {
    const view = render(<><span id="l">Go to next page</span><IconButton aria-labelledby="l">Go</IconButton></>);
    const button = view.container.querySelector('button');
    expect(button === null ? 'no button' : glyphNameFinding(button)).toBeNull();
  });
});
