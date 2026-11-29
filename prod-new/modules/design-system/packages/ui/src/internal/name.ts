import type { ReactNode } from 'react';

/**
 * An accessible name the types demand: a control with no visible label must carry `aria-label` or `aria-labelledby`, so the nameless
 * form does not compile. A union, so any of the three is enough (and a caller may give several).
 */
export type Named = { children: ReactNode } | { 'aria-label': string } | { 'aria-labelledby': string };
