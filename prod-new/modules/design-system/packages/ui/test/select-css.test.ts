// provenance: candidate; ttl: 2027-06-30; subject: the Select stylesheet keeps the native control and indicator (no appearance rule, no drawn chevron, no background image), declares no fixed block size or truncation, and is Input's stylesheet apart from the placeholder and read-only rules and one inline minimum; pinning: true
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { parseCss, stripCss } from './css.ts';

const components = join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'components');
const raw = (name: string): string => readFileSync(join(components, name, `${name}.css`), 'utf8');
const decls = (name: string) => parseCss(stripCss(raw(name))).decls;
const control = (prop: string): string[] => decls('Select').filter((d) => d.selector === '.ds-select__control' && d.prop === prop).map((d) => d.value);
const norm = (css: string): string => stripCss(css).replace(/\s+/g, ' ').trim();

describe('Select stylesheet', () => {
  it('keeps the native control and its native indicator: no appearance, no background image, no generated content, no pseudo-element of the control', () => {
    const refused = /^(appearance|-webkit-appearance|-moz-appearance|background-image|background|content|mask|mask-image|clip-path|forced-color-adjust)$/;
    expect(decls('Select').filter((d) => refused.test(d.prop)).map((d) => `${d.selector} { ${d.prop} }`)).toEqual([]);
    expect(decls('Select').filter((d) => /::?(before|after|-webkit-|-moz-)/.test(d.selector)).map((d) => d.selector)).toEqual([]);
  });

  it('never collapses below the single-line control: the minimum block size is the control height token', () => {
    expect(control('min-block-size')).toEqual(['var(--ds-control-height-md)']);
  });

  it('is as wide as its container and may shrink below its longest option, so a long label cannot push it out of its container', () => {
    expect(control('inline-size')).toEqual(['100%']);
    expect(control('min-inline-size')).toEqual(['0']);
  });

  it('declares no fixed or maximum block size, no overflow rule and no truncation of its own: text spacing and zoom do not clip it', () => {
    const refused = /^(block-size|height|max-block-size|max-height|overflow|overflow-x|overflow-y|overflow-block|overflow-inline|text-overflow|-webkit-line-clamp|line-clamp|field-sizing)$/;
    expect(decls('Select').filter((d) => refused.test(d.prop)).map((d) => `${d.selector} { ${d.prop} }`)).toEqual([]);
  });

  it('each permitted difference from Input is pinned by name, on both sides: Input has the read-only rule and the placeholder rule, Select has neither; Select has the inline minimum on the control, Input has none', () => {
    const selectors = (name: string): string[] => decls(name).map((d) => d.selector);
    const has = (name: string, selector: string, prop?: string): boolean => decls(name).some((d) => d.selector === selector && (prop === undefined || d.prop === prop));
    expect(has('Input', '.ds-input__control[readonly]')).toBe(true);
    expect(has('Input', '.ds-input__control::placeholder')).toBe(true);
    expect(selectors('Select').filter((s) => /readonly|read-only|placeholder/.test(s))).toEqual([]);
    expect(has('Select', '.ds-select__control', 'min-inline-size')).toBe(true);
    expect(has('Input', '.ds-input__control', 'min-inline-size')).toBe(false);
  });

  it('is the Input stylesheet apart from the placeholder rule, the read-only rule and the inline minimum: the same tokens, states and logical properties', () => {
    const placeholder = /\.ds-input__control::placeholder \{[^}]*\} ?/;
    const readonly = /\.ds-input__control\[readonly\] \{[^}]*\} ?/;
    const input = norm(raw('Input')).replace(placeholder, '').replace(readonly, '');
    const sheet = norm(raw('Select')).replace(/ds-select/g, 'ds-input').replace(' box-sizing: border-box; inline-size: 100%; min-inline-size: 0;', ' box-sizing: border-box; inline-size: 100%;');
    expect(input).not.toBe(norm(raw('Input')));
    expect(sheet).toBe(input);
  });
});
