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
