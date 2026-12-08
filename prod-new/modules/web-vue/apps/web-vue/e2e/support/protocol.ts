// What a test tells the fake API (a script of answers) and what the fake API reports back (what it served).

/** One answer. `fixture` replays a recorded api-client fixture by file name (without `.json`). */
export type Step =
  | { readonly kind: 'fixture'; readonly fixture: string; readonly delayMs?: number }
  /**
   * The account object found in a recorded fixture (its body, or `items[item]` of a list body) sent as a 200: the recorded list and
   * create answers hold accounts (a zero, a negative, a zero-decimal currency) that no recorded single-account answer has.
   */
  | { readonly kind: 'account-of'; readonly fixture: string; readonly item?: number; readonly delayMs?: number }
  /** The recorded good account with `balance.currency` removed: a 200 whose body breaks the schema. */
  | { readonly kind: 'schema-invalid'; readonly delayMs?: number }
  /** The connection is destroyed with no answer (a real network failure for the browser). */
  | { readonly kind: 'drop' };

export interface ServedEntry {
  readonly path: string;
  readonly kind: Step['kind'] | 'unexpected-route';
  /** The http status sent, or null when the connection was dropped. */
  readonly status: number | null;
}
