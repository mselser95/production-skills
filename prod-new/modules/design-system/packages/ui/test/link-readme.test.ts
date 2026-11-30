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

  it('says what the target-size claim is: an inline link relies on the Inline exception of 2.5.8, and what a caller must not do', () => {
    for (const phrase of ['2.5.8', '"Inline"', 'NO box of its own', 'What a caller must not do', 'alone in a block', 'EVERY enabled `a[href]`', 'not exempt']) expect(text, `missing ${phrase}`).toContain(phrase);
    expect(text, 'the removed block padding and its relaxed line height are no longer claimed').not.toContain('relaxed line height');
  });

  it('says what the Name rule refuses and what it cannot: the type, the run-time report, no throw', () => {
    for (const phrase of ['WRITTEN with no content and no name', 'cannot refuse a `string` that turns out empty at run time', 'ONCE per mounted instance', '`console.error`', 'never throws']) expect(text, `missing ${phrase}`).toContain(phrase);
    expect(text, 'the false claim is gone').not.toContain('with neither children nor a name does not compile');
  });

  it('says the owned attributes are dropped in every spelling, and a target is read as a keyword', () => {
    for (const phrase of ['Owned attributes, in every spelling', '`HREF`', '`xlinkHref`', 'NORMALISED keyword', 'treated as absent']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says a refused link drops its handlers and tabIndex', () => {
    for (const phrase of ['drops the `tabIndex` and every click, pointer and key-press handler']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says standalone is never used inside a sentence, with the technique names, and why no check is shipped', () => {
    for (const phrase of ['Never use `standalone` inside a sentence', 'F73', 'G183', 'colour alone', 'left out']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('says what is not here: a router, a disabled link, a button-like link', () => {
    for (const phrase of ['A router', '`preventDefault()`', 'A disabled link', '`aria-disabled`', 'A button-like link', 'a disabled `Button`']) expect(text, `missing ${phrase}`).toContain(phrase);
  });

  it('names the other success criteria it answers to', () => {
    for (const criterion of ['1.4.11', '2.4.4', '2.4.7']) expect(text, `missing WCAG ${criterion}`).toContain(criterion);
  });
});
