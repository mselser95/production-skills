// provenance: candidate; ttl: 2027-06-30; subject: the wrapper of each text control (Input, Textarea, Select) may shrink below its content (`min-inline-size: 0`, the wrapper is the flex item of a caller's row) and its label, hint and error text wrap an unbroken word (`overflow-wrap: anywhere`); a stylesheet can state this, the layout itself is proved by the gallery's flex-row rows; pinning: true
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { parseCss, stripCss } from './css.ts';

const components = join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'components');
const decls = (name: string) => parseCss(stripCss(readFileSync(join(components, name, `${name}.css`), 'utf8'))).decls;
const values = (name: string, part: string, prop: string): string[] =>
  decls(name).filter((d) => d.selector === `.ds-${name.toLowerCase()}${part}` && d.prop === prop).map((d) => d.value);

describe.each(['Input', 'Textarea', 'Select'])('%s stylesheet in a caller\'s flex row', (name) => {
  it('the wrapper, which is the flex item, may shrink below its content: the inline minimum is zero', () => {
    expect(values(name, '', 'min-inline-size')).toEqual(['0']);
  });

  it.each(['__label', '__hint', '__error'])('the %s text wraps an unbroken word instead of forcing the width', (part) => {
    expect(values(name, part, 'overflow-wrap')).toEqual(['anywhere']);
  });
});
