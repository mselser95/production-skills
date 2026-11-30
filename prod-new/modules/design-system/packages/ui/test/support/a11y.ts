import { getRoles, queryAllByRole } from '@testing-library/react';
import { expect } from 'vitest';

/** The role the element exposes (explicit or implicit), found the way Testing Library finds it. */
export function roleOf(element: HTMLElement): string {
  const roles = getRoles(element.ownerDocument.body);
  for (const [role, elements] of Object.entries(roles)) {
    if (elements.includes(element)) return role;
  }
  throw new Error(`the element <${element.localName}> exposes no role`);
}

/**
 * The shared accessibility check: the element has a non-empty accessible name (or exactly `expected`, a string or a
 * pattern). The name is computed by Testing Library's role query, so `aria-label`, `aria-labelledby` and content
 * (minus `aria-hidden` descendants) count as they do for assistive technology. EVERY interactive component's test
 * calls this; test/guard.test.ts fails a component test that does not.
 */
export function expectAccessibleName(element: HTMLElement, expected?: string | RegExp): void {
  const role = roleOf(element);
  const named = queryAllByRole(element.ownerDocument.body, role, { name: expected ?? /\S/, hidden: true });
  expect(named, `the ${role} <${element.localName}> must have ${expected === undefined ? 'an accessible name' : `the accessible name ${String(expected)}`}`).toContain(element);
}

const squash = (text: string): string => text.replace(/\s+/g, ' ').trim().toLowerCase();
/** The words of a text: runs of letters and digits, case folded. `Category` is one word, `Go` is another. */
const wordsOf = (text: string): string[] => squash(text).match(/[\p{L}\p{N}]+/gu) ?? [];
/** Whether `needle` occurs in `hay` as a run of WHOLE words. */
const hasWords = (hay: readonly string[], needle: readonly string[]): boolean => needle.length > 0 && hay.some((_, i) => needle.every((w, k) => hay[i + k] === w));

/** Elements whose contents are not text a person reads: a graphic's title and description are not drawn as text. */
const NOT_TEXT = new Set(['svg', 'title', 'desc', 'script', 'style', 'template']);
/** An element that is not rendered: the `hidden` attribute, `display: none`, `visibility: hidden` (read from the computed style, so a stylesheet counts too). */
function isHidden(el: Element): boolean {
  if (el.hasAttribute('hidden')) return true;
  const style = el.ownerDocument.defaultView?.getComputedStyle(el);
  return style?.display === 'none' || style?.visibility === 'hidden';
}
/** The text of `root` that is drawn as visible text: text nodes outside an svg, a title or a description, and outside anything hidden. */
export function visibleText(root: Element): string {
  let out = '';
  for (const node of root.childNodes) {
    if (node.nodeType === 3) out += node.textContent ?? '';
    else if (node.nodeType === 1) {
      const child = node as Element;
      if (!NOT_TEXT.has(child.localName) && !isHidden(child)) out += ` ${visibleText(child)} `;
    }
  }
  return out;
}

/**
 * The rule for an icon button whose icon is TEXT (WCAG 2.5.3, Label in Name): the visible text of the icon slot must be contained in the
 * accessible name, as the speech-input user says what they see. The text is what is DRAWN as text (a graphic's `<title>` is not), and it is
 * compared as whole WORDS (`Go` is not in `Category`), case and spacing aside. Returns the finding, or null. A glyph with no letter and no digit
 * (`+`, `×`, `>`) is refused too: an automated scan cannot decide whether `+` is "Add", so a symbol is passed as a graphic (an svg or an
 * image), never as text. Layout (the glyph fits the 24 px box) needs a browser and is not checked here.
 */
export function glyphNameFinding(button: HTMLElement): string | null {
  const slot = button.querySelector('.ds-button__icon');
  const glyph = squash(slot === null ? '' : visibleText(slot));
  if (glyph === '') return null;
  if (!/[\p{L}\p{N}]/u.test(glyph)) return `the icon "${glyph}" is a symbol passed as text: an automated scan cannot decide it, pass a graphic`;
  const role = roleOf(button);
  const glyphWords = wordsOf(glyph);
  const named = queryAllByRole(button.ownerDocument.body, role, { name: (name) => hasWords(wordsOf(name), glyphWords), hidden: true });
  return named.includes(button) ? null : `the icon text "${glyph}" is not contained in the accessible name (as whole words)`;
}
