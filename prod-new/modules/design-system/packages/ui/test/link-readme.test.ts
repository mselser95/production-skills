// provenance: candidate; ttl: 2027-06-30; subject: the Link README section states each design decision with its source (not a button, the element and its roles, the javascript: refusal and why it does not throw, the underline rule, visited unstyled, the new-window words and the rel merge, the target-size claim, what is not here); pinning: true
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const readme = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'README.md'), 'utf8').replace(/```[\s\S]*?```/g, '');
// line breaks inside a paragraph are not part of a phrase
const text = (/^## Link\n([\s\S]*?)(?=^## )/m.exec(readme)?.[1] ?? '').replace(/[ \t]*\n[ \t]*/g, ' ');

describe('README: Link', () => {
  it('has a section of its own', () => {
    expect(text.length).toBeGreaterThan(5000);
  });

  it('says a link is a destination and an action is a Button, and that href is required', () => {
    for (const phrase of ['`Button`', 'DESTINATION', '`href` is REQUIRED by the type', 'no link that works through `onClick` alone']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('names the element and its roles from the standards', () => {
    for (const phrase of ['HTML standard', 'HTML-AAM', '`generic`', 'WAI-ARIA', '`link` role', 'placeholder']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says `javascript:` is refused at run time, how, and why it does not throw', () => {
    for (const phrase of ['**`javascript:` is refused at run time.**', 'NO `href`', 'It does not throw', 'URL standard', 'The cost:']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says an inline link is always underlined, a standalone one gains it on hover and focus, and no prop removes it', () => {
    for (const phrase of ['1.4.1', 'F73', 'G183', 'always underlined', 'on hover AND on keyboard focus', 'no prop that removes the underline', 'underlined at rest too', 'ds-link--icon-only', 'Text links get no such border']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says visited is not styled, and why', () => {
    for (const phrase of ['Visited is not styled', '`text.link`', 'NO visited colour', 'When the contract has no token']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says what target _blank does: the caller chooses, rel is merged, the words are required by the type', () => {
    for (const phrase of ['never a default', 'noopener noreferrer', 'merged into the caller', 'G201', '3.2.5', '`newWindowLabel`', 'SAME window']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says what the target-size claim is, and that the gallery check has no inline exception', () => {
    for (const phrase of ['2.5.8', 'inline exception', 'EVERY enabled `a[href]`', 'relaxed line height']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says what is not here: a router, a disabled link, a button-like link', () => {
    for (const phrase of ['A router', '`preventDefault()`', 'A disabled link', '`aria-disabled`', 'A button-like link', 'a disabled `Button`']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('names the other success criteria it answers to', () => {
    for (const criterion of ['1.4.11', '2.4.4', '2.4.7']) expect(text, `missing WCAG ${criterion}`).toContain(criterion);
  });
});
