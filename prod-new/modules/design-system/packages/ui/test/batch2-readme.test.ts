// provenance: candidate; ttl: 2027-06-30; subject: the README sections of IconButton, Badge, Card and Callout state the decisions that are not obvious from the code (the live-region default, the article element and the landmark facts, colour is not the meaning); the four parts every section has are checked over all components in test/components-readme.test.ts
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const prose = readFileSync(join(root, 'README.md'), 'utf8').replace(/```[\s\S]*?```/g, '');

function section(name: string): string {
  const m = new RegExp(`^## ${name}\\n([\\s\\S]*?)(?=^## |$(?![\\s\\S]))`, 'm').exec(prose);
  return (m?.[1] ?? '').replace(/\s+/g, ' ');
}

describe('the new components document their own decisions', () => {
  it('IconButton: the name is required by the types, the icon is decorative, wrappers use DistributiveOmit, there is no toggle', () => {
    const text = section('IconButton');
    for (const phrase of ['`aria-label`', '`aria-labelledby`', 'does not compile', '`DistributiveOmit`', '`aria-hidden`', 'no pressed', '24 by 24']) expect(text, `IconButton: missing ${phrase}`).toContain(phrase);
  });

  it('Badge: not a live region, not focusable, and the text carries the meaning', () => {
    const text = section('Badge');
    for (const phrase of ['`<span>`', 'writes no role', '`generic`', 'not a live region', 'not focusable', 'colour alone', 'the text']) expect(text, `Badge: missing ${phrase}`).toContain(phrase);
  });

  it('Card: says which element and why, and that the level is required and never defaulted', () => {
    const text = section('Card');
    for (const phrase of ['`<article>`', '`aria-labelledby`', '`headingLevel`', 'landmark', 'plain `<div>`', '`region`', 'is not a landmark role', 'unique label', 'falls back']) expect(text, `Card: missing ${phrase}`).toContain(phrase);
    for (const claim of ['ask for few', 're-fetched']) expect(text, `Card: still claims "${claim}", which was not found in the published practices`).not.toContain(claim);
  });

  it('Callout: says why a static callout has no live-region role by default, and when to use status and alert', () => {
    const text = section('Callout');
    for (const phrase of ['announce what is inserted', 'BEFORE the message is', 'not reliably announced', '`status`', '`alert`', 'no role', 'colour alone', '`aria-live`']) expect(text, `Callout: missing ${phrase}`).toContain(phrase);
  });
});
