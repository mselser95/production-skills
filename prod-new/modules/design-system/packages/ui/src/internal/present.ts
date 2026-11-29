import type { ReactNode } from 'react';

/** True when a slot holds something to render: not undefined, null, a boolean or an empty string (0 is content). */
export function isPresent(node: ReactNode): boolean {
  return node !== undefined && node !== null && typeof node !== 'boolean' && node !== '';
}
