import type { SafeTarget } from './safeTarget.ts';

/**
 * The ONLY file of the app that touches a navigation sink: the page's location, the history, `window.open`. Everything else is refused by ESLint
 * (`no-restricted-globals`/`no-restricted-syntax` for `location`, `history`, `window`, `open`, `setAttribute`, `.href =` and the like) and by the guard rule
 * `navigation-sink`, so a sink can only be reached through one of these wrappers, and each takes a `SafeTarget`: the branded result of `safeTarget` or
 * `appTarget`. A plain string, a concatenation, `safeTarget(x) ?? y` or a template literal does not type-check (test/safeTarget.types.test.ts).
 * A function added here takes a `SafeTarget` parameter and nothing else that reaches a sink (the guard checks the signatures).
 */
export type Navigator = Pick<Location, 'assign' | 'replace'>;

/** Leave this page for `target` (history entry added). `nav` is a seam for tests. */
export function navigate(target: SafeTarget, nav: Navigator = window.location): void {
  nav.assign(target);
}

/** Replace this page with `target` (no history entry). */
export function replaceWith(target: SafeTarget, nav: Navigator = window.location): void {
  nav.replace(target);
}

/** Open `target` in a new window that cannot reach this one (`noopener`, `noreferrer`). */
export function openWindow(target: SafeTarget): void {
  window.open(target, '_blank', 'noopener,noreferrer');
}

/** Add a history entry for an in-app `target` without leaving the page. */
export function pushHistory(target: SafeTarget): void {
  history.pushState({}, '', target);
}

/** Replace the current history entry with an in-app `target`. */
export function replaceHistory(target: SafeTarget): void {
  history.replaceState({}, '', target);
}
