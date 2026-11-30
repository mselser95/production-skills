// provenance: candidate; ttl: 2027-06-30; subject: the Textarea stylesheet resizes on the block axis only, keeps a single-line minimum block size, declares no fixed block size and no overflow rule (text spacing and zoom must not clip it), and is Input's stylesheet apart from the resize rule; pinning: true
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { parseCss, stripCss } from './css.ts';

const components = join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'components');
const raw = (name: string): string => readFileSync(join(components, name, `${name}.css`), 'utf8');
const decls = (name: string) => parseCss(stripCss(raw(name))).decls;
const control = (prop: string): string[] => decls('Textarea').filter((d) => d.selector === '.ds-textarea__control' && d.prop === prop).map((d) => d.value);

describe('Textarea stylesheet', () => {
  it('resizes on the block axis only: the physical vertical keyword (the logical block keyword is newer than the floor)', () => {
    expect(control('resize')).toEqual(['vertical']);
    expect(decls('Textarea').filter((d) => d.prop === 'resize')).toHaveLength(1);
  });

  it('never collapses below the single-line control: the minimum block size is the control height token', () => {
    expect(control('min-block-size')).toEqual(['var(--ds-control-height-md)']);
  });

  it('declares no fixed or maximum block size, no overflow rule and no truncation: the text box grows from rows and scrolls, so text spacing and zoom do not clip it', () => {
    const refused = /^(block-size|height|max-block-size|max-height|overflow|overflow-x|overflow-y|overflow-block|overflow-inline|text-overflow|-webkit-line-clamp|line-clamp|field-sizing)$/;
    expect(decls('Textarea').filter((d) => refused.test(d.prop)).map((d) => `${d.selector} { ${d.prop} }`)).toEqual([]);
  });

  it('the one permitted difference from Input is pinned on both sides: Textarea has the resize rule, Input has no resize rule at all', () => {
    expect(decls('Textarea').filter((d) => d.prop === 'resize').map((d) => `${d.selector} { ${d.prop}: ${d.value} }`)).toEqual(['.ds-textarea__control { resize: vertical }']);
    expect(decls('Input').filter((d) => d.prop === 'resize')).toEqual([]);
  });

  it('is the Input stylesheet apart from the resize rule: the same tokens, states and logical properties', () => {
    const norm = (css: string): string => stripCss(css).replace(/\s+/g, ' ').trim();
    const sheet = norm(raw('Textarea')).replace(/ds-textarea/g, 'ds-input').replace(' resize: vertical;', '');
    expect(sheet).toBe(norm(raw('Input')));
  });
});
