// provenance: candidate; ttl: 2027-06-30; subject: the guard policy is pinned: exactly two support specs may use the runner's own test, they carry no flow tag, an import of the runner package is found in every spelling (quote style, require, dynamic import, side-effect, re-export) except a type-only import, and a test is exempt only inside the pinned list with the support tag and no flow tag
import { readFileSync } from 'node:fs';
import { expect, test } from '@playwright/test';
import { E2E_DIR, findDirectRunnerImports, isExempt, RAW_RUNNER_SPECS } from './support/guard-policy.ts';

// The flow tag is spelled in pieces: this file must not carry one itself (it is checked for exactly that below).
const FLOW_PREFIX = ['@flow', ''].join(':');
const FLOW_F1 = `${FLOW_PREFIX}F1`;

test.describe('guard policy self-test', () => {
  test('the exemption list is exactly the two support specs', { tag: '@support' }, () => {
    // Written by hand, here, apart from the list: widening the list means changing both on purpose.
    expect([...RAW_RUNNER_SPECS].sort()).toEqual(['guard-policy.spec.ts', 'overflow.spec.ts']);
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
});
