import { useId } from 'react';
import { useReportOnce } from './devReport.ts';

/** An id the standard accepts for a `for` and an `aria-describedby` token list: not empty, no ASCII whitespace (HTML: "must not contain any ASCII whitespace"). */
const USABLE_ID = /^[^\t\n\f\r ]+$/;

/**
 * The id a form control hangs its label, hint and error on. A caller's `id` wins only when it is usable: a non-empty string with no ASCII
 * whitespace. Anything else (undefined, `''`, `'a b'`, a cast non-string) is replaced by a generated id, because an empty id makes the
 * label's `for` point nowhere and the hint id `-hint` (shared by every such field), and a space splits one id into two in `aria-describedby`.
 * When a caller GAVE an id and it is replaced, the caller's own `<label for>` or `getElementById` no longer finds the control: that is reported
 * once in development (`useReportOnce`), naming `component` and the rejected id. An absent id (`undefined`) is not a mistake and reports nothing.
 */
export function useFieldId(id: string | undefined, component: string): string {
  const generated = useId();
  const usable = typeof id === 'string' && USABLE_ID.test(id);
  useReportOnce(id === undefined || usable ? undefined : `${component}: the id ${JSON.stringify(id)} is not usable (it must be non-empty and contain no whitespace), so a generated id is used instead. A <label for> or getElementById that relies on it will not find the control.`);
  return usable ? id : generated;
}
