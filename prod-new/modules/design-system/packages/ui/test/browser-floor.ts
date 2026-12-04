// The browser floor, as data. The README states a floor; this file COMPUTES it from the CSS features the shipped stylesheets use, so the
// sentence cannot be written from memory. test/browser-floor.test.ts walks every stylesheet under src/, collects every feature (property
// name, custom property, value function, pseudo-class and pseudo-element, at-rule, media feature), and requires each to be in FLOOR_TABLE
// or in UNIVERSAL. A feature in neither fails the test and names the stylesheet and the feature: a new property, selector part or at-rule feature forces a decision here.
//
// REFUSED, not guessed: what the collector cannot classify (a nested rule, an at-rule other than @media and @keyframes, a media query
// beyond `[type] and (name) and (name: value)`) fails by `refusedSyntax`, so the stylesheets stay flat.
//
// Not collected: the VALUE keywords of a property (`overflow-wrap: anywhere` is a table row because it is newer than its property, and is
// recognised as that exact `property: value` pair; a new keyword of a known property is not found), units, and selectors beyond their
// pseudo parts, attribute selectors and combinators.
//
// Versions are the first STABLE desktop release with the feature, unprefixed, behind no flag; `null` means no stable release has it.
// Mobile browsers are out of scope.
// `source` is `unverified` until a row is checked against the published compatibility data, then `verified: <date>`.

import { parseCss, parseMedia, stripCss } from './css.ts';

export const BROWSERS = ['chrome', 'edge', 'firefox', 'safari'] as const;
export type Browser = (typeof BROWSERS)[number];
export type Versions = Readonly<Record<Browser, number | null>>;

export interface FloorRow extends Versions {
  /** A property (`accent-color`), a `property: value` pair, a function (`calc()`), a pseudo (`:is()`), an at-rule (`@keyframes`), or `@media (feature)`. */
  readonly feature: string;
  /**
   * `required`: the component breaks or misrenders without it, so its versions set the floor.
   * `enhancement`: the control stays usable and legible without it; `note` says what the fallback is.
   */
  readonly role: 'required' | 'enhancement';
  /** required: what breaks where the feature is missing. enhancement: the fallback. */
  readonly note: string;
  readonly source: 'unverified' | `verified: ${string}`;
}

const row = (feature: string, chrome: number | null, edge: number | null, firefox: number | null, safari: number | null, role: FloorRow['role'], source: FloorRow['source'], note: string): FloorRow => ({
  feature,
  chrome,
  edge,
  firefox,
  safari,
  role,
  source,
  note,
});

/** Every row is used by a shipped stylesheet (the test fails on a row nothing uses). */
export const FLOOR_TABLE: readonly FloorRow[] = [
  row('inset-inline-start', 87, 87, 63, 14.1, 'required', 'verified: 2026-11-29', 'the Switch thumb is not offset from the inline start: the checked state is not shown'),
  row('inset-block-start', 87, 87, 63, 14.1, 'required', 'verified: 2026-11-29', 'the Switch input is not placed over the track (same release as inset-inline-start)'),
  row('margin-inline-start', 69, 69, 41, 12.1, 'required', 'verified: 2026-11-29', 'a control loses its inline-start spacing'),
  row('padding-block', 87, 87, 66, 14.1, 'required', 'verified: 2026-11-29', 'a control loses its block padding'),
  row('padding-inline', 87, 87, 66, 14.1, 'required', 'verified: 2026-11-29', 'a control loses its inline padding'),
  row(':focus-visible', 86, 86, 85, 15.4, 'required', 'verified: 2026-11-29', 'the whole rule is dropped: a keyboard user sees no focus indicator'),
  row(':is()', 88, 88, 78, 14, 'required', 'verified: 2026-11-29', 'the whole rule is dropped: an unsized svg or image in an icon slot is 300 by 150 and sets the size of the button'),
  row('accent-color', 93, 93, 92, 26.2, 'enhancement', 'verified: 2026-11-29', "the checkbox is drawn in the platform's default accent colour (Safari 15.4 to 26.1 support it partially: no minimum contrast)"),
  row('gap', 84, 84, 63, 14.1, 'enhancement', 'verified: 2026-11-29', 'flex items (icon and label, control and label) touch: spacing is lost, nothing overlaps'),
  row('overflow-wrap: anywhere', 80, 80, 65, 15.4, 'enhancement', 'verified: 2026-11-29', 'the declaration is dropped: an unbroken long word overflows its box instead of wrapping'),
  row('text-decoration-thickness', 89, 89, 70, 12.1, 'enhancement', 'verified: 2026-11-30', 'the declaration is dropped: the underline of a link keeps the browser\'s own thickness (it is still drawn, so the link is still told from the text without colour), and hover does not thicken it'),
  row('@media (forced-colors)', 89, 79, 89, 16, 'enhancement', 'verified: 2026-11-29', 'the rule only matters in forced-colours mode (the Switch thumb border); without the query that mode is not detected. Safari parses the query from 16 but `active` never matches there'),
  row('forced-color-adjust', 89, 79, 113, null, 'enhancement', 'verified: 2026-12-04', 'only matters in forced-colours mode (Progress fill parts), and is belt-and-braces there: with it removed, Chromium and Firefox still gave 21:1, because forcing keeps the system-colour (CanvasText) background of the fill, which is what survives forcing. Real Firefox 89 to 112 was not run. Safari has no stable release with it, and `active` never matches there. Source: MDN browser-compat-data 8.1.12'),
  row('::-webkit-progress-bar', 25, 79, null, 7, 'enhancement', 'verified: 2026-12-04', 'the rule is dropped in Firefox, which paints its own track from the host background (the Progress fill uses ::-moz-progress-bar there). Source: MDN browser-compat-data 8.1.12'),
  row('::-webkit-progress-value', 25, 79, null, 7, 'enhancement', 'verified: 2026-12-04', 'the rule is dropped in Firefox, which paints the fill with ::-moz-progress-bar (a paired row). Source: MDN browser-compat-data 8.1.12'),
  row('::-moz-progress-bar', null, null, 6, null, 'enhancement', 'verified: 2026-12-04', 'the rule is dropped in Chromium and Safari, which paint the fill with ::-webkit-progress-value (a paired row). Source: MDN browser-compat-data 8.1.12'),
];

/** Features this package REFUSES by rule (test/css.ts: `:dir()` follows the language, an x-axis `translate` does not mirror), kept with their versions so they are not re-entered by guess. The test checks no stylesheet uses them. */
export const REFUSED_TABLE: readonly FloorRow[] = [
  row(':dir()', 120, 120, 49, 16.4, 'required', 'verified: 2026-11-29', 'refused by directionFindings'),
  row('nesting (&)', 112, 112, 117, 16.5, 'required', 'unverified', 'refused by refusedSyntax: the stylesheets are flat, nested rules are not understood by an older browser (the whole rule is dropped)'),
  row('translate', 104, 104, 72, 14.1, 'required', 'verified: 2026-11-29', 'the individual property, refused by directionFindings when its x value is not zero'),
];

export interface UniversalRow {
  readonly feature: string;
  readonly chrome: number;
  readonly edge: number;
  readonly firefox: number;
  readonly safari: number;
}
const u = (feature: string, chrome: number, firefox: number, safari: number): UniversalRow => ({ feature, chrome, edge: Math.max(79, chrome), firefox, safari });

/**
 * The universal features: ones no floor can be set by. The rule for membership: the feature shipped, in every one of the four browsers,
 * at or before the COMPUTED floor of that browser (so adding it to the table as `required` could not raise any floor). The test checks
 * exactly that against the versions written here, and that none of these is also a table row. Edge is Chromium-based from 79, so its
 * column is the larger of 79 and Chrome's. All of these are `unverified`.
 */
export const UNIVERSAL: readonly UniversalRow[] = [
  // properties
  u('appearance', 84, 80, 15.4), u('align-items', 29, 20, 9), u('animation', 43, 16, 9), u('background-color', 1, 1, 1), u('block-size', 57, 41, 12.1),
  u('border-block-start', 69, 41, 12.1), u('margin-block', 87, 66, 14.1), u('margin-inline', 87, 66, 14.1),
  u('border', 1, 1, 1), u('border-color', 1, 1, 1), u('border-inline-end-color', 69, 41, 12.1), u('border-inline-start-style', 69, 41, 12.1),
  u('border-inline-start-width', 69, 41, 12.1), u('border-radius', 4, 4, 5), u('border-style', 1, 1, 1), u('border-width', 1, 1, 1),
  u('box-shadow', 10, 4, 5.1), u('box-sizing', 10, 29, 5.1), u('color', 1, 1, 1), u('cursor', 1, 1, 1), u('display', 1, 1, 1),
  u('flex', 29, 20, 9), u('flex-direction', 29, 20, 9), u('font-family', 1, 1, 1), u('font-size', 1, 1, 1), u('font-weight', 1, 1, 1),
  u('inline-size', 57, 41, 12.1), u('justify-content', 29, 20, 9), u('line-height', 1, 1, 1), u('margin', 1, 1, 1),
  u('max-inline-size', 57, 41, 12.1), u('min-block-size', 57, 41, 12.1), u('min-inline-size', 57, 41, 12.1), u('object-fit', 32, 36, 10),
  u('opacity', 1, 1, 1), u('outline', 1, 1.5, 1.2), u('outline-offset', 4, 15, 5), u('overflow-wrap', 23, 49, 7), u('padding', 1, 1, 1),
  u('position', 1, 1, 1), u('text-align', 1, 1, 1), u('transform', 36, 16, 9), u('transition', 26, 16, 9), u('visibility', 1, 1, 1),
  u('resize', 1, 4, 3),
  u('margin-inline-end', 69, 41, 12.1), u('text-decoration', 1, 1, 1), u('overflow', 1, 1, 1), u('clip', 1, 1, 1), u('white-space', 1, 1, 1), u('vertical-align', 1, 1, 1),
  u('flex-wrap', 29, 28, 9), u('align-self', 29, 20, 9),
  // batch 3 (AppBar, DataTable, Tabs, Menu): versions read from MDN browser-compat-data 8.1.12 (the release Progress's rows cite), first unprefixed stable release; every one is below the computed floor in all four browsers
  u('border-block-end', 69, 41, 12.1), u('border-inline-end', 69, 41, 12.1), u(':focus', 1, 1, 1), u('z-index', 1, 1, 1), u('border-collapse', 1, 1, 1.1),
  u('font-variant-numeric', 52, 34, 9.1), u('clip-path', 55, 3.5, 9.1), u('inset()', 37, 54, 10.1),
  // values, pseudos, at-rules, syntax
  u('rect()', 1, 1, 1), u(':any-link', 65, 50, 9), u('calc()', 26, 16, 7), u('var()', 49, 31, 9.1), u('rotate()', 36, 16, 9), u('custom property', 49, 31, 9.1),
  u(':hover', 1, 1, 1), u(':active', 1, 1, 1), u(':checked', 1, 1, 3.1), u(':disabled', 1, 1, 3.1), u('::placeholder', 57, 51, 10.1),
  u('@keyframes', 43, 16, 9), u('@media', 21, 3.5, 4), u('@media (prefers-reduced-motion)', 74, 63, 10.1),
  u('attribute selector', 1, 1, 3), u('selector combinators', 1, 1, 1),
];

// ---- collecting
/** Every feature one stylesheet uses, as the keys of the table (see the head of this file for what is not collected). */
export function featuresOf(css: string, pairs: ReadonlySet<string> = new Set(FLOOR_TABLE.map((r) => r.feature).filter((f) => f.includes(': ')))): Set<string> {
  const out = new Set<string>();
  const { decls, preludes } = parseCss(stripCss(css));
  for (const d of decls) {
    out.add(d.prop.startsWith('--') ? 'custom property' : d.prop);
    const pair = `${d.prop}: ${d.value.replace(/\s+/g, ' ').trim()}`;
    if (pairs.has(pair)) out.add(pair);
    for (const m of d.value.matchAll(/([a-z][a-z0-9-]*)\(/gi)) out.add(`${(m[1] ?? '').toLowerCase()}()`);
    if (/\[[^\]]*\]/.test(d.selector)) out.add('attribute selector');
    const selector = d.selector.replace(/\[[^\]]*\]/g, '');
    for (const m of selector.matchAll(/(::?)([a-z-]+)(\()?/gi)) out.add(`${m[1] ?? ''}${(m[2] ?? '').toLowerCase()}${m[3] === undefined ? '' : '()'}`);
    if (/[+>~]/.test(selector)) out.add('selector combinators');
    if (selector.includes('&')) out.add('nesting (&)'); // a refused feature (REFUSED_TABLE): refusedSyntax names the rule that holds it
  }
  for (const p of preludes) {
    const at = /^@([a-z-]+)/i.exec(p.text)?.[1]?.toLowerCase();
    if (at === undefined) continue;
    out.add(`@${at}`);
    if (at === 'media') for (const m of p.text.matchAll(/\(\s*([a-z-]+)/gi)) out.add(`@media (${(m[1] ?? '').toLowerCase()})`);
  }
  return out;
}

const MAX_PRELUDE = 120;
/**
 * Syntax this collector cannot classify, REFUSED and not guessed (the stylesheets are flat by rule): a style rule or an at-rule inside a
 * style rule (nesting is newer than the floor and `featuresOf` would see it only by an `&`), an at-rule other than `@media` and
 * `@keyframes` (their conditions are not read), and a media prelude outside the grammar of `parseMedia`.
 */
export function refusedSyntax(sheet: string, css: string): string[] {
  const parsed = parseCss(stripCss(css));
  const out: string[] = [];
  for (const n of parsed.nested) out.push(`${sheet}:${n.line} ${n.parent}: \`${n.text.slice(0, MAX_PRELUDE)}\` is inside a style rule: nested rules are refused: the package's stylesheets are flat (nesting is newer than the browser floor)`);
  for (const p of parsed.preludes) {
    const at = /^@([a-z-]+)/i.exec(p.text)?.[1]?.toLowerCase();
    if (p.atRules.length > 0 && at !== undefined) out.push(`${sheet}:${p.line} \`${p.text.slice(0, MAX_PRELUDE)}\`: an at-rule inside an at-rule is refused: the package's stylesheets are flat (an enclosing condition would narrow the inner one)`);
    if (at === 'keyframes') continue;
    if (at !== 'media') {
      out.push(`${sheet}:${p.line} \`${p.text.slice(0, MAX_PRELUDE)}\`: the at-rule is refused: only @media (a listed grammar) and @keyframes are read, a condition of any other at-rule is not`);
      continue;
    }
    const m = parseMedia(p.text);
    if (!m.ok) out.push(`${sheet}:${p.line} \`${p.text.slice(0, MAX_PRELUDE)}\`: the media query is refused (${m.why}); allowed: an optional media type and \`and\`-joined (name) or (name: value) features`);
  }
  return out;
}

/** The features a stylesheet uses that are in neither list, and the syntax it uses that is refused, as messages naming the stylesheet. */
export function unlistedFeatures(sheet: string, css: string, table: readonly FloorRow[] = FLOOR_TABLE, universal: readonly UniversalRow[] = UNIVERSAL): string[] {
  const refused = refusedSyntax(sheet, css);
  const known = new Set([...table.map((r) => r.feature), ...universal.map((r) => r.feature)]);
  return [...refused, ...[...featuresOf(css)].filter((f) => !known.has(f)).sort().map((f) => `${sheet}: the CSS feature \`${f}\` is not in test/browser-floor.ts: add it to FLOOR_TABLE (with its role) or, if every browser at the floor has it, to UNIVERSAL`)];
}

// ---- computing
export interface Floor {
  readonly version: number | null;
  /** The features whose versions set it (several when they tie). */
  readonly setBy: readonly string[];
}

/** The per-browser maximum over the `required` rows whose feature some stylesheet uses. `null` when a used required row has no stable release. */
export function computeFloor(table: readonly FloorRow[], used: ReadonlySet<string>): Record<Browser, Floor> {
  const rows = table.filter((r) => r.role === 'required' && used.has(r.feature));
  const of = (b: Browser): Floor => {
    const none = rows.filter((r) => r[b] === null);
    if (none.length > 0) return { version: null, setBy: none.map((r) => r.feature) };
    const max = Math.max(0, ...rows.map((r) => r[b] ?? 0));
    return { version: max, setBy: rows.filter((r) => r[b] === max).map((r) => r.feature) };
  };
  return { chrome: of('chrome'), edge: of('edge'), firefox: of('firefox'), safari: of('safari') };
}

const NAMES: Readonly<Record<Browser, string>> = { chrome: 'Chrome', edge: 'Edge', firefox: 'Firefox', safari: 'Safari' };

/** The sentence the README must contain, word for word. */
export function floorSentence(floor: Record<Browser, Floor>): string {
  const parts = BROWSERS.map((b) => `${NAMES[b]} ${floor[b].version === null ? 'none' : String(floor[b].version)} (${floor[b].setBy.map((f) => `\`${f}\``).join(' and ')})`);
  return `Computed browser floor: ${parts.join(', ')}.`;
}

/**
 * A browser or engine name as a word. A vendor prefix (`-webkit-left`, `-moz-right`, `-ms-x`) is not a name (the `-` before it). `Edge` counts only
 * capitalised or in capitals: the lowercase word is the ordinary one (`the start edge`).
 */
const BROWSER_NAME = /(?<![\w-])(?:chrome|chromium|edge|firefox|safari|webkit|gecko|blink)\b/gi;

/** Shapes that are numbers and not versions: a date, a WCAG criterion, a px/rem/em/% quantity (a space before the unit is allowed). Blanked before a digit is looked for. */
const NOT_A_VERSION = /\b\d{4}-\d{2}-\d{2}\b|\bWCAG\s+\d+(?:\.\d+)*(?:,\s*\d+(?:\.\d+)+)*|(?<![\w.])\d+(?:\.\d+)?\s?(?:px|rem|em|%)(?![\w])/g;

/** A version claim is ANY digit (reported as the whole run it starts, `88`, `15.4`) or the word `none`: no word-boundary or range grammar to maintain. */
const VERSION_WORD = /[0-9]+(?:\.[0-9]+)*|\bnone\b/gi;

/**
 * A paragraph is a block of consecutive non-blank lines; a table (consecutive `|` lines) is one block because it has no blank line. A TOP-LEVEL
 * list item (a line starting `- `, `* ` or `1. ` at column 0) opens a block and owns everything indented under it, nested items included, even
 * across a blank line, until the next top-level item or unindented text after a blank line. An indented item with no top-level owner opens its
 * own block. Returns each block with the 1-based line of its first line; a block keeps its line breaks so a name's line can be computed.
 */
function paragraphs(text: string): { line: number; text: string }[] {
  const out: { line: number; text: string }[] = [];
  let cur: { line: number; text: string } | null = null;
  let owner: { line: number; text: string } | null = null;
  let blanks = 0;
  text.split('\n').forEach((l, i) => {
    if (l.trim() === '') { cur = null; blanks += 1; return; }
    const item = /^\s*(?:[-*]|\d+\.)\s/.exec(l);
    const body = item === null ? l : ' '.repeat(item[0].length) + l.slice(item[0].length);
    const indented = /^\s/.test(l);
    if (owner !== null && indented) { owner.text += `${'\n'.repeat(blanks + 1)}${body}`; cur = owner; }
    else if (cur === null || item !== null) {
      cur = { line: i + 1, text: body }; out.push(cur);
      owner = item !== null && !indented ? cur : null;
    } else cur.text += `\n${body}`;
    blanks = 0;
  });
  return out;
}

/**
 * Exactly ONE place in a README states a browser floor: the computed sentence occurs exactly once, and outside it no paragraph holds BOTH a
 * browser or engine name AND a version claim (any digit, or `none`), wherever they sit in the paragraph (a table cell, number first, a wrapped line).
 * Messages carry the line of the name and both matches.
 */
export function floorClaimFindings(readme: string, sentence: string): string[] {
  const out: string[] = [];
  const count = readme.split(sentence).length - 1;
  if (count !== 1) out.push(`the computed floor sentence occurs ${count} times, expected exactly once`);
  const rest = readme.replaceAll(sentence, (m) => ' '.repeat(m.length));
  for (const p of paragraphs(rest)) {
    const name = [...p.text.matchAll(BROWSER_NAME)].find((m) => m[0] !== 'edge');
    if (name === undefined) continue;
    const claim = p.text.replace(NOT_A_VERSION, (m) => ' '.repeat(m.length)).match(VERSION_WORD);
    if (claim === null) continue;
    const line = p.line + p.text.slice(0, name.index).split('\n').length - 1;
    out.push(`README.md:${line}: the paragraph names \`${name[0]}\` and holds \`${claim[0]}\`, a version claim outside the computed floor sentence: the floor is stated once (reword the paragraph if the digit is not a version: \`Edge\` at the start of a sentence, or an identifier with a digit, cannot be told from a browser)`);
  }
  return out;
}
