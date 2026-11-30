// provenance: candidate; ttl: 2027-06-30; subject: the Select README section states each design decision with its source (native only and why, the combobox role, the kept native indicator and its cost, the placeholder option, the on-input warning, no read-only state); pinning: true
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const readme = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'README.md'), 'utf8').replace(/```[\s\S]*?```/g, '');
const text = /^## Select\n([\s\S]*?)(?=^## )/m.exec(readme)?.[1] ?? '';

describe('README: Select', () => {
  it('has a section of its own', () => {
    expect(text.length).toBeGreaterThan(3000);
  });

  it('says it is native only and why: no custom listbox, no role override, no key handling', () => {
    for (const phrase of ['No custom listbox, no `role` override, no key handling', 'keyboard model', 'platform picker on touch devices', 'out of scope']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says what the native roles are, and why multiple and size are refused', () => {
    for (const phrase of ['HTML-AAM', '`combobox`', '`listbox`', 'refused by the type']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says the native indicator is kept, why, and what it costs', () => {
    for (const phrase of ['native indicator is kept', 'no `appearance` rule', 'package ships no icon set', 'The cost:']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says what the placeholder option is, why it makes required validation fire, and what it costs', () => {
    for (const phrase of ['placeholder label option', 'value missing', 'is not `hidden`', 'cannot be chosen again', 'the HTML standard']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('warns that a change must not change context without telling the user', () => {
    for (const phrase of ['3.2.2 On Input', 'never changes context by itself', 'without telling the user']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says there is no read-only state, and what is not here', () => {
    for (const phrase of ['no `readonly` attribute', 'multiple selection', 'searchable select', 'custom popup']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('names the success criteria it answers to', () => {
    for (const criterion of ['1.3.1', '1.4.1', '1.4.11', '1.4.12', '2.5.8', '3.2.2', '3.3.2', '4.1.2']) expect(text, `missing WCAG ${criterion}`).toContain(criterion);
  });
});
