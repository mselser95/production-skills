// provenance: candidate; ttl: 2027-06-30; subject: a loading Button, rendered with the package's own stylesheets, gives the spinner and the icon slot ONE size (the spinner's inline and block size and the slot's two minimums resolve to the same value) for every size, whatever selector a rule uses to reach them
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { cleanup, render } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { BUTTON_SIZES, Button } from '../src/components/Button/Button.tsx';
import { IconButton } from '../src/components/IconButton/IconButton.tsx';

const components = join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'components');
const sheets = readdirSync(components, { withFileTypes: true })
  .filter((d) => d.isDirectory())
  .map((d) => readFileSync(join(components, d.name, `${d.name}.css`), 'utf8'));
/** The tokens the spinner size is built from: distinct sentinels, so a size taken from another token is a different value. */
const TOKENS = ':root { --ds-space-inline-xs: 3px; --ds-space-inline-sm: 5px; --ds-space-inline-md: 13px; --ds-space-inline-lg: 29px; --ds-space-inline-xl: 41px; }';

const SIZE_PROPS = ['inline-size', 'block-size', 'width', 'height'];
const MIN_PROPS = ['min-inline-size', 'min-block-size', 'min-width', 'min-height'];

/** Render every loading shape in every size with the stylesheets (plus `extra`), and name each element whose resolved sizes are not all the one value `13px`. */
function renderedSizeFindings(extra = ''): string[] {
  const style = document.createElement('style');
  style.textContent = `${TOKENS}\n${sheets.join('\n')}\n${extra}`;
  document.head.append(style);
  const out: string[] = [];
  try {
    for (const size of BUTTON_SIZES) {
      const shapes = {
        'label beside the spinner, trailing slot': <Button size={size} loading trailingIcon="t">Go</Button>,
        'spinner over the leading slot': <Button size={size} loading leadingIcon="l">Go</Button>,
        'spinner over the trailing slot, no label': <Button size={size} loading trailingIcon="t" />,
        'icon button': <IconButton size={size} loading aria-label="Go">i</IconButton>,
      };
      for (const [shape, element] of Object.entries(shapes)) {
        const { container } = render(element);
        const spinner = container.querySelector('.ds-button__spinner');
        if (spinner === null) out.push(`${size} / ${shape}: no spinner is rendered`);
        else for (const p of SIZE_PROPS) if (getComputedStyle(spinner).getPropertyValue(p) !== '13px') out.push(`${size} / ${shape}: the spinner's ${p} is ${getComputedStyle(spinner).getPropertyValue(p)}, not 13px`);
        for (const slot of container.querySelectorAll('.ds-button__icon')) for (const p of MIN_PROPS) if (getComputedStyle(slot).getPropertyValue(p) !== '13px') out.push(`${size} / ${shape}: the icon slot's ${p} is ${getComputedStyle(slot).getPropertyValue(p)}, not 13px`);
        cleanup();
      }
    }
  } finally {
    style.remove();
  }
  return out;
}

describe('the loading spinner and its icon slot are one size, as the browser would resolve it', () => {
  it('today\'s stylesheets: the spinner and both slot minimums resolve to the one size, in every size and shape', () => {
    expect(renderedSizeFindings()).toEqual([]);
  });

  it.each([
    ['a child combinator that names no class', '.ds-button--loading > span { width: 5px; }'],
    ['an :is() parent and a universal child', ':is(.ds-button) > * { inline-size: 5px; }'],
    ['an attribute selector', '[aria-hidden="true"][class*="spinner"] { block-size: 5px; }'],
    ['a slot minimum from another token', '.ds-button--lg .ds-button__icon { min-inline-size: var(--ds-space-inline-lg); }'],
  ])('%s that resizes it is found by the rendered check', (_name, extra) => {
    expect(renderedSizeFindings(extra).length).toBeGreaterThan(0);
  });

  it('a :where() parent has no specificity: its size loses the cascade to the spinner\'s own rule, so it resizes nothing (and is not a finding)', () => {
    expect(renderedSizeFindings(':where(.ds-button) > * { inline-size: 5px; }')).toEqual([]);
  });
});
