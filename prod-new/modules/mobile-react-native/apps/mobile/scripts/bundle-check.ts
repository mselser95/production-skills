// The bundle gate: export the production JavaScript bundle of BOTH platforms (no device, no native toolchain), then hold it to the size budget
// (scripts/budget.json, gzip bytes of the largest bundle of each file class) and to the scan rules (scripts/bundle-rules.mjs). Offline: Expo's
// telemetry and network calls are switched off by environment variables. Exit 0 clean, 1 findings, 2 cannot run.
//   BUNDLE_DIR=<dir>   check the exports already in <dir>/android and <dir>/ios instead of making them (used by the tests of the gate itself)
import { spawnSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync } from 'node:fs';
import { extname, join } from 'node:path';
import { gzipSync } from 'node:zlib';
import type { Finding } from './bundle-rules.ts';
import { overBudget, scanBundle, scanCanary } from './bundle-rules.ts';

const here = import.meta.dirname;
const app = join(here, '..');
const PLATFORMS = ['android', 'ios'];

function files(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const p = join(dir, name);
    return statSync(p).isDirectory() ? files(p) : [p];
  });
}

let budgets: Record<string, number>;
try {
  budgets = JSON.parse(readFileSync(join(here, 'budget.json'), 'utf8'));
} catch {
  process.stderr.write('bundle: scripts/budget.json is missing or is not JSON\n');
  process.exit(2);
}

const canary = `canary-${randomBytes(12).toString('hex')}`;
const out = process.env.BUNDLE_DIR ?? join(app, 'dist');
if (process.env.BUNDLE_DIR === undefined) {
  rmSync(out, { recursive: true, force: true });
  mkdirSync(out, { recursive: true });
  // The one variable the app reads, from .env.example; the canary is a build-time variable WITHOUT the public prefix and must never reach the bundle.
  const example = readFileSync(join(app, '.env.example'), 'utf8').match(/^EXPO_PUBLIC_API_BASE_URL=(.+)$/m);
  const env = { ...process.env, CI: '1', EXPO_NO_TELEMETRY: '1', EXPO_OFFLINE: '1', EXPO_PUBLIC_API_BASE_URL: example?.[1] ?? '', PRIVATE_BUILD_CANARY: canary };
  for (const platform of PLATFORMS) {
    const r = spawnSync('pnpm', ['exec', 'expo', 'export', '--platform', platform, '--output-dir', join(out, platform)], { cwd: app, env, encoding: 'utf8' });
    if (r.status !== 0) {
      process.stderr.write(`bundle: expo export for ${platform} failed (exit ${r.status})\n${(r.stderr || r.stdout || '').split('\n').slice(-12).join('\n')}\n`);
      process.exit(2);
    }
  }
}

const findings: Finding[] = [];
const largest: Record<string, number> = {};
for (const platform of PLATFORMS) {
  const dir = join(out, platform);
  if (!existsSync(dir)) {
    process.stderr.write(`bundle: no export at ${dir}\n`);
    process.exit(2);
  }
  for (const p of files(dir)) {
    const cls = extname(p).slice(1) || 'other';
    const bytes = readFileSync(p);
    const size = gzipSync(bytes, { level: 9 }).length;
    largest[cls] = Math.max(largest[cls] ?? 0, size);
    process.stdout.write(`bundle ${platform} .${cls} ${size} bytes gzip (${bytes.length} raw)\n`);
    if (cls === 'hbc' || cls === 'js') {
      findings.push(...scanBundle(p.slice(out.length + 1), bytes));
      if (process.env.BUNDLE_DIR === undefined) findings.push(...scanCanary(p.slice(out.length + 1), bytes, canary));
    }
  }
}
findings.push(...overBudget(largest, budgets));
for (const [cls, size] of Object.entries(largest)) process.stdout.write(`budget ${budgets[cls] === undefined ? 'MISSING' : size <= budgets[cls] ? 'ok' : 'OVER'}: .${cls} ${size} bytes gzip of ${budgets[cls]}\n`);
for (const f of findings) process.stderr.write(`FAIL ${f.rule}: ${f.detail}\n`);
process.stdout.write(`bundle-check: ${findings.length} findings\n`);
process.exit(findings.length === 0 ? 0 : 1);
