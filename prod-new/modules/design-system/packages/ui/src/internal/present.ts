import { Fragment, isValidElement } from 'react';
import type { ReactNode } from 'react';

/**
 * True when React would render something for a slot: not undefined, null, a boolean or an empty string (0 and ' ' are content), an
 * array holding some present item (recursively), and a fragment holding present children. Any other element is present.
 */
export function isPresent(node: ReactNode): boolean {
  if (Array.isArray(node)) return node.some((item: ReactNode) => isPresent(item));
  if (isValidElement<{ children?: ReactNode }>(node) && node.type === Fragment) return isPresent(node.props.children);
  return node !== undefined && node !== null && typeof node !== 'boolean' && node !== '';
}
