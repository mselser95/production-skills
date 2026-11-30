// provenance: candidate; ttl: 2027-06-30; subject: the IconButton sizes tie to the control heights, and EVERY stylesheet that has tone classes (found by scanning the component directories, not from a list) reads the feedback group of each tone and gives each tone a cue that is not colour alone
// @vitest-environment node
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { BADGE_TONES } from '../src/components/Badge/Badge.tsx';
import { BUTTON_SIZES } from '../src/components/Button/Button.tsx';
import { CALLOUT_TONES } from '../src/components/Callout/Callout.tsx';
import { parseCss, spinnerSizeFindings, stripCss, subjectsOf } from './css.ts';

const components = join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'components');
const names = readdirSync(components, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => d.name).sort();
const raw = (name: string): string => readFileSync(join(components, name, `${name}.css`), 'utf8');
const decls = (name: string) => parseCss(stripCss(raw(name))).decls;
const value = (name: string, selector: string, prop: string): string | undefined => decls(name).find((d) => d.selector === selector && d.prop === prop)?.value;

/** The feedback group each tone reads: success is positive, warning is caution, danger is negative. */
const GROUP: Readonly<Record<string, string>> = { info: 'info', success: 'positive', warning: 'caution', danger: 'negative' };

/** The tones a stylesheet draws: the `.ds-<component>--<tone>` selectors whose tone is a feedback tone. Read from the CSS. */
function toneRules(name: string): Map<string, string> {
  const out = new Map<string, string>();
  for (const d of decls(name)) {
    const m = /^\.ds-[a-z-]+--(info|success|warning|danger)$/.exec(d.selector);
    if (m?.[1] !== undefined) out.set(m[1], d.selector);
  }
  return out;
}
const tonesOf = (name: string): string[] => [...toneRules(name).keys()];

/** The sheet says in a comment that the words carry the tone (`tone-cue: text`). */
function declaresTextCue(sheet: string): boolean {
  return [...sheet.matchAll(/\/\*[\s\S]*?\*\//g)].some((m) => /\btone-cue:\s*text\b/.test(m[0]));
}

/** The ONE pinned set of stylesheets that may exempt themselves from the tone rule with `tone-cue: text`: adding to it is a visible edit. */
const TEXT_CUE_SHEETS: readonly string[] = ['Badge'];

/**
 * The cue besides colour that tells the tones apart: `border` when EVERY tone sets its own `border-inline-start-style` and no two
 * share one; `text` when the sheet says in a comment (`tone-cue: text`) that the words carry it (a badge has a thin border, where a
 * style does not show); `none` otherwise, including a style that only some tones set or that two tones share.
 */
function toneCue(sheet: string, tones: readonly string[], styleOf: (tone: string) => string | undefined): 'border' | 'text' | 'none' {
  const styles = tones.map(styleOf);
  if (styles.every((s) => s !== undefined) && new Set(styles).size === tones.length) return 'border';
  const declared = declaresTextCue(sheet);
  return declared && styles.every((s) => s === undefined) ? 'text' : 'none';
}

const toneSheets = names.filter((name) => tonesOf(name).length > 0);

describe('IconButton sizes', () => {
  it('has a rule per Button size that sets the inline size from the control height of the same name', () => {
    for (const size of BUTTON_SIZES) expect(value('IconButton', `.ds-button.ds-icon-button--${size}`, 'min-inline-size'), size).toBe(`var(--ds-control-height-${size})`);
  });

  it('has no horizontal padding: the box is as wide as it is tall', () => {
    expect(value('IconButton', '.ds-button.ds-icon-button', 'padding-inline')).toBe('0');
  });

  it('inherits the icon box from Button (one owner): the icon button sheet sizes no icon slot of its own', () => {
    expect(decls('IconButton').filter((d) => d.selector.includes('__icon'))).toEqual([]);
  });
});

describe('every stylesheet with tone classes (found in the component directories)', () => {
  it('there are stylesheets with tones, and the tone constants of the components agree with their stylesheets', () => {
    expect(toneSheets.length).toBeGreaterThan(0);
    expect(tonesOf('Badge').sort()).toEqual(BADGE_TONES.filter((t) => t !== 'neutral').sort());
    expect(tonesOf('Callout').sort()).toEqual([...CALLOUT_TONES].sort());
  });

  for (const name of toneSheets) {
    for (const tone of tonesOf(name)) {
      it(`${name}: ${tone} reads color.feedback.${GROUP[tone] ?? '?'} for its fill, border and text`, () => {
        const group = GROUP[tone];
        expect(group, `no feedback group for the tone ${tone}`).toBeDefined();
        const selector = toneRules(name).get(tone) ?? '';
        expect(value(name, selector, 'background-color')).toBe(`var(--ds-color-feedback-${group ?? ''}-bg)`);
        expect(value(name, selector, 'border-color')).toBe(`var(--ds-color-feedback-${group ?? ''}-border)`);
        expect(value(name, selector, 'color')).toBe(`var(--ds-color-feedback-${group ?? ''}-text)`);
      });
    }

    it(`${name}: the tone is not colour alone: each tone draws a border style of its own, or the sheet declares that the text is the cue`, () => {
      const cue = toneCue(raw(name), tonesOf(name), (tone) => value(name, toneRules(name).get(tone) ?? '', 'border-inline-start-style'));
      expect(cue, `${name}.css: the tones differ by colour alone`).not.toBe('none');
    });
  }

  it('only the pinned stylesheets declare tone-cue: text (a new exemption from the tone rule is a visible edit of this list)', () => {
    expect(names.filter((name) => declaresTextCue(raw(name)))).toEqual([...TEXT_CUE_SHEETS]);
    expect(declaresTextCue('/* tone-cue: text */ .a {}')).toBe(true);
    expect(declaresTextCue('.a { color: red; } /* a plain comment */')).toBe(false);
  });

  it('toneCue tells the three cases apart', () => {
    const style = (m: Record<string, string>) => (tone: string) => m[tone];
    expect(toneCue('', ['info', 'danger'], style({ info: 'dotted', danger: 'double' }))).toBe('border');
    expect(toneCue('', ['info', 'danger'], style({ info: 'solid', danger: 'solid' })), 'two tones share one style').toBe('none');
    expect(toneCue('', ['info', 'danger'], style({ info: 'dotted' })), 'only some tones set one').toBe('none');
    expect(toneCue('', ['info', 'danger'], style({})), 'no cue at all').toBe('none');
    expect(toneCue('/* tone-cue: text. the words carry it */', ['info', 'danger'], style({}))).toBe('text');
    expect(toneCue('/* tone-cue: text */', ['info', 'danger'], style({ info: 'dotted', danger: 'dotted' })), 'a declared text cue does not excuse a shared style').toBe('none');
  });

  it('Callout draws its start edge in four different border styles', () => {
    const styles = CALLOUT_TONES.map((tone) => value('Callout', `.ds-callout--${tone}`, 'border-inline-start-style'));
    expect(styles.every((s) => s !== undefined)).toBe(true);
    expect(new Set(styles).size).toBe(CALLOUT_TONES.length);
  });
});

describe('Button owns the size of the REPLACED content of its icon slots, not of the slots, and an icon button inherits it', () => {
  const slot = '.ds-button__icon';
  const fill = `${slot} > :is(svg, img)`;
  it('the slot sizes itself to its content above the spinner\'s minimum: it sets no width or height, so a text glyph keeps its own width', () => {
    for (const prop of ['inline-size', 'block-size', 'width', 'height']) {
      expect(value('Button', slot, prop), prop).toBeUndefined();
      expect(value('Button', '.ds-button--sm .ds-button__icon', prop), `sm ${prop}`).toBeUndefined();
    }
  });

  it('the slot is never smaller than the spinner that may replace it: its two minimums and the spinner\'s two sizes read ONE property of the button, which is a space token', () => {
    const prop = '--_spinner-size';
    expect(value('Button', '.ds-button', prop)).toBe('var(--ds-space-inline-md)');
    for (const p of ['inline-size', 'block-size']) expect(value('Button', '.ds-button__spinner', p), `spinner ${p}`).toBe(`var(${prop})`);
    for (const p of ['min-inline-size', 'min-block-size']) expect(value('Button', slot, p), `slot ${p}`).toBe(`var(${prop})`);
  });

  it('an svg or an image that is a child of the slot is a square from the space scale, smaller on the smallest control, and is contained in it (an unsized svg is 300 by 150, an image has its own pixels)', () => {
    for (const prop of ['inline-size', 'block-size']) {
      expect(value('Button', fill, prop), prop).toBe('var(--ds-space-inline-lg)');
      expect(value('Button', `.ds-button--sm ${fill}`, prop), `sm ${prop}`).toBe('var(--ds-space-inline-md)');
    }
    expect(value('Button', fill, 'object-fit')).toBe('contain');
  });

  it('while loading the spinner is drawn over the slot it replaces, which keeps its size: the slot is hidden, the spinner shown and out of flow', () => {
    expect(value('Button', '.ds-button__icon--busy', 'visibility')).toBe('hidden');
    expect(value('Button', '.ds-button__icon--busy > .ds-button__spinner', 'visibility')).toBe('visible');
    expect(value('Button', '.ds-button__icon--busy > .ds-button__spinner', 'position')).toBe('absolute');
  });
});

describe('the spinner and its slot have ONE size source, across every component stylesheet', () => {
  const sheets = names.map((name) => ({ name: `${name}.css`, css: raw(name) }));
  const real = (override: { name: string; extra: string }) => sheets.map((s) => (s.name === override.name ? { ...s, css: `${s.css}\n${override.extra}` } : s));

  it('today\'s stylesheets: every spinner size, every slot minimum and the one declaration of --_spinner-size are the guaranteed ones', () => {
    expect(sheets.map((s) => s.name)).toContain('IconButton.css');
    expect(spinnerSizeFindings(sheets)).toEqual([]);
  });

  it('a compound selector in IconButton.css that sizes the spinner from another token is refused', () => {
    const out = spinnerSizeFindings(real({ name: 'IconButton.css', extra: '.ds-button.ds-icon-button .ds-button__spinner { inline-size: var(--ds-space-inline-lg); block-size: var(--ds-space-inline-lg); }' }));
    expect(out).toHaveLength(2);
    expect(out.join('\n')).toContain('IconButton.css');
    expect(out.join('\n')).toContain("the spinner's inline-size must be var(--_spinner-size)");
  });

  it('a compound selector in Button.css that sizes the spinner (width, a list selector, a pseudo) is refused', () => {
    for (const extra of ['.ds-button--lg .ds-button__spinner { width: var(--ds-space-inline-lg); }', '.a, .ds-button__icon--busy > .ds-button__spinner { height: var(--ds-space-inline-lg); }', '.ds-button__spinner:not(.x) { inline-size: var(--ds-space-inline-lg); }']) {
      expect(spinnerSizeFindings(real({ name: 'Button.css', extra })), extra).toHaveLength(1);
    }
  });

  it('--_spinner-size may be declared only on .ds-button in Button.css (another selector, another sheet: refused)', () => {
    expect(spinnerSizeFindings(real({ name: 'Button.css', extra: '.ds-button--lg { --_spinner-size: var(--ds-space-inline-lg); }' }))).toHaveLength(1);
    expect(spinnerSizeFindings(real({ name: 'IconButton.css', extra: '.ds-button { --_spinner-size: var(--ds-space-inline-lg); }' }))).toHaveLength(1);
    expect(spinnerSizeFindings(real({ name: 'Card.css', extra: '.ds-button { --_spinner-size: var(--ds-space-inline-lg); }' }))).toHaveLength(1);
  });

  it('a slot minimum that is not the spinner\'s size is refused in any compound form (a rule that is not about the slot or the spinner is not)', () => {
    expect(spinnerSizeFindings(real({ name: 'IconButton.css', extra: '.ds-icon-button .ds-button__icon { min-inline-size: var(--ds-space-inline-lg); }' }))).toHaveLength(1);
    expect(spinnerSizeFindings(real({ name: 'IconButton.css', extra: '.ds-icon-button .ds-button__icon { min-inline-size: var(--_spinner-size); }' }))).toEqual([]);
    expect(spinnerSizeFindings(real({ name: 'IconButton.css', extra: '.ds-button__spinner .ds-icon-button { inline-size: var(--ds-space-inline-lg); }' }))).toEqual([]);
    expect(spinnerSizeFindings(real({ name: 'IconButton.css', extra: '.ds-button__icon--busy { min-inline-size: var(--ds-space-inline-lg); }' }))).toEqual([]);
  });

  it('a spinner or slot rule whose subject is a selector function or a compound is read too (:is, :where, a compound with a class or an attribute)', () => {
    for (const extra of [
      ':is(.ds-button__spinner) { inline-size: var(--ds-space-inline-lg); }',
      ':where(.ds-button__spinner, .x) { width: var(--ds-space-inline-lg); }',
      '.ds-button__spinner.x { block-size: var(--ds-space-inline-lg); }',
      'span.ds-button__spinner[data-x] { height: var(--ds-space-inline-lg); }',
      '.x > .ds-button__spinner:first-child { min-width: var(--ds-space-inline-lg); }',
    ]) {
      expect(spinnerSizeFindings(real({ name: 'Button.css', extra })), extra).toHaveLength(1);
    }
    for (const extra of ['.ds-button__spinner-x { inline-size: var(--ds-space-inline-lg); }', '.x-ds-button__spinner { inline-size: var(--ds-space-inline-lg); }']) {
      expect(spinnerSizeFindings(real({ name: 'Button.css', extra })), extra).toEqual([]);
    }
  });

  it('subjectsOf reads the last compound of every selector in a list', () => {
    expect(subjectsOf('.a .b > .c:hover, .d')).toEqual(['.c:hover', '.d']);
  });
});
