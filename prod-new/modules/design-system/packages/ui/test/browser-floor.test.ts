// provenance: candidate; ttl: 2027-06-30; subject: the browser floor the README states is COMPUTED from the CSS features the shipped stylesheets use (a feature in no list fails, naming the stylesheet), and the README sentence equals the computed one
// @vitest-environment node
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { BROWSERS, FLOOR_TABLE, REFUSED_TABLE, UNIVERSAL, computeFloor, featuresOf, floorClaimFindings, floorSentence, refusedSyntax, unlistedFeatures } from './browser-floor.ts';
import type { FloorRow } from './browser-floor.ts';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const src = join(root, 'src');
const walk = (dir: string): string[] => readdirSync(dir, { withFileTypes: true }).flatMap((d) => (d.isDirectory() ? walk(join(dir, d.name)) : [join(dir, d.name)]));
const files = walk(src);
const sheets = files.filter((f) => f.endsWith('.css')).sort().map((f) => ({ name: relative(root, f), css: readFileSync(f, 'utf8') }));
const readme = readFileSync(join(root, 'README.md'), 'utf8');
const used = new Set(sheets.flatMap((s) => [...featuresOf(s.css)]));

describe('the features the stylesheets use are all accounted for', () => {
  it('there are stylesheets to walk (every component has one)', () => {
    expect(sheets.length).toBeGreaterThanOrEqual(8);
  });

  it('every property, value function, pseudo, at-rule and media feature of every stylesheet is in the table or in the universal list', () => {
    expect(sheets.flatMap((s) => unlistedFeatures(s.name, s.css))).toEqual([]);
  });

  it('a feature in no list is a finding that names the stylesheet and the feature (so a new feature forces a decision)', () => {
    const css = '.ds-x { container-type: inline-size; width: clamp(1rem, 2vw, 3rem); }\n.ds-x:has(a) { color: color-mix(in srgb, red, blue); }\n@container (min-width: 10px) { .ds-x { color: red; } }\n@media (min-width: 5px) { .ds-x { color: red; } }';
    const out = unlistedFeatures('Ghost.css', css);
    for (const feature of ['container-type', 'width', 'clamp()', ':has()', 'color-mix()', '@container', '@media (min-width)']) expect(out.join('\n'), feature).toContain(`Ghost.css: the CSS feature \`${feature}\``);
    expect(unlistedFeatures('Ghost.css', '.ds-x { display: flex; gap: var(--ds-space-inline-sm); }')).toEqual([]);
  });

  it('the collector reads what a sheet uses: properties, custom properties, functions, pseudos, at-rules, media features, the pinned property: value pair', () => {
    const css = '.a:focus-visible::placeholder, .a:is(.b) { --_x: 1; inset-inline-start: calc(var(--_x) * 2); overflow-wrap: anywhere; }\n@keyframes k { to { transform: rotate(1turn); } }\n@media (forced-colors: active) and (prefers-reduced-motion: reduce) { .a[x] { color: red; } }';
    expect([...featuresOf(css)].sort()).toEqual(
      ['::placeholder', ':focus-visible', ':is()', '@keyframes', '@media', '@media (forced-colors)', '@media (prefers-reduced-motion)', 'attribute selector', 'calc()', 'color', 'custom property', 'inset-inline-start', 'overflow-wrap', 'overflow-wrap: anywhere', 'rotate()', 'transform', 'var()'].sort(),
    );
    expect(featuresOf('.a { overflow-wrap: break-word; }').has('overflow-wrap: anywhere')).toBe(false);
  });

  it('the package imports no stylesheet from outside itself (the theme is the consumer\'s: the components name its tokens with var() and import none of its CSS), so there is no theme stylesheet to walk', () => {
    const outside: string[] = [];
    for (const f of files.filter((x) => /\.(ts|tsx)$/.test(x))) {
      for (const m of readFileSync(f, 'utf8').matchAll(/(?:import|from)\s*(?:[^'"\n]*?\s)?['"]([^'"]+\.css)['"]/g)) {
        const target = join(dirname(f), m[1] ?? '');
        if (!target.startsWith(src)) outside.push(`${relative(root, f)}: ${m[1] ?? ''}`);
      }
    }
    expect(outside).toEqual([]);
  });
});

describe('the tables', () => {
  const rowsOf = (table: readonly FloorRow[]) => table.map((r) => r.feature);

  it('every table row is used by a shipped stylesheet (no padding), and none of the refused features is', () => {
    expect(FLOOR_TABLE.filter((r) => !used.has(r.feature)).map((r) => r.feature)).toEqual([]);
    expect(REFUSED_TABLE.filter((r) => used.has(r.feature)).map((r) => r.feature)).toEqual([]);
  });

  it('no feature is listed twice, in the table, the refused table or the universal list', () => {
    const all = [...rowsOf(FLOOR_TABLE), ...rowsOf(REFUSED_TABLE), ...UNIVERSAL.map((r) => r.feature)];
    expect(all.filter((f, i) => all.indexOf(f) !== i)).toEqual([]);
  });

  it('every row names its role, a note (what breaks for required, the fallback for an enhancement) and a source that is `unverified` or a dated verification', () => {
    for (const r of [...FLOOR_TABLE, ...REFUSED_TABLE]) {
      expect(['required', 'enhancement'], r.feature).toContain(r.role);
      expect(r.note.trim().length, `${r.feature}: note`).toBeGreaterThan(10);
      expect(r.source, r.feature).toMatch(/^(unverified|verified: \d{4}-\d{2}-\d{2})$/);
      for (const b of BROWSERS) expect(r[b] === null || (typeof r[b] === 'number' && (r[b] ?? 0) > 0), `${r.feature} ${b}`).toBe(true);
    }
  });

  it('the universal rule holds: every universal feature shipped, in each browser, at or before the computed floor of that browser', () => {
    const floor = computeFloor(FLOOR_TABLE, used);
    const late: string[] = [];
    for (const r of UNIVERSAL) for (const b of BROWSERS) if (floor[b].version !== null && r[b] > floor[b].version) late.push(`${r.feature} (${b} ${String(r[b])} > floor ${String(floor[b].version)}): it belongs in FLOOR_TABLE`);
    expect(late).toEqual([]);
  });
});

describe('the floor is computed, and the README states the computed numbers', () => {
  const floor = computeFloor(FLOOR_TABLE, used);

  it('is the per-browser maximum over the required rows, and each number names the feature that sets it', () => {
    for (const b of BROWSERS) {
      const required = FLOOR_TABLE.filter((r) => r.role === 'required' && used.has(r.feature));
      const max = Math.max(...required.map((r) => r[b] ?? 0));
      expect(floor[b].version, b).toBe(max);
      expect(floor[b].setBy.length, `${b}: some feature sets it`).toBeGreaterThan(0);
      for (const f of floor[b].setBy) expect(required.find((r) => r.feature === f)?.[b], `${b} ${f}`).toBe(max);
    }
  });

  it('an enhancement row never moves the floor, and a required row downgraded to an enhancement does (the computation reads the role)', () => {
    const newest = FLOOR_TABLE.filter((r) => r.role === 'enhancement').map((r) => r.chrome ?? 0);
    expect(Math.max(...newest)).toBeGreaterThan(floor.chrome.version ?? 0); // accent-color (93) is newer than the floor and still does not set it
    const downgraded = FLOOR_TABLE.map((r) => (r.feature === ':is()' ? { ...r, role: 'enhancement' as const } : r));
    expect(computeFloor(downgraded, used).chrome.version).not.toBe(floor.chrome.version);
    const upgraded = FLOOR_TABLE.map((r) => (r.feature === 'accent-color' ? { ...r, role: 'required' as const } : r));
    expect(computeFloor(upgraded, used).chrome.version).toBe(93);
  });

  it('a required feature no stable release has gives no floor for that browser (and says so)', () => {
    // the null is made here: no shipped row has one (the forced-colours query gained a Safari version when the table was checked against the published data)
    const table = FLOOR_TABLE.map((r) => (r.feature === '@media (forced-colors)' ? { ...r, role: 'required' as const, safari: null } : r));
    const out = computeFloor(table, used);
    expect(out.safari.version).toBeNull();
    expect(floorSentence(out)).toContain('Safari none (`@media (forced-colors)`)');
  });

  it('the README contains the computed sentence, word for word', () => {
    expect(readme, `the README must contain exactly:\n${floorSentence(floor)}`).toContain(floorSentence(floor));
  });

  it('the README states a floor exactly once: the computed sentence occurs once and no other text names a browser next to a number', () => {
    expect(floorClaimFindings(readme, floorSentence(floor))).toEqual([]);
  });

  it('a second, contradicting floor sentence (or a second copy of the computed one, or none) is a finding', () => {
    const sentence = floorSentence(floor);
    expect(floorClaimFindings(`# R\n\n${sentence}\n`, sentence)).toEqual([]);
    expect(floorClaimFindings(`${sentence}\nThe floor is Chrome 60 and Safari 12.\n`, sentence).join('\n')).toContain('README.md:2:');
    expect(floorClaimFindings(`${sentence}\nWorks from Firefox\n78.\n`, sentence)).toHaveLength(1);
    expect(floorClaimFindings(`${sentence}\n${sentence}\n`, sentence).join('\n')).toContain('occurs 2 times');
    expect(floorClaimFindings('nothing here', sentence).join('\n')).toContain('occurs 0 times');
    expect(floorClaimFindings(`${sentence}\nChrome, Edge, Firefox and Safari are the browsers.\n`, sentence)).toEqual([]);
    const claim = (text: string): string => floorClaimFindings(`${sentence}\n\n${text}\n`, sentence).join('\n');
    // the finding names the line of the browser and both matches
    expect(claim('| Feature | Note |\n| ------- | ---- |\n| Chrome              | 88      |')).toContain('README.md:5: the paragraph names `Chrome` and holds `88`');
    expect(claim('Requires version 88 of Chrome')).toContain('names `Chrome` and holds `88`');
    expect(claim('Chromium 88+')).toContain('names `Chromium` and holds `88`');
    expect(claim('Chrome, from release 88 on')).toContain('names `Chrome` and holds `88`');
    expect(claim('Firefox none')).toContain('names `Firefox` and holds `none`');
    expect(claim('- WebKit has it\n  since 15.4')).toContain('names `WebKit` and holds `15.4`');
    expect(claim('Gecko and Blink, 2 of them')).toContain('holds `2`');
    expect(claim('Chrome (Edge)\nships it')).toBe('');
    // a list item is its own block: a number in the NEXT item is not this item's claim
    expect(claim('- Chrome is a browser\n- 88 rows')).toBe('');
    // a vendor prefix is not a browser name, and the lowercase word `edge` is the ordinary one; capitalised `Edge` is the browser
    expect(claim('`text-align: -webkit-left` and `-moz-right`, 3 values')).toBe('');
    expect(claim('the start edge is dashed, 2 of 4 tones')).toBe('');
    expect(claim('Edge 2 ships it')).toContain('names `Edge` and holds `2`');
    // numbers that are not versions: a date, a WCAG criterion, a px/rem/em/% quantity (and digits inside an identifier)
    expect(claim('Chrome data verified 2026-11-29')).toBe('');
    expect(claim('Safari and WCAG 2.2, 1.4.1 hold')).toBe('');
    expect(claim('Firefox draws 4px, 0.5rem and 100% wide')).toBe('');
    expect(claim('Firefox draws the focus ring 2 px outside.')).toBe('');
    // ANY other digit counts, an identifier's too (reword the paragraph); and capitalised `Edge` at a sentence start is the browser
    expect(claim('Firefox draws it in `ds-space-2`')).toContain('names `Firefox` and holds `2`');
    expect(claim('Firefox sets h1')).toContain('holds `1`');
    expect(claim('Edge cases: a label of 0 renders.')).toContain('README.md:3: the paragraph names `Edge` and holds `0`, a version claim outside the computed floor sentence: the floor is stated once (reword the paragraph if the digit is not a version: `Edge` at the start of a sentence, or an identifier with a digit, cannot be told from a browser)');
    // a version is any digit: a letter or a dash beside it does not hide it
    expect(claim('Requires Chrome v88 or later.')).toContain('README.md:3: the paragraph names `Chrome` and holds `88`');
    expect(claim('Requires Chrome M88 or later.')).toContain('README.md:3: the paragraph names `Chrome` and holds `88`');
    expect(claim('Tested on Chrome 88-120.')).toContain('README.md:3: the paragraph names `Chrome` and holds `88`');
    // a top-level list item owns its nested items, with or without a blank line between them
    expect(claim('- Chrome\n  - 88 or later\n- Safari\n  - 15.4 or later')).toContain('README.md:3: the paragraph names `Chrome` and holds `88`');
    expect(claim('- Safari\n\n  - 15.4 or later')).toContain('README.md:3: the paragraph names `Safari` and holds `15.4`');
    expect(claim('- Chrome is a browser\n\n  - ok\n- 88 rows')).toBe('');
    expect(claim('Chrome and 4px and 15.4')).toContain('holds `15.4`');
  });

  it('the README names no logical corner radius (no stylesheet uses one) and says where the table is', () => {
    expect(readme).not.toContain('logical corner radii');
    expect(readme).toContain('`test/browser-floor.ts`');
    expect([...used].filter((f) => /^border-(start|end)-(start|end)-radius$/.test(f))).toEqual([]);
  });
});

describe('what the collector cannot classify is refused, not guessed', () => {
  const NESTING = "nested rules are refused: the package's stylesheets are flat (nesting is newer than the browser floor)";
  const button = readFileSync(join(src, 'components', 'Button', 'Button.css'), 'utf8');

  it('today\'s stylesheets use no nesting, no refused at-rule and no media syntax beyond the grammar', () => {
    expect(sheets.flatMap((s) => refusedSyntax(s.name, s.css))).toEqual([]);
  });

  it('a style rule inside a style rule is refused, naming the sheet, the selector and the rule (appended to the real Button.css)', () => {
    const out = unlistedFeatures('Button.css', `${button}\n.ds-button { .ds-button__label { padding-inline: var(--ds-space-inline-sm); } }`);
    expect(out.join('\n')).toContain('Button.css');
    expect(out.join('\n')).toContain('.ds-button');
    expect(out.join('\n')).toContain(NESTING);
  });

  it('an at-rule inside a style rule is refused', () => {
    const out = unlistedFeatures('Button.css', `${button}\n.ds-button { @media (forced-colors: active) { border-color: var(--ds-color-border-default); } }`);
    expect(out.join('\n')).toContain(NESTING);
  });

  it('nesting with an & is refused, and the feature is a refused row, never a table row', () => {
    const css = '.a { &:hover { color: var(--ds-color-text-primary); } }';
    expect(refusedSyntax('A.css', css).join('\n')).toContain(NESTING);
    expect(featuresOf(css).has('nesting (&)')).toBe(true);
    expect(REFUSED_TABLE.map((r) => r.feature)).toContain('nesting (&)');
    expect(FLOOR_TABLE.map((r) => r.feature)).not.toContain('nesting (&)');
  });

  it('an at-rule at the top level that contains style rules is NOT nesting', () => {
    const css = '@media (forced-colors: active) { .a { border-color: var(--ds-color-border-default); } .b { color: var(--ds-color-text-primary); } }\n@keyframes k { to { transform: rotate(1turn); } }';
    expect(refusedSyntax('A.css', css)).toEqual([]);
  });

  it.each([
    ['or', '@media (prefers-reduced-motion: reduce) or (forced-colors: active) { .a { animation: none; } }'],
    ['not', '@media not (forced-colors: active) { .a { color: var(--ds-color-text-primary); } }'],
    ['only', '@media only screen and (forced-colors: active) { .a { color: var(--ds-color-text-primary); } }'],
    ['a comma list', '@media (forced-colors: active), (prefers-reduced-motion: reduce) { .a { color: var(--ds-color-text-primary); } }'],
    ['a range', '@media (0 < width) { .a { color: var(--ds-color-text-primary); } }'],
    ['a range with >=', '@media (width >= 40em) { .a { color: var(--ds-color-text-primary); } }'],
    ['nested parentheses', '@media ((forced-colors: active)) { .a { color: var(--ds-color-text-primary); } }'],
    ['a function in a value', '@media (min-width: calc(1px)) { .a { color: var(--ds-color-text-primary); } }'],
    ['a type that is not listed', '@media tv and (forced-colors: active) { .a { color: var(--ds-color-text-primary); } }'],
    ['two features with no and', '@media (forced-colors: active) (prefers-reduced-motion: reduce) { .a { color: var(--ds-color-text-primary); } }'],
  ])('a media prelude with %s is refused, and the message quotes the prelude', (_name, css) => {
    const out = refusedSyntax('A.css', css);
    expect(out).toHaveLength(1);
    expect(out[0]).toContain('the media query is refused');
    expect(out[0]).toContain(css.slice(0, css.indexOf(' {')));
  });

  it('the media shapes that are allowed: (name), (name: value), a type, and and-joined features', () => {
    for (const q of ['(forced-colors)', '(forced-colors: active)', 'screen and (forced-colors: active)', '(forced-colors: active) and (prefers-reduced-motion: reduce)', 'all']) {
      expect(refusedSyntax('A.css', `@media ${q} { .a { color: var(--ds-color-text-primary); } }`), q).toEqual([]);
    }
    expect(refusedSyntax('A.css', '@media { .a { color: red; } }')).toHaveLength(1);
  });

  it('an unknown media feature name that is in the right shape is still found by the table (not refused, not accepted)', () => {
    expect(unlistedFeatures('A.css', '@media (min-width: 5px) { .a { color: var(--ds-color-text-primary); } }').join('\n')).toContain('@media (min-width)');
  });

  it('an at-rule other than @media and @keyframes is refused outright (@supports, @layer, @container, @import), quoting it', () => {
    for (const css of ['@supports (display: grid) { .a { color: var(--ds-color-text-primary); } }', '@layer base { .a { color: var(--ds-color-text-primary); } }', '@import "x.css";']) {
      const out = refusedSyntax('A.css', css);
      expect(out, css).toHaveLength(1);
      expect(out[0]).toContain('the at-rule is refused');
      expect(out[0]).toContain(css.split(' ')[0] ?? '');
    }
  });
});

describe('at-rules and enclosures the collector refuses, one case each', () => {
  const body = '{ .a { color: var(--ds-color-text-primary); } }';
  it.each([
    ['@layer', `@layer base ${body}`],
    ['@container', `@container (min-width: 10em) ${body}`],
    ['@supports', `@supports (display: grid) ${body}`],
    ['@import', '@import "x.css";'],
    ['@font-face', '@font-face { font-family: x; src: local(x); }'],
    ['@property', "@property --x { syntax: '<length>'; inherits: false; initial-value: 0px; }"],
    ['@scope', `@scope (.b) ${body}`],
    ['@starting-style', `@starting-style ${body}`],
    ['@namespace', '@namespace svg url(http://www.w3.org/2000/svg);'],
    ['@page', '@page { margin: 0; }'],
  ])('%s is refused as an at-rule, quoting it', (name, css) => {
    const out = refusedSyntax('A.css', css);
    expect(out, name).toHaveLength(1);
    expect(out[0]).toContain('the at-rule is refused');
    expect(out[0]).toContain(name);
  });

  it('an @media inside an @media (or inside any at-rule) is refused: the stylesheets are flat', () => {
    const inner = '@media (prefers-reduced-motion: reduce) { .a { animation: none; } }';
    for (const css of [`@media (min-width: 9999em) { ${inner} }`, `@media (forced-colors: active) { ${inner} }`]) {
      const out = refusedSyntax('A.css', css);
      expect(out, css).toHaveLength(1);
      expect(out[0]).toContain('an at-rule inside an at-rule is refused');
    }
  });
});
