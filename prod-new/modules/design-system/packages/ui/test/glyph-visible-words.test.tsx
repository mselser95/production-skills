// provenance: candidate; ttl: 2027-06-30; subject: the text glyph of an icon button is the text DRAWN in the slot (not a graphic's title or description, not hidden text) and is compared with the accessible name on whole words
import { render } from '@testing-library/react';
import type { ReactElement } from 'react';
import { describe, expect, it } from 'vitest';
import { Button, IconButton } from '../src/index.ts';
import { glyphNameFinding, visibleText } from './support/a11y.ts';

const finding = (node: ReactElement): string | null => {
  const view = render(node);
  const button = view.container.querySelector('button');
  const out = button === null ? 'no button' : glyphNameFinding(button);
  view.unmount();
  return out;
};

describe('the text of the icon slot is what is drawn as text', () => {
  it('the title and description of a graphic are not visible text: an svg with a title the name does not repeat is no mismatch', () => {
    expect(finding(<IconButton aria-label="Dismiss"><svg aria-hidden="true" focusable="false"><title>Close</title><desc>A cross</desc></svg></IconButton>)).toBeNull();
    expect(finding(<Button aria-label="Dismiss" leadingIcon={<svg aria-hidden="true"><title>Close</title></svg>} />)).toBeNull();
  });

  it('text beside a graphic still counts, and text in the graphic\'s title does not', () => {
    expect(finding(<Button aria-label="Dismiss" leadingIcon={<span><svg aria-hidden="true"><title>Close</title></svg>Go</span>} />)).toContain('not contained');
  });

  it('hidden text is not visible text: the hidden attribute and inline display or visibility', () => {
    expect(finding(<Button aria-label="Dismiss" leadingIcon={<span><span hidden>Go</span><span style={{ display: 'none' }}>Close</span><span style={{ visibility: 'hidden' }}>Stop</span></span>} />)).toBeNull();
    const view = render(<span data-testid="s">a<i hidden>b</i><svg><title>c</title></svg><u>d</u>e</span>);
    expect(visibleText(view.getByTestId('s')).replace(/\s+/g, '')).toBe('ade');
  });
});

describe('the glyph is compared with the name on whole words', () => {
  it('a name that merely contains the letters is not enough: Go is not in Category', () => {
    expect(finding(<IconButton aria-label="Category">Go</IconButton>)).toContain('not contained');
    expect(finding(<IconButton aria-label="Forgo the offer">Go</IconButton>)).toContain('not contained');
    expect(finding(<IconButton aria-label="Page 12">1</IconButton>)).toContain('not contained');
  });

  it('a name with the word, in any case and spacing, or punctuation around it, is enough; a phrase must appear in order', () => {
    expect(finding(<IconButton aria-label="Go, then close">Go</IconButton>)).toBeNull();
    expect(finding(<IconButton aria-label="Say  GO now">go</IconButton>)).toBeNull();
    expect(finding(<IconButton aria-label="Next page">Next page</IconButton>)).toBeNull();
    expect(finding(<IconButton aria-label="Page next">Next page</IconButton>)).toContain('not contained');
  });
});
