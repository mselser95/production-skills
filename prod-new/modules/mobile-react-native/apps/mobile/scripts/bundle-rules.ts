// The pure part of the bundle gate: what a built bundle must not contain, and how a size is compared with its budget. No file system, no process:
// `test/bundle-rules.test.ts` feeds it good and bad bytes, `bundle-check.mjs` feeds it the real export.

/** The Hermes bytecode magic number, little endian (0x1F1903C103BC1FC6). A file named `.hbc` that does not start with it is not what the export claims. */
export const HERMES_MAGIC: readonly number[] = [0xc6, 0x1f, 0xbc, 0x03, 0xc1, 0x03, 0x19, 0x1f];

/** Secret-looking strings. Each is narrow on purpose (a word like "token" appears in honest library code); the name is reported, never the match. */
export const SECRET_PATTERNS: readonly (readonly [string, RegExp])[] = [
  ['private key block', /-----BEGIN [A-Z ]*PRIVATE KEY-----/],
  ['AWS access key id', /(?:AKIA|ASIA)[0-9A-Z]{16}/],
  ['GitHub token', /gh[pousr]_[A-Za-z0-9]{36,}/],
  ['Slack token', /xox[abprs]-[A-Za-z0-9-]{10,}/],
  ['Stripe live key', /[sr]k_live_[A-Za-z0-9]{16,}/],
  ['JSON web token', /eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}/],
  ['bearer credential', /Bearer [A-Za-z0-9._~+/-]{24,}=*/],
  ['credential in a URL', /https?:\/\/[^\s/:@"']{1,64}:[^\s/@"']{1,64}@[A-Za-z0-9.-]+/],
  ['secret-named public variable', /EXPO_PUBLIC_[A-Z0-9_]*(?:SECRET|TOKEN|PASSWORD|PRIVATE|CREDENTIAL|API_KEY)/],
];

// No pattern starts or ends with a word boundary (`\b`): Hermes stores its strings back to back in one table, with no separator, so the character
// before a secret is whatever string came before it (measured: a planted key id was missed by an anchored pattern and found by this one).

/** Strings that exist in a development bundle and not in a production one (measured: react-refresh, the refresh runtime and the devtools hook). */
export const DEV_MARKERS = ['react-refresh', 'RefreshReg', 'react-devtools', 'setUpDeveloperTools'];

export interface Finding {
  readonly rule: string;
  readonly detail: string;
}

export function scanBundle(name: string, bytes: Uint8Array): Finding[] {
  const out: Finding[] = [];
  if (name.endsWith('.hbc') && !HERMES_MAGIC.every((b, i) => bytes[i] === b)) out.push({ rule: 'not-hermes', detail: `${name} does not start with the Hermes bytecode magic number` });
  const text = Buffer.from(bytes).toString('latin1');
  for (const [label, rx] of SECRET_PATTERNS) if (rx.test(text)) out.push({ rule: 'secret', detail: `${name} contains a ${label}` });
  for (const marker of DEV_MARKERS) if (text.includes(marker)) out.push({ rule: 'dev-module', detail: `${name} contains the development-only marker ${marker}` });
  return out;
}

/** The value the build was given for the canary must not be in the output: only EXPO_PUBLIC_ names are inlined, and the canary has none. */
export function scanCanary(name: string, bytes: Uint8Array, canary: string): Finding[] {
  return Buffer.from(bytes).toString('latin1').includes(canary) ? [{ rule: 'env-leak', detail: `${name} contains the value of a variable that is not EXPO_PUBLIC_` }] : [];
}

/** `sizes` are gzip bytes per file class; `budgets` are the integers of budget.json. */
export function overBudget(sizes: Readonly<Record<string, number>>, budgets: Readonly<Record<string, unknown>>): Finding[] {
  const out: Finding[] = [];
  for (const [cls, size] of Object.entries(sizes)) {
    const limit = budgets[cls];
    if (typeof limit !== 'number' || !Number.isInteger(limit) || limit <= 0) out.push({ rule: 'budget', detail: `file class .${cls} (${size} bytes gzip) has no budget` });
    else if (size > limit) out.push({ rule: 'budget', detail: `.${cls} is ${size} bytes gzip, over its budget of ${limit}` });
  }
  if (!('hbc' in sizes)) out.push({ rule: 'budget', detail: 'the export has no .hbc bundle, so nothing was measured' });
  return out;
}
