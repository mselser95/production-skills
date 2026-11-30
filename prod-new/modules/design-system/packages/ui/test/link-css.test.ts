// provenance: candidate; ttl: 2027-06-30; subject: the Link stylesheet underlines an inline link at rest, gives a standalone link its underline on hover and focus, styles no visited colour, draws the ring, wraps long labels, is a 24 pixel target by itself and hides the new-window words with the visually hidden idiom; pinning: true
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { parseCss, stripCss } from './css.ts';

const raw = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'components', 'Link', 'Link.css'), 'utf8');
const decls = parseCss(stripCss(raw)).decls;
/** The value of `prop` in a rule whose selector (or one item of its selector list) is `selector`. */
const value = (selector: string, prop: string): string | undefined => decls.find((d) => d.selector.split(/\s*,\s*/).includes(selector) && d.prop === prop)?.value;

describe('Link stylesheet', () => {
  it('an inline link is underlined at rest, in the theme link colour, and nothing in the sheet removes that underline from it', () => {
    expect(value('.ds-link:any-link', 'text-decoration')).toBe('underline');
    expect(value('.ds-link:any-link', 'color')).toBe('var(--ds-color-text-link)');
    const removers = decls.filter((d) => /^text-decoration(-line)?$/.test(d.prop) && /\bnone\b/.test(d.value)).map((d) => d.selector);
    expect(removers, 'only the standalone variant may have no underline').toEqual(['.ds-link--standalone:any-link']);
  });

  it('a standalone link has no underline at rest and gains it on hover AND on keyboard focus', () => {
    expect(value('.ds-link--standalone:any-link', 'text-decoration')).toBe('none');
    expect(value('.ds-link--standalone:any-link:hover', 'text-decoration')).toBe('underline');
    expect(value('.ds-link--standalone:any-link:focus-visible', 'text-decoration')).toBe('underline');
  });

  it('hover changes the colour to the theme hover colour and thickens the underline', () => {
    expect(value('.ds-link:any-link:hover', 'color')).toBe('var(--ds-color-text-link-hover)');
    expect(value('.ds-link:any-link:hover', 'text-decoration-thickness')).toBe('var(--ds-border-width-medium)');
  });

  it('styles no visited colour: the contract has none, and the colour rule covers a visited link too', () => {
    expect(raw.replace(/\/\*[\s\S]*?\*\//g, '')).not.toMatch(/:visited/);
    expect(decls.filter((d) => /visited/.test(d.selector))).toEqual([]);
  });

  it('every rule that styles the link is on :any-link, so an anchor with no href is plain text', () => {
    const own = decls.filter((d) => /^\.ds-link(--[a-z]+)?(:|$)/.test(d.selector) && !d.selector.includes(':focus-visible') && !d.selector.includes('__'));
    expect(own.length).toBeGreaterThan(0);
    expect(own.filter((d) => !d.selector.includes(':any-link')).map((d) => d.selector)).toEqual([]);
  });

  it('draws the focus ring as an outline from the focus border colour', () => {
    expect(value('.ds-link:focus-visible', 'outline')).toBe('var(--ds-border-width-medium) solid var(--ds-color-border-focus)');
    expect(value('.ds-link:focus-visible', 'outline-offset')).toBe('var(--ds-border-width-medium)');
  });

  it('wraps a long unbroken label instead of overflowing', () => {
    expect(value('.ds-link:any-link', 'overflow-wrap')).toBe('anywhere');
    expect(value('.ds-link--standalone:any-link', 'max-inline-size')).toBe('100%');
  });

  it('a standalone link is a 24 pixel target by itself: block padding and a minimum inline size from the space scale', () => {
    expect(value('.ds-link--standalone:any-link', 'padding-block')).toBe('var(--ds-space-inset-sm)');
    expect(value('.ds-link--standalone:any-link', 'min-inline-size')).toBe('var(--ds-space-inline-lg)');
    expect(value('.ds-link--standalone:any-link', 'display')).toBe('inline-block');
  });

  it('an inline link has no block padding, no display and no size of its own: its box is its text, inside its line, and it relies on the Inline exception of the target size criterion', () => {
    for (const prop of ['padding-block', 'padding', 'padding-top', 'padding-bottom', 'display', 'min-block-size', 'min-inline-size', 'block-size', 'inline-size', 'line-height']) {
      expect(value('.ds-link:any-link', prop), prop).toBeUndefined();
    }
  });

  it('the icon is an atomic inline so the underline is not drawn through it, and sits at the inline start or end', () => {
    expect(value('.ds-link__icon', 'display')).toBe('inline-flex');
    expect(value('.ds-link__icon--leading', 'margin-inline-end')).toBe('var(--ds-space-inline-sm)');
    expect(value('.ds-link__icon--trailing', 'margin-inline-start')).toBe('var(--ds-space-inline-sm)');
  });

  it('the new-window words use the visually hidden idiom: out of the flow, one pixel, clipped', () => {
    expect(value('.ds-link__cue', 'position')).toBe('absolute');
    expect(value('.ds-link__cue', 'clip')).toBe('rect(0 0 0 0)');
    expect(value('.ds-link__cue', 'overflow')).toBe('hidden');
    expect(value('.ds-link__cue', 'inline-size')).toBe('1px');
    expect(value('.ds-link__cue', 'block-size')).toBe('1px');
    expect(value('.ds-link__cue', 'display')).toBeUndefined();
    expect(value('.ds-link__cue', 'visibility')).toBeUndefined();
  });

  it('in forced colours a standalone link is underlined at rest; the inline variant has no forced-colours override', () => {
    const fc = raw.replace(/\/\*[\s\S]*?\*\//g, '').match(/@media \(forced-colors: active\)\s*\{([\s\S]*?\n\})/);
    expect(fc, 'a forced-colors block exists').not.toBeNull();
    const inner = fc?.[1] ?? '';
    expect(inner).toMatch(/\.ds-link--standalone:any-link\s*\{\s*text-decoration:\s*underline;\s*\}/);
    expect(inner).not.toMatch(/\.ds-link:any-link/);
    expect(inner).not.toMatch(/\bnone\b/);
  });

  it('an icon-only link is not exempt from the minimum: a 24 by 24 flex box of its own, border included, in both variants', () => {
    expect(value('.ds-link--icon-only:any-link', 'display')).toBe('inline-flex');
    expect(value('.ds-link--icon-only:any-link', 'box-sizing')).toBe('border-box');
    expect(value('.ds-link--icon-only:any-link', 'min-inline-size')).toBe('var(--ds-space-inline-lg)');
    expect(value('.ds-link--icon-only:any-link', 'min-block-size')).toBe('var(--ds-space-inline-lg)');
    expect(value('.ds-link--standalone.ds-link--icon-only:any-link', 'display'), 'the standalone modifier does not undo it').toBeUndefined();
  });

  it('an icon-only link has a transparent border of the token width, paid for inside the box (border-box), and the standalone one pays with its padding; no other variant has a border', () => {
    expect(value('.ds-link--icon-only:any-link', 'border')).toBe('var(--ds-border-width-thin) solid transparent');
    expect(value('.ds-link--icon-only:any-link', 'margin-inline')).toBeUndefined();
    expect(value('.ds-link--standalone.ds-link--icon-only:any-link', 'padding-block')).toBe('calc(var(--ds-space-inset-sm) - var(--ds-border-width-thin))');
    expect(value('.ds-link--standalone.ds-link--icon-only:any-link', 'padding-inline')).toBe('calc(var(--ds-space-inline-xs) - var(--ds-border-width-thin))');
    expect(decls.filter((d) => /^border(-(?!radius)|$)/.test(d.prop)).map((d) => d.selector)).toEqual(['.ds-link--icon-only:any-link']);
    expect(value('.ds-link:any-link', 'border')).toBeUndefined();
    expect(value('.ds-link--standalone:any-link', 'border')).toBeUndefined();
  });
});
