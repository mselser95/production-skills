import { useId } from 'react';

/** An id the standard accepts for a `for` and an `aria-describedby` token list: not empty, no ASCII whitespace (HTML: "must not contain any ASCII whitespace"). */
const USABLE_ID = /^[^\t\n\f\r ]+$/;

/**
 * The id a form control hangs its label, hint and error on. A caller's `id` wins only when it is usable: a non-empty string with no ASCII
 * whitespace. Anything else (undefined, `''`, `'a b'`, a cast non-string) is replaced by a generated id, because an empty id makes the
 * label's `for` point nowhere and the hint id `-hint` (shared by every such field), and a space splits one id into two in `aria-describedby`.
 */
export function useFieldId(id: string | undefined): string {
  const generated = useId();
  return typeof id === 'string' && USABLE_ID.test(id) ? id : generated;
}
