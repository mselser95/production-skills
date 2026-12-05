// provenance: candidate; ttl: 2027-06-30; subject: every text/background and UI/background pair the tokens declare as used together holds its WCAG 2.x contrast in both themes, as the theme resolves it
import { createTheme } from '@ds-scope/theme';
import type { ContractPath } from '@ds-scope/theme';
import { contrastPairs, contrastRatio, MODES } from '@ds-scope/tokens';
import { describe, expect, it } from 'vitest';

// The pairs are DECLARED in the tokens package (color.semantic.json, $extensions['contrast.pairs']): each names a foreground token, the
// background it is drawn on, and what it is (body text, large text, non-text UI). The values are read through the THEME, which is what a
// component consumes, so a theme that stops forwarding a token is caught here too.
// The floors are the WCAG 2.x success criteria: body text 4.5:1 (1.4.3), large text 3:1 (1.4.3), non-text UI 3:1 (1.4.11). A declared
// `min` below its kind's floor is itself a failure: a pair cannot be declared its way out of the rule.
const FLOOR = { body: 4.5, large: 3, ui: 3 } as const;

describe('declared contrast pairs', () => {
  it('declares both body-text and non-text UI pairs (an empty list would pass vacuously)', () => {
    expect(contrastPairs.length).toBeGreaterThanOrEqual(40);
    // the pairs the ui stylesheets draw that are not text: input border, invalid border, focus ring on a sunken surface, switch thumb on its track
    for (const [fg, bg] of [['color.border.control', 'color.surface.page'], ['color.feedback.negative.border', 'color.surface.page'], ['color.border.focus', 'color.surface.sunken'], ['color.surface.page', 'color.border.strong'], ['color.border.control', 'color.surface.raised'], ['color.border.control', 'color.surface.sunken']]) {
      expect(contrastPairs.some((p) => p.fg === fg && p.bg === bg && p.kind === 'ui'), `${fg} on ${bg}`).toBe(true);
    }
    for (const kind of ['body', 'ui']) expect(contrastPairs.some((p) => p.kind === kind), kind).toBe(true);
  });

  for (const mode of MODES) {
    const theme = createTheme(mode);
    describe(`${mode} theme`, () => {
      for (const pair of contrastPairs) {
        it(`${pair.fg} on ${pair.bg} (${pair.kind}) meets ${Math.max(FLOOR[pair.kind], pair.min)}:1`, () => {
          const fg = theme[pair.fg as ContractPath];
          const bg = theme[pair.bg as ContractPath];
          expect(fg, `${pair.fg} is not in the ${mode} theme`).toBeDefined();
          expect(bg, `${pair.bg} is not in the ${mode} theme`).toBeDefined();
          expect(pair.min, `${pair.fg} on ${pair.bg} declares ${pair.min}:1, under the ${pair.kind} floor`).toBeGreaterThanOrEqual(FLOOR[pair.kind]);
          const need = Math.max(FLOOR[pair.kind], pair.min);
          const ratio = contrastRatio(fg, bg);
          expect(ratio, `${mode}: ${pair.fg} (${fg}) on ${pair.bg} (${bg}) is ${ratio.toFixed(2)}:1, needs ${need}:1`).toBeGreaterThanOrEqual(need);
        });
      }
    });
  }
});

// Input, Textarea and Select draw their resting boundary in border.control and their hover boundary in border.strong: the two must differ in
// both themes or hover has no visible cue.
describe('control border hover cue', () => {
  for (const mode of MODES) {
    it(`${mode}: border.control differs from border.strong`, () => {
      const theme = createTheme(mode);
      expect(theme['color.border.control']).not.toBe(theme['color.border.strong']);
      expect(contrastRatio(theme['color.border.control'], theme['color.border.strong'])).toBeGreaterThanOrEqual(1.2);
    });
  }
});
