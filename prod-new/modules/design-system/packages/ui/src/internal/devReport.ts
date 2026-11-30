import { useEffect, useRef } from 'react';

/** Whether this is a production build (`process.env.NODE_ENV === 'production'`, the convention the bundlers rewrite). No `process` at all counts as development. */
export function isProduction(): boolean {
  try {
    return process.env.NODE_ENV === 'production';
  } catch {
    return false;
  }
}

/**
 * The package's development report, for a caller's mistake the component repairs: `console.error` ONCE per mounted instance (a ref keeps the
 * flag across StrictMode's simulated unmount and remount of the effects), only outside production, never throwing. Pass `undefined` for
 * "nothing to report". It runs in an effect, so a server render does not report. Same convention as `useUnnamedReport` in `name.ts`.
 */
export function useReportOnce(message: string | undefined): void {
  const reported = useRef(false);
  useEffect(() => {
    if (message === undefined || reported.current || isProduction()) return;
    reported.current = true;
    console.error(message);
  }, [message]);
}
