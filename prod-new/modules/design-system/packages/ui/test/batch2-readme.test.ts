// provenance: candidate; ttl: 2027-06-30; subject: the README sections of IconButton, Badge, Card and Callout state their API, states, accessibility notes and what is not checked, and the decisions that are not obvious from the code (the live-region default, the article element, colour is not the meaning)
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const prose = readFileSync(join(root, 'README.md'), 'utf8').replace(/```[\s\S]*?```/g, '');

function section(name: string): string {
  const m = new RegExp(`^## ${name}\\n([\\s\\S]*?)(?=^## |$(?![\\s\\S]))`, 'm').exec(prose);
  return m?.[1] ?? '';
}

describe('the new components document the same things as the form controls', () => {
  for (const name of ['IconButton', 'Badge', 'Card', 'Callout']) {
    it(`${name}: an API table, the states covered, accessibility notes and what is not checked`, () => {
      const text = section(name);
      expect(text, `${name}: no API table`).toContain('| Prop | Type | Default | Notes |');
      for (const phrase of ['**States covered**', '**Accessibility**', '**Not checked here**']) expect(text, `${name}: missing ${phrase}`).toContain(phrase);
    });
  }

  it('IconButton: the name is required by the types, the icon is decorative, wrappers use DistributiveOmit, there is no toggle', () => {
    const text = section('IconButton');
    for (const phrase of ['`aria-label`', '`aria-labelledby`', 'does not compile', '`DistributiveOmit`', '`aria-hidden`', 'no pressed', '24 by 24']) expect(text, `IconButton: missing ${phrase}`).toContain(phrase);
  });

  it('Badge: not a live region, not focusable, and the text carries the meaning', () => {
    const text = section('Badge');
    for (const phrase of ['`<span>`', 'not a live region', 'not focusable', 'colour alone', 'the text']) expect(text, `Badge: missing ${phrase}`).toContain(phrase);
  });

  it('Card: says which element and why, and that the level is required and never defaulted', () => {
    const text = section('Card');
    for (const phrase of ['`<article>`', '`aria-labelledby`', '`headingLevel`', 'landmark', 'plain `<div>`']) expect(text, `Card: missing ${phrase}`).toContain(phrase);
  });

  it('Callout: says why a static callout has no live-region role by default, and when to use status and alert', () => {
    const text = section('Callout');
    for (const phrase of ['announce a change', '`status`', '`alert`', 'no role', 'colour alone']) expect(text, `Callout: missing ${phrase}`).toContain(phrase);
  });
});
