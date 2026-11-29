// provenance: candidate; ttl: 2027-06-30; subject: the guard policy is pinned: exactly three support specs may use the runner's own test, they carry no flow tag, an import of the runner package is found in every spelling (quote style, require, dynamic import, side-effect, re-export) except a type-only import, and a test is exempt only inside the pinned list with the support tag and no flow tag, the labels a flow spec passes to settled are listed (a label that is not a plain string literal is refused), and an exception naming a state, width or scheme that does not exist is reported
import { readFileSync } from 'node:fs';
import { expect, test } from '@playwright/test';
import { validateExceptions } from './support/a11y-policy.ts';
import type { Exception } from './support/a11y-policy.ts';
import { E2E_DIR, findDirectRunnerImports, findDirectScanImports, findSettledLabels, isExempt, RAW_RUNNER_SPECS } from './support/guard-policy.ts';

// The flow tag is spelled in pieces: this file must not carry one itself (it is checked for exactly that below).
const FLOW_PREFIX = ['@flow', ''].join(':');
const FLOW_F1 = `${FLOW_PREFIX}F1`;

test.describe('guard policy self-test', () => {
  test('the exemption list is exactly the three support specs', { tag: '@support' }, () => {
    // Written by hand, here, apart from the list: widening the list means changing both on purpose.
    expect([...RAW_RUNNER_SPECS].sort()).toEqual(['a11y.spec.ts', 'guard-policy.spec.ts', 'overflow.spec.ts']);
    for (const file of RAW_RUNNER_SPECS) {
      const text = readFileSync(`${E2E_DIR}${file}`, 'utf8');
      expect(text, `${file} must carry no flow tag`).not.toContain(FLOW_PREFIX);
      expect(text, `${file} must tag its tests as support`).toContain("tag: '@support'");
    }
  });

  test('an exemption needs the pinned file, the support tag and no flow tag', { tag: '@support' }, () => {
    expect(isExempt('overflow.spec.ts', ['@support'])).toBe(true);
    expect(isExempt('account-summary.spec.ts', ['@support'])).toBe(false);
    expect(isExempt('sub/overflow.spec.ts', ['@support'])).toBe(false);
    expect(isExempt('overflow.spec.ts', [FLOW_F1])).toBe(false);
    expect(isExempt('overflow.spec.ts', ['@support', FLOW_F1])).toBe(false);
    expect(isExempt('overflow.spec.ts', [])).toBe(false);
  });

  test('the scanner finds a direct runner import in every spelling and skips a type-only one', { tag: '@support' }, () => {
    const direct = [
      `import { test } from '@playwright/test';`,
      `import { test as raw } from "@playwright/test";`,
      `import {\n  test,\n  expect,\n} from \`@playwright/test\`;`,
      `import * as pw from "@playwright/test"`,
      `import '@playwright/test';`,
      `const { test } = require('@playwright/test');`,
      `const pw = await import("@playwright/test");`,
      `export { test } from '@playwright/test';`,
      `import { chromium } from 'playwright';`,
      `import { test } from 'playwright-core';`,
      `import { test } from '@playwright/test/internal';`,
      `import { type Page } from '@playwright/test';`,
    ];
    for (const src of direct) expect(findDirectRunnerImports(src), src).toHaveLength(1);
    const clean = [
      `import type { Page } from '@playwright/test';`,
      `import type {\n  Page,\n} from "@playwright/test";`,
      `import { test } from './support/fixtures.ts';`,
      `// import { test } from '@playwright/test';`,
      `/*\nimport { test } from '@playwright/test';\n*/`,
      `const s = 'a mention of @playwright/test in prose';`,
    ];
    for (const src of clean) expect(findDirectRunnerImports(src), src).toEqual([]);
    // No semicolons: an `import type` of something else must not swallow the next line's direct import (a lazy pattern did).
    const twoLine = `import type { Step } from './support/protocol.ts'\nimport { test } from '@playwright/test'`;
    expect(findDirectRunnerImports(twoLine)).toEqual([{ line: 2, text: "import { test } from '@playwright/test'" }]);
    expect(findDirectRunnerImports(`import type { Step } from './support/protocol.ts'\nimport type { Page } from '@playwright/test'\nimport type * as T from "@playwright/test"\nimport type Def from '@playwright/test'`)).toEqual([]);
    const second = findDirectRunnerImports(`import type { Page } from '@playwright/test';\n\nimport { test } from "@playwright/test";`);
    expect(second).toEqual([{ line: 3, text: 'import { test } from "@playwright/test";' }]);
  });

  test('the scanner finds a direct take of the accessibility scan library in every spelling, in any spec', { tag: '@support' }, () => {
    // The package names are spelled in pieces: this file is scanned by the same rule (no spec is exempt from it).
    const PW = ['@axe-core', 'playwright'].join('/');
    const CORE = ['axe', 'core'].join('-');
    const OTHER = ['axe', 'playwright'].join('-');
    const direct = [
      `import AxeBuilder from '${PW}';`,
      `import { AxeBuilder } from "${PW}"`,
      `import type { AxeResults } from '${PW}';`,
      `import axe from '${CORE}';`,
      `import '${PW}';`,
      `const A = require('${PW}');`,
      `const A = await import("${CORE}");`,
      `export { default } from '${PW}';`,
      `import AxeBuilder from '${OTHER}';`,
    ];
    for (const src of direct) expect(findDirectScanImports(src), src).toHaveLength(1);
    const clean = [`import { assertAccessible } from './support/a11y.ts';`, `// import AxeBuilder from '${PW}';`, `const s = 'prose about ${CORE} and ${PW}';`];
    for (const src of clean) expect(findDirectScanImports(src), src).toEqual([]);
    expect(findDirectScanImports(`import { test } from './support/fixtures.ts';\nimport AxeBuilder from '${PW}';`)).toEqual([{ line: 2, text: `import AxeBuilder from '${PW}';` }]);
  });

  test('the labels a flow spec passes to settled are listed, and any other use of it is refused', { tag: '@support' }, () => {
    const src = `import { expect, settled, test } from './support/fixtures.ts';\n// settled(page, 'in-a-comment')\ntest('a', async ({ page }) => {\n  await settled(page, 'ready');\n  await settled(page, "offline"); // settled(page, 'x') is a comment\n  /* settled(page, 'y') */\n});`;
    expect(findSettledLabels(src)).toEqual({ labels: ['ready', 'offline'], computed: [] });
    const mention = `test('state changed after the last settled', async ({ page }) => {\n  await settled(page, 'ready');\n  const t = "settled(page, x)" + \`settled \${1}\`;\n});`;
    expect(findSettledLabels(mention), 'a word inside a title or a string is not a use').toEqual({ labels: ['ready'], computed: [] });
    const refused = [`await settled(page, label);`, 'await settled(page, `ready`);', `await settled(page, 'a' + 'b');`, `await settled(page);`, `const s = settled;`, `await settled(page, ...args);`, `await settled(p.page, \`x\${i}\`);`];
    for (const bad of refused) expect(findSettledLabels(`import { settled } from './support/fixtures.ts';\n${bad}`).computed, bad).toHaveLength(1);
    expect(findSettledLabels(`await settled(page, 'one');\nawait settled(page, label);\nawait settled(page, 'two');`)).toEqual({ labels: ['one', 'two'], computed: [{ line: 2, text: 'await settled(page, label);' }] });
  });

  test('an exception must name a state, width and scheme that exist', { tag: '@support' }, () => {
    const known = { labels: ['ready', 'offline'], widths: [360, 768], schemes: ['light', 'dark'] } as const;
    const ex = (o: Partial<Exception> = {}): Exception => ({ rule: 'color-contrast', kind: 'violation', reason: 'test', states: ['ready'], selector: '.a', nodes: 1, ...o });
    expect(validateExceptions([], known)).toEqual([]);
    expect(validateExceptions([ex(), ex({ states: ['ready', 'offline'], widths: [360, 768], schemes: ['dark'] })], known), 'known coordinates, and none of widths and schemes given: applies everywhere').toEqual([]);
    const unknownState = validateExceptions([ex(), ex({ states: ['ready', 'raedy'] })], known);
    expect(unknownState).toHaveLength(1);
    expect(unknownState[0]).toContain('exception #1 (color-contrast, violation, at .a)');
    expect(unknownState[0]).toContain('unknown state "raedy"');
    expect(unknownState[0], 'the valid values are named').toContain('"ready", "offline"');
    const unknownWidth = validateExceptions([ex({ widths: [999] })], known);
    expect(unknownWidth).toHaveLength(1);
    expect(unknownWidth[0]).toContain('unknown width 999');
    expect(unknownWidth[0]).toContain('valid widths: 360, 768');
    const unknownScheme = validateExceptions([ex({ schemes: ['sepia' as 'dark'] })], known);
    expect(unknownScheme).toHaveLength(1);
    expect(unknownScheme[0]).toContain('unknown scheme "sepia"');
    expect(unknownScheme[0]).toContain('valid schemes: "light", "dark"');
    expect(validateExceptions([ex({ states: [] })], known).join('\n'), 'an empty list could never apply').toContain('empty list');
    expect(validateExceptions([ex({ states: ['x'], widths: [1], schemes: ['sepia' as 'dark'] })], known), 'every unknown coordinate is reported').toHaveLength(3);
  });
});
