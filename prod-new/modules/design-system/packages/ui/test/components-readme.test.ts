// provenance: candidate; ttl: 2027-06-30; subject: the README documents every component directory (a section and a mention in the public surface) and the three form controls state their API, states, accessibility notes and what is not checked, and the Switch decision
// @vitest-environment node
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { isWorkedExample, workedExample } from './readme-duty.ts';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const readme = readFileSync(join(root, 'README.md'), 'utf8');
const componentsDir = join(root, 'src', 'components');
const dirs = readdirSync(componentsDir, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => d.name).sort();
const sourceOf = (name: string): string => {
  const file = join(componentsDir, name, `${name}.tsx`);
  return existsSync(file) ? readFileSync(file, 'utf8') : '';
};
/**
 * The walk-through's scratch example (the `step: 1` block of "Adding a component") is exempt only while its source file is
 * byte-identical to that block (`isWorkedExample`): a real component that shares its name differs, so it needs its section.
 */
const exempt = dirs.filter((name) => isWorkedExample(name, sourceOf(name), readme));
const components = dirs.filter((name) => !exempt.includes(name));
/** The README without its fenced blocks: the worked example carries a `## Divider` section and a surface line as TEXT TO COPY, and those must not count as documentation of a real component. */
const prose = readme.replace(/```[\s\S]*?```/g, '');
const indexSource = readFileSync(join(root, 'src', 'index.ts'), 'utf8');

/** The text of the README section `## <name>` up to the next `## ` heading, or '' when there is none. */
function section(name: string): string {
  const m = new RegExp(`^## ${name}\\n([\\s\\S]*?)(?=^## |$(?![\\s\\S]))`, 'm').exec(prose);
  return m?.[1] ?? '';
}

describe('the README has an entry for every component', () => {
  it('there are components to document, and the only exemption is the one the README itself works through', () => {
    expect(components).toEqual(expect.arrayContaining(['Button', 'Checkbox', 'Input', 'Switch']));
    expect(workedExample(readme)?.name).toBe('Divider');
    expect(exempt.every((name) => name === 'Divider')).toBe(true);
  });

  it('the exemption is an identity check: the README example is exempt, a Divider that differs by one character is not', () => {
    const example = workedExample(readme);
    expect(example).toBeDefined();
    const source = example?.source ?? '';
    expect(isWorkedExample('Divider', source, readme)).toBe(true);
    expect(isWorkedExample('Divider', `${source} `, readme), 'a trailing space').toBe(false);
    expect(isWorkedExample('Divider', source.replace('ds-divider', 'ds-divide'), readme), 'one character').toBe(false);
    expect(isWorkedExample('Divider', '', readme), 'an empty file').toBe(false);
    expect(isWorkedExample('Rule', source, readme), 'another name with the same source').toBe(false);
    expect(isWorkedExample('Divider', source, 'no walk-through here'), 'a README with no step-1 block').toBe(false);
  });

  for (const name of components) {
    it(`${name}: has its own section`, () => {
      expect(section(name).trim(), `README.md has no "## ${name}" section`).not.toBe('');
    });

    it(`${name}: the public-surface paragraph names it and its props type`, () => {
      const surface = /Public surface[\s\S]*?No default exports\./.exec(prose)?.[0] ?? '';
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

  it('says logical properties are enforced by the stylesheet check, and what it refuses', () => {
    expect(readme).not.toContain('NOTHING enforces');
    for (const phrase of ['`physicalFindings`', '`margin-left`', '`text-align: left`', '`border-top-left-radius`', '`:dir()`']) expect(readme).toContain(phrase);
  });

  it('says the README section is step 6, enforced here, and only the worked example, unchanged, is exempt', () => {
    for (const phrase of ['`test/components-readme.test.ts`', 'byte-identical']) expect(readme).toContain(phrase);
  });
});
