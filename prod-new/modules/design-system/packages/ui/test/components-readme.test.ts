// provenance: candidate; ttl: 2027-06-30; subject: the README documents every component directory (a section with an API table, states covered, accessibility notes and what is not checked, and a mention in the public surface), and the component-specific decisions of the form controls
// @vitest-environment node
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { isWorkedExample, workedExample } from './readme-duty.ts';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const readme = readFileSync(join(root, 'README.md'), 'utf8');
const componentsDir = join(root, 'src', 'components');
const dirs = readdirSync(componentsDir, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => d.name).sort();
const filesOf = (name: string): Map<string, string> => new Map(readdirSync(join(componentsDir, name)).map((file) => [file, readFileSync(join(componentsDir, name, file), 'utf8')]));
/**
 * The walk-through's scratch example (the `step: 1` block of "Adding a component") is exempt only while its directory holds
 * exactly the files of the walk-through, each byte-identical to its block (`isWorkedExample`): a real component that shares its name differs, so it needs its section.
 */
const exempt = dirs.filter((name) => isWorkedExample(name, filesOf(name), readme));
const components = dirs.filter((name) => !exempt.includes(name));
/** The README without its fenced blocks: the worked example carries a `## ExampleWidget` section and a surface line as TEXT TO COPY, and those must not count as documentation of a real component. */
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
    expect(workedExample(readme)?.name).toBe('ExampleWidget');
    expect(exempt.every((name) => name === 'ExampleWidget')).toBe(true);
  });

  it('the exemption is an identity check on the whole directory: the README example is exempt, any difference, extra or missing file is not', () => {
    const example = workedExample(readme);
    expect(example).toBeDefined();
    const files = new Map(example?.files ?? []);
    expect(files.size, 'the example has a .tsx, a .css and a test file').toBe(3);
    expect(isWorkedExample('ExampleWidget', files, readme)).toBe(true);
    const tsx = files.get('ExampleWidget.tsx') ?? '';
    expect(isWorkedExample('ExampleWidget', new Map(files).set('ExampleWidget.tsx', `${tsx} `), readme), 'a trailing space').toBe(false);
    expect(isWorkedExample('ExampleWidget', new Map(files).set('ExampleWidget.tsx', tsx.replace('ds-example-widget', 'ds-example-widge')), readme), 'one character').toBe(false);
    expect(isWorkedExample('ExampleWidget', new Map(files).set('extra.ts', 'export const x = 1;\n'), readme), 'an extra file').toBe(false);
    expect(isWorkedExample('ExampleWidget', new Map([['ExampleWidget.tsx', tsx]]), readme), 'only the .tsx').toBe(false);
    expect(isWorkedExample('ExampleWidget', new Map(), readme), 'an empty directory').toBe(false);
    expect(isWorkedExample('Rule', files, readme), 'another name with the same files').toBe(false);
    expect(isWorkedExample('ExampleWidget', files, 'no walk-through here'), 'a README with no step-1 block').toBe(false);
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

/** The four parts every component section has (README step 6). One list of PARTS, one check, run over the component directories. */
const PARTS: readonly string[] = ['| Prop | Type | Default | Notes |', '**States covered**', '**Accessibility**', '**Not checked here**'];
const missingParts = (text: string): string[] => PARTS.filter((part) => !text.includes(part));

/** The components whose section is checked for the four parts: every directory but the worked example. Not a list of names. */
const partsChecked = components;
const checked: string[] = [];

describe('every component section has an API table, the states covered, accessibility notes and what is not checked', () => {
  for (const name of partsChecked) {
    checked.push(name);
    it(`${name}: an API table, the states covered, accessibility notes and what is not checked`, () => {
      expect(missingParts(section(name)), `${name}: README section lacks`).toEqual([]);
    });
  }

  it('the check ran for every component directory except the worked example, read from the directory again (a narrowed list is red)', () => {
    const again = readdirSync(componentsDir, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => d.name).filter((name) => !isWorkedExample(name, filesOf(name), readme)).sort();
    expect(again.length).toBeGreaterThan(0);
    expect([...checked].sort()).toEqual(again);
  });

  it('missingParts names each part a section lacks', () => {
    expect(missingParts('')).toEqual(PARTS);
    expect(missingParts('| Prop | Type | Default | Notes |\n- **States covered**: x\n- **Accessibility**: x')).toEqual(['**Not checked here**']);
    expect(missingParts(`${PARTS.join('\n')}\n`)).toEqual([]);
  });
});

describe('the form controls document the decisions that are theirs', () => {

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
    for (const phrase of ['`test/components-readme.test.ts`', 'byte-identical', 'only a code fence']) expect(readme).toContain(phrase);
  });
});
