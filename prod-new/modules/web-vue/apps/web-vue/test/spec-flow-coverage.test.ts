// provenance: candidate; ttl: 2027-06-30; subject: the gate that crosses the spec's flows with e2e/flows.yaml and the tagged Playwright tests, both ways (spec-flow-coverage.ts)
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { afterAll, describe, expect, it } from 'vitest';
import { check, compareFlows, parseFlows } from '../e2e/support/spec-flow-coverage.ts';

const root = resolve(import.meta.dirname, '..');
const specText = readFileSync(join(root, 'acceptance/account-summary.yaml'), 'utf8');
const flowsText = readFileSync(join(root, 'e2e/flows.yaml'), 'utf8');
const e2eSpec = readFileSync(join(root, 'e2e/account-summary.spec.ts'), 'utf8');
const IDS = ['F1', 'F2', 'F3', 'F4', 'F5', 'F6'];
const PROJECTS = ['narrow', 'wide'];

/** A `playwright test --list --reporter=json` shaped list: one test per `@flow:` tag the real spec file carries, in every project. */
function listOf(source: string): string {
  const specs = [...source.matchAll(/tag: '@flow:([A-Za-z0-9_-]+)'/g)].map((m) => ({ title: `test ${m[1]}`, tags: [`flow:${m[1]}`], tests: PROJECTS.map((projectName) => ({ projectName })) }));
  return JSON.stringify({ config: { projects: PROJECTS.map((name) => ({ name })) }, errors: [], suites: [{ specs }] });
}

const dirs: string[] = [];
afterAll(() => dirs.forEach((d) => rmSync(d, { recursive: true, force: true })));
function run(o: { spec?: string; flows?: string; list?: string; probe?: string; node?: string } = {}): string[] {
  const d = mkdtempSync(join(tmpdir(), 'sfc-'));
  dirs.push(d);
  writeFileSync(join(d, 'spec.yaml'), o.spec ?? specText);
  writeFileSync(join(d, 'flows.yaml'), o.flows ?? flowsText);
  return check({ specPath: join(d, 'spec.yaml'), flowsPath: join(d, 'flows.yaml'), listJson: o.list ?? listOf(e2eSpec), ...(o.probe === undefined ? {} : { probe: o.probe }), ...(o.node === undefined ? {} : { node: o.node }) });
}
const once = (text: string, from: string, to: string): string => {
  expect(text.split(from).length - 1, `"${from}" occurs once`).toBe(1);
  return text.replace(from, to);
};

describe('the real files', () => {
  it('the spec and flows.yaml carry F1-F6, equal', () => {
    const s = parseFlows(specText, 'spec');
    const m = parseFlows(flowsText, 'flows');
    expect(s.problems).toEqual([]);
    expect(m.problems).toEqual([]);
    expect(s.flows.map((f) => f.id)).toEqual(IDS);
    expect(m.flows.map((f) => f.id)).toEqual(IDS);
    expect(compareFlows(s.flows, m.flows)).toEqual([]);
  });
  it('the gate is green over the real spec, flows.yaml and the real spec file tags', () => {
    expect(run()).toEqual([]);
  });
});

describe('each check goes RED', () => {
  it('(b) a flow dropped from the spec', () => {
    const cut = specText.replace(/ {2}- id: F6\n(?: {4}.*\n)+/, '');
    expect(cut).not.toBe(specText);
    expect(run({ spec: cut })).toEqual(['flow F6 is in flows.yaml and not in the spec']);
  });
  it('(a) a flow added to flows.yaml only is the same finding, and a flow only in the spec is the other', () => {
    const extra = `${flowsText.trimEnd()}\n  - id: F7\n    title: A seventh\n    screen: s\n    states: [x]\n`;
    expect(run({ flows: extra })).toEqual(['flow F7 is in flows.yaml and not in the spec', 'flow F7 has no test in project narrow', 'flow F7 has no test in project wide']);
    const cut = flowsText.replace(/ {2}- id: F6\n(?: {4}.*\n)+/, '');
    expect(run({ flows: cut })).toEqual(['flow F6 is in the spec and not in flows.yaml', 'test names flow "F6" that is not in the manifest: test F6']);
  });
  it('(c) a renamed tag: the flow loses its test and the new name is not a flow', () => {
    const renamed = e2eSpec.replace("tag: '@flow:F4'", "tag: '@flow:F40'");
    expect(renamed).not.toBe(e2eSpec);
    expect(run({ list: listOf(renamed) })).toEqual(['test names flow "F40" that is not in the manifest: test F40', 'flow F4 has no test in project narrow', 'flow F4 has no test in project wide']);
  });
  it('(c) a test with no flow tag and no @support', () => {
    const l = JSON.parse(listOf(e2eSpec)) as { suites: { specs: unknown[] }[] };
    l.suites[0]?.specs.push({ title: 'untagged', tags: [], tests: [] });
    expect(run({ list: JSON.stringify(l) })).toEqual(['test without a flow tag or @support: untagged']);
  });
  it('(a) one flow\'s screen changed in flows.yaml', () => {
    const changed = once(flowsText, 'screen: startup error page, route /', 'screen: startup error page, route /start');
    expect(run({ flows: changed })).toEqual(['flow F6: screen differs (spec "startup error page, route /", flows.yaml "startup error page, route /start")']);
  });
  it('(a) a title and a states list changed', () => {
    const t = once(flowsText, 'states: [offline, recovered]', 'states: [offline]');
    expect(run({ flows: t })).toEqual(['flow F2: states differ (spec [offline, recovered], flows.yaml [offline])']);
    const u = once(specText, 'Loading is visible while the answer is slow and one live region announces the result', 'Loading is visible');
    expect(run({ spec: u })).toEqual(['flow F5: title differs (spec "Loading is visible", flows.yaml "Loading is visible while the answer is slow and one live region announces the result")']);
  });
  it('an empty flows block in the spec, in flows.yaml, and no flows key at all', () => {
    const empty = (t: string) => t.replace(/^flows:[\s\S]*$/m, 'flows:\n');
    expect(run({ spec: empty(specText) })).toContain('spec.yaml: the flows block lists no flow');
    expect(run({ flows: empty(flowsText) })).toContain('flows.yaml: the flows block lists no flow');
    expect(run({ spec: specText.replace(/^flows:[\s\S]*$/m, '') })).toContain('spec.yaml: no top-level `flows:` block');
  });
  it('an unknown key in a flow is refused, not skipped', () => {
    expect(run({ spec: once(specText, '    covers: [AC-09]\n', '    covers: [AC-09]\n    owner: x\n') })).toEqual(['spec.yaml: unknown key "owner"']);
  });
  it('an empty test list: no project and no test fail even with equal flows', () => {
    const none = JSON.stringify({ config: { projects: [] }, errors: [], suites: [] });
    expect(run({ list: none })).toContain('the runner listed no project');
  });
});

describe('duplicate ids and the delegated check', () => {
  const dupF1 = '  - id: F1\n    title: Wrong\n    screen: s\n    states: [x]\n';
  it('a duplicate id in flows.yaml (wrong title, placed first) is reported with its count', () => {
    expect(run({ flows: flowsText.replace('flows:\n', `flows:\n${dupF1}`) })).toEqual(['flows.yaml: flow id F1 appears 2 times']);
  });
  it('a duplicate id in the spec, without --probe, is reported with its count', () => {
    const three = specText.replace('flows:\n', `flows:\n${dupF1}${dupF1}`);
    expect(run({ spec: three })).toEqual(['spec.yaml: flow id F1 appears 3 times']);
  });
  it('flow-coverage.ts failing keeps its stderr; a spawn that fails closes with a message, no crash', () => {
    const bad = run({ list: 'not json' });
    expect(bad).toHaveLength(1);
    expect(bad[0]).toMatch(/^flow-coverage\.ts stderr: /);
    expect(bad[0]).toContain('SyntaxError');
    const gone = run({ node: '/nonexistent/node' });
    expect(gone).toHaveLength(1);
    expect(gone[0]).toMatch(/^flow-coverage\.ts could not run: .*ENOENT/);
  });
});

describe('(d) the probe', () => {
  const stub = (code: number): string => {
    const d = mkdtempSync(join(tmpdir(), 'sfc-probe-'));
    dirs.push(d);
    const p = join(d, 'probe.sh');
    writeFileSync(p, `#!/usr/bin/env bash\necho "stub probe saw $*"\nexit ${code}\n`);
    return p;
  };
  it('a probe that fails fails the gate, and a probe that passes does not', () => {
    expect(run({ probe: stub(0) })).toEqual([]);
    const bad = run({ probe: stub(1) });
    expect(bad).toHaveLength(1);
    expect(bad[0]).toMatch(/^acceptance-coverage\.sh --spec-only exited 1: stub probe saw --spec-only .*spec\.yaml$/);
  });
});
