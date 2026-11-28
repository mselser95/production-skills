// provenance: candidate; ttl: 2027-06-30; subject: stylesheet contract of every component, focus ring from the theme's focus token, motion respects reduced motion
// @vitest-environment node
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { isInteractive } from './rules.ts';

const components = join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'components');
const names = readdirSync(components, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => d.name).sort();
const read = (name: string, ext: string): string => {
  const file = join(components, name, `${name}.${ext}`);
  const alt = join(components, name, `${name}.module.css`);
  return readFileSync(existsSync(file) ? file : alt, 'utf8');
};

describe('stylesheet contract', () => {
  it('there are components to check', () => {
    expect(names).toContain('Button');
  });

  for (const name of names) {
    const sheet = read(name, 'css');
    const interactive = isInteractive(read(name, 'tsx'));

    it(`${name}: an interactive component draws its focus ring from color.border.focus on :focus-visible`, () => {
      if (!interactive) return;
      const rule = /[^{}]*:focus-visible[^{}]*\{([^}]*)\}/.exec(sheet);
      expect(rule, `${name}.css has no :focus-visible rule`).not.toBeNull();
      expect(rule?.[1] ?? '').toContain('var(--ds-color-border-focus)');
      expect(rule?.[1] ?? '').toMatch(/outline\s*:(?!\s*(?:none|0))/);
    });

    it(`${name}: no focus outline is removed without a replacement`, () => {
      expect(sheet).not.toMatch(/outline\s*:\s*(?:none|0)\s*;/);
    });

    it(`${name}: an animation is switched off under prefers-reduced-motion`, () => {
      if (!/\banimation\s*:/.test(sheet)) return;
      expect(sheet).toMatch(/@media\s*\(\s*prefers-reduced-motion\s*:\s*reduce\s*\)/);
    });
  }

  it('Button has a rule for every variant and size class of its contract', () => {
    const sheet = read('Button', 'css');
    for (const c of ['primary', 'secondary', 'destructive', 'sm', 'lg', 'xl', 'loading']) expect(sheet).toContain(`.ds-button--${c}`);
    expect(sheet).toContain('.ds-button:disabled');
  });
});
