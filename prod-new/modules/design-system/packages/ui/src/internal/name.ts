import type { ReactNode } from 'react';

/**
 * An accessible name the types demand: a control with no visible label must carry `aria-label` or `aria-labelledby`, so the nameless
 * form does not compile. A union, so any of the three is enough (and a caller may give several).
 */
/**
 * `Omit` on a union keeps only the keys every member shares, which drops the name requirement: a wrapper typed
 * `Omit<CheckboxProps, 'className'>` then fits no member when it spreads its props back. `DistributiveOmit` omits from each member.
 */
export type DistributiveOmit<T, K extends PropertyKey> = T extends unknown ? Omit<T, K> : never;

export type Named = { children: ReactNode } | { 'aria-label': string } | { 'aria-labelledby': string };
