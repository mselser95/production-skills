// provenance: candidate; ttl: 2027-06-30; subject: the RadioGroup stylesheet starts with the Checkbox stylesheet (same tokens, states and logical properties, class prefix renamed), keeps the browser-drawn radio (no appearance reset, no painted dot), and makes the group wrap, shrink and mirror; pinning: true
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { parseCss, stripCss } from './css.ts';

const components = join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'components');
const raw = (name: string): string => readFileSync(join(components, name, `${name}.css`), 'utf8');
const decls = parseCss(stripCss(raw('RadioGroup'))).decls;
const norm = (css: string): string => stripCss(css).replace(/\s+/g, ' ').trim();
const lists = (selector: string): string[] => selector.split(',').map((part) => part.trim());
const of = (selector: string, prop: string): string[] => decls.filter((d) => lists(d.selector).includes(selector) && d.prop === prop).map((d) => d.value);

describe('RadioGroup stylesheet', () => {
  it('starts with the Checkbox stylesheet, the class names renamed (ds-checkbox to ds-radio-group__option, its parts to ds-radio-group__<part>): the shared rules cannot drift', () => {
    const shared = norm(raw('Checkbox')).replace(/ds-checkbox--disabled/g, 'ds-radio-group__option--disabled').replace(/ds-checkbox__/g, 'ds-radio-group__').replace(/ds-checkbox/g, 'ds-radio-group__option');
    expect(norm(raw('RadioGroup')).startsWith(shared)).toBe(true);
  });

  it('the shared part is the WHOLE Checkbox stylesheet and ends where the group-only rules begin: a rule removed from Checkbox leaves RadioGroup with a rule Checkbox no longer has', () => {
    const shared = norm(raw('Checkbox')).replace(/ds-checkbox--disabled/g, 'ds-radio-group__option--disabled').replace(/ds-checkbox__/g, 'ds-radio-group__').replace(/ds-checkbox/g, 'ds-radio-group__option');
    const tail = norm(raw('RadioGroup')).slice(shared.length).trimStart();
    expect(tail.startsWith('.ds-radio-group {')).toBe(true);
    expect(decls.filter((d) => /^\.ds-radio-group__(option|control|label)/.test(d.selector) && !d.selector.includes(' ')).length).toBe(parseCss(stripCss(raw('Checkbox'))).decls.length);
  });

  it('keeps the radio the browser draws: no appearance reset, no painted dot, no pseudo-element on the control', () => {
    const selectors = decls.map((d) => d.selector);
    expect(decls.filter((d) => /^(-webkit-|-moz-)?appearance$/.test(d.prop)).map((d) => d.selector)).toEqual([]);
    expect(selectors.filter((s) => /::?(before|after)/.test(s))).toEqual([]);
    expect(decls.filter((d) => d.selector === '.ds-radio-group__control' && /^(background|background-color|border|border-radius|box-shadow)$/.test(d.prop))).toEqual([]);
    expect(of('.ds-radio-group__control', 'accent-color')).toEqual(['var(--ds-color-action-primary-default)']);
  });

  it('keeps the click target at least the small control height and the circle at the spacing step', () => {
    expect(of('.ds-radio-group__option', 'min-block-size')).toEqual(['var(--ds-control-height-sm)']);
    expect(of('.ds-radio-group__control', 'inline-size')).toEqual(['var(--ds-space-inline-lg)']);
    expect(of('.ds-radio-group__control', 'block-size')).toEqual(['var(--ds-space-inline-lg)']);
  });

  it('the group (not the drawn circle, which is sized from the spacing step) has no fixed width, no overflow rule and no minimum width of its content, so it shrinks to a narrow container', () => {
    expect(of('.ds-radio-group', 'min-inline-size')).toEqual(['0']);
    expect(of('.ds-radio-group', 'max-inline-size')).toEqual(['100%']);
    const refused = /^(inline-size|width|min-width|max-width|overflow|overflow-x|overflow-y|overflow-inline|white-space)$/;
    expect(decls.filter((d) => d.selector.startsWith('.ds-radio-group') && !/__(control|option|label)/.test(d.selector) && refused.test(d.prop)).map((d) => `${d.selector} { ${d.prop} }`)).toEqual([]);
  });

  it('the inline layout wraps; the block layout is a column', () => {
    expect(of('.ds-radio-group__list', 'flex-direction')).toEqual(['column']);
    expect(of('.ds-radio-group--inline .ds-radio-group__list', 'flex-wrap')).toEqual(['wrap']);
    expect(of('.ds-radio-group--inline .ds-radio-group__list', 'flex-direction')).toEqual(['row']);
  });

  it('the disabled group greys the label text and shows the not-allowed cursor through the fieldset pseudo-class', () => {
    expect(of('.ds-radio-group:disabled .ds-radio-group__option', 'color')).toEqual(['var(--ds-color-text-disabled)']);
    expect(of('.ds-radio-group:disabled .ds-radio-group__option', 'cursor')).toEqual(['not-allowed']);
  });
});
