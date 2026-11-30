// provenance: candidate; ttl: 2027-06-30; subject: the RadioGroup README section states each design decision with its source (native radios and no key handling, fieldset and legend with the radiogroup role, required on the options, aria-invalid on the group only, the shared stylesheet and its pin); pinning: true
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const readme = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'README.md'), 'utf8').replace(/```[\s\S]*?```/g, '');
const text = /^## RadioGroup\n([\s\S]*?)(?=^## )/m.exec(readme)?.[1] ?? '';

describe('README: RadioGroup', () => {
  it('has a section of its own', () => {
    expect(text.length).toBeGreaterThan(2000);
  });

  it('says why it handles no keys, with the sources of the radio behaviour', () => {
    for (const phrase of ['radio button state', 'Authoring Practices', 'sets no key handler and no `tabindex`', 'jsdom cannot prove']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says the group is a fieldset and legend with the radiogroup role, and why that role', () => {
    for (const phrase of ['`fieldset`', '`legend`', '`role="radiogroup"`', 'ARIA in HTML', '`aria-invalid` on `radiogroup`']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says required is native on the options, and aria-invalid sits on the group and on no option', () => {
    for (const phrase of ['`required` is the native attribute on every option', 'written on the GROUP only', 'does not support it on `radio`']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('names the success criteria it answers to', () => {
    for (const criterion of ['2.1.1', '1.3.1', '3.3.2', '4.1.2', '1.4.1', '2.4.7', '2.5.8']) expect(text, `missing WCAG ${criterion}`).toContain(criterion);
  });

  it('says what is shared with Checkbox and which test pins it', () => {
    for (const phrase of ['Shared with Checkbox', '`test/radio-group-css.test.ts`']) expect(text, `missing ${phrase}`).toContain(phrase);
  });
});
