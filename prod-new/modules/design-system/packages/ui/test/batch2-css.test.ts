// provenance: candidate; ttl: 2027-06-30; subject: the IconButton, Badge and Callout stylesheets tie each size and tone class to the contract token of the same name, and every tone of Callout has its own border style as a cue that is not colour
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { BADGE_TONES } from '../src/components/Badge/Badge.tsx';
import { BUTTON_SIZES } from '../src/components/Button/Button.tsx';
import { CALLOUT_TONES } from '../src/components/Callout/Callout.tsx';
import { parseCss, stripCss } from './css.ts';

const components = join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'components');
const decls = (name: string) => parseCss(stripCss(readFileSync(join(components, name, `${name}.css`), 'utf8'))).decls;
const value = (name: string, selector: string, prop: string): string | undefined => decls(name).find((d) => d.selector === selector && d.prop === prop)?.value;

/** The feedback group each tone reads: success is positive, warning is caution, danger is negative. */
const GROUP: Readonly<Record<string, string>> = { info: 'info', success: 'positive', warning: 'caution', danger: 'negative' };

describe('IconButton sizes', () => {
  it('has a rule per Button size that sets the inline size from the control height of the same name', () => {
    for (const size of BUTTON_SIZES) expect(value('IconButton', `.ds-button.ds-icon-button--${size}`, 'min-inline-size'), size).toBe(`var(--ds-control-height-${size})`);
  });

  it('has no horizontal padding: the box is as wide as it is tall', () => {
    expect(value('IconButton', '.ds-button.ds-icon-button', 'padding-inline')).toBe('0');
  });
});

describe('tone classes read the feedback group of their tone', () => {
  for (const [name, tones, selector] of [
    ['Badge', BADGE_TONES.filter((t) => t !== 'neutral'), (t: string) => `.ds-badge--${t}`],
    ['Callout', CALLOUT_TONES, (t: string) => `.ds-callout--${t}`],
  ] as const) {
    for (const tone of tones) {
      it(`${name}: ${tone} reads color.feedback.${GROUP[tone] ?? '?'} for its fill, border and text`, () => {
        const group = GROUP[tone];
        expect(group, `no feedback group for the tone ${tone}`).toBeDefined();
        expect(value(name, selector(tone), 'background-color')).toBe(`var(--ds-color-feedback-${group ?? ''}-bg)`);
        expect(value(name, selector(tone), 'border-color')).toBe(`var(--ds-color-feedback-${group ?? ''}-border)`);
        expect(value(name, selector(tone), 'color')).toBe(`var(--ds-color-feedback-${group ?? ''}-text)`);
      });
    }
  }
});

describe('Callout: the tone is not colour alone', () => {
  it('each tone draws its start edge in a border style of its own', () => {
    const styles = CALLOUT_TONES.map((tone) => value('Callout', `.ds-callout--${tone}`, 'border-inline-start-style'));
    expect(styles.every((s) => s !== undefined)).toBe(true);
    expect(new Set(styles).size).toBe(CALLOUT_TONES.length);
  });
});
