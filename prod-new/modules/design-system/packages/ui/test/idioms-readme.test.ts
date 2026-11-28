// provenance: candidate; ttl: 2027-06-30; subject: the README's composite-widget idioms name the roles the rules know and the fixtures that back them, and its spread-order claim names the check that really performs it
// @vitest-environment node
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { ACTIVE_DESCENDANT_CHILD_ROLES, COMPOSITE_ROLES } from './roles.ts';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const readme = readFileSync(join(root, 'README.md'), 'utf8');

describe('README: the idioms and the spread-order claim', () => {
  it('names every composite role and every active-descendant child role the rules know, in backticks', () => {
    expect([...COMPOSITE_ROLES, ...ACTIVE_DESCENDANT_CHILD_ROLES].filter((r) => !readme.includes(`\`${r}\``) && !readme.includes(`\`${r}*\``))).toEqual([]);
  });

  it('names the fixtures that back the idioms, and they exist', () => {
    for (const f of ['test/fixtures/idioms.tsx', 'test/composite.test.tsx']) {
      expect(readme).toContain(`\`${f}\``);
      expect(existsSync(join(root, f)), f).toBe(true);
    }
  });

  it('says plainly which handler positions stay impossible, and the scrim, Escape, Tabs and listbox idioms', () => {
    for (const phrase of ['Still impossible, and why', '**The scrim**', '**Escape for a dialog**', '**Tabs**', '**Listbox with an active descendant**', 'tabIndex={-1} aria-label']) expect(readme).toContain(phrase);
  });

  it('does not credit the text guard with the spread order: the owned-attribute test of step 4 is the check', () => {
    expect(readme).toContain('the text guard has NO\n   spread-order rule');
    expect(/goes AFTER `\{\.\.\.rest\}`[^*]*\*Checked by:\s*`test\/guard\.test\.ts`, `tsc`\.\*/.test(readme)).toBe(false);
    expect(readme).toContain('`test/rendered.test.tsx` (the owned-attribute test of step 4) for the spread order');
  });
});
