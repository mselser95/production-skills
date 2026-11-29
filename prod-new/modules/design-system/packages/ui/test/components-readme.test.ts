// provenance: candidate; ttl: 2027-06-30; subject: the README documents every component directory (a section and a mention in the public surface) and the three form controls state their API, states, accessibility notes and what is not checked, and the Switch decision
// @vitest-environment node
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const readme = readFileSync(join(root, 'README.md'), 'utf8');
/**
 * The component the README's own walk-through adds in a scratch copy (the `step: 1` block of "Adding a component"). The six numbered
 * steps have no "document it" step and the walk writes no README text, so this one name, read from the README itself, is the only
 * component allowed to have no section: with it exempt the walk stays green, and without it the walk would fail on its own example.
 */
const workedExample = [...readme.matchAll(/<!-- file: src\/components\/(\w+)\/\1\.tsx step: 1 -->/g)].map((m) => m[1] ?? '');
const components = readdirSync(join(root, 'src', 'components'), { withFileTypes: true }).filter((d) => d.isDirectory() && !workedExample.includes(d.name)).map((d) => d.name).sort();
const indexSource = readFileSync(join(root, 'src', 'index.ts'), 'utf8');

/** The text of the README section `## <name>` up to the next `## ` heading, or '' when there is none. */
function section(name: string): string {
  const m = new RegExp(`^## ${name}\\n([\\s\\S]*?)(?=^## |$(?![\\s\\S]))`, 'm').exec(readme);
  return m?.[1] ?? '';
}

describe('the README has an entry for every component', () => {
  it('there are components to document, and the only exemption is the one the README itself works through', () => {
    expect(components).toEqual(expect.arrayContaining(['Button', 'Checkbox', 'Input', 'Switch']));
    expect(workedExample).toEqual(['Divider']);
  });

  for (const name of components) {
    it(`${name}: has its own section, and the public-surface paragraph names it and its props type`, () => {
      expect(section(name).trim(), `README.md has no "## ${name}" section`).not.toBe('');
      const surface = /Public surface[\s\S]*?No default exports\./.exec(readme)?.[0] ?? '';
      expect(surface, `the public-surface paragraph does not name ${name}`).toContain(`\`${name}\``);
      expect(surface, `the public-surface paragraph does not name ${name}Props`).toContain(`\`${name}Props\``);
    });

    it(`${name}: is exported from src/index.ts`, () => {
      expect(indexSource).toContain(`from './components/${name}/${name}.tsx'`);
    });
  }
});

describe('the form controls document the same things', () => {
  for (const name of ['Input', 'Checkbox', 'Switch']) {
    it(`${name}: an API table, the states covered, accessibility notes and what is not checked`, () => {
      const text = section(name);
      expect(text, `${name}: no API table`).toContain('| Prop | Type | Default | Notes |');
      for (const phrase of ['**States covered**', '**Accessibility**', '**Not checked here**']) expect(text, `${name}: missing ${phrase}`).toContain(phrase);
    });
  }

  it('Switch: states which element it is, and why, and what that costs', () => {
    const text = section('Switch');
    for (const phrase of ['role="switch"', '`<button role="switch" aria-checked>`', 'aria-checked', 'Enter', 'Space', 'The cost:']) expect(text, `Switch: missing ${phrase}`).toContain(phrase);
  });

  it('Checkbox: says indeterminate is a property, and documents the fieldset and legend group idiom and its fixture', () => {
    const text = section('Checkbox');
    for (const phrase of ['property, not an attribute', '`fieldset`', '`legend`', '`test/fixtures/form-idioms.tsx`', '`test/form-idioms.test.tsx`']) expect(text, `Checkbox: missing ${phrase}`).toContain(phrase);
  });

  it('Input: says the label is a real label, aria-invalid is only present while invalid, and the error does not move focus', () => {
    const text = section('Input');
    for (const phrase of ['`<label for>`', '`aria-invalid`', 'never\n  `"false"`', 'focus does not move', '`aria-describedby`']) expect(text, `Input: missing ${phrase}`).toContain(phrase);
  });

  it('says plainly that logical properties are not enforced by the grammar', () => {
    expect(readme).toContain('NOTHING enforces this today');
  });

  it('says the README section is a duty with no numbered step, enforced here and exempt for the worked example only', () => {
    for (const phrase of ['A seventh duty has no numbered step', '`test/components-readme.test.ts`', 'exempts exactly one name']) expect(readme).toContain(phrase);
  });
});
