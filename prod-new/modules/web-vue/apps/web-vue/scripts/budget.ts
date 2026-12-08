// The bundle budget gate: `node scripts/budget.ts <dist dir>`, run by the `build` script after `vite build`. The budgets live in
// scripts/budget.json (bytes, gzip level 9, per file class), set from the measured build with headroom (the README says how much).
// Exit 0 within budget; 1 over budget or a file class with no budget; 2 cannot run (no dist, no budget file, a budget that is not a number).
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { extname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { gzipSync } from 'node:zlib';

function files(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const p = join(dir, name);
    return statSync(p).isDirectory() ? files(p) : [p];
  });
}

const dist = process.argv[2];
if (dist === undefined || process.argv.length !== 3) {
  process.stderr.write('usage: node scripts/budget.ts <dist dir>\n');
  process.exit(2);
}
let budgets: Record<string, unknown>;
try {
  budgets = JSON.parse(readFileSync(fileURLToPath(new URL('./budget.json', import.meta.url)), 'utf8')) as Record<string, unknown>;
} catch {
  process.stderr.write('budget: scripts/budget.json is missing or is not JSON\n');
  process.exit(2);
}
let all: string[];
try {
  all = files(dist);
} catch {
  process.stderr.write(`budget: no build output at ${dist}\n`);
  process.exit(2);
}
const totals = new Map<string, number>();
for (const p of all) {
  const cls = extname(p).slice(1) || 'other';
  totals.set(cls, (totals.get(cls) ?? 0) + gzipSync(readFileSync(p), { level: 9 }).length);
}
let bad = 0;
for (const [cls, size] of [...totals].sort()) {
  const limit = budgets[cls];
  if (typeof limit !== 'number' || !Number.isInteger(limit) || limit <= 0) {
    process.stderr.write(`budget: file class .${cls} (${size} bytes gzip) has no budget in scripts/budget.json\n`);
    bad += 1;
    continue;
  }
  const verdict = size <= limit ? 'ok' : 'OVER';
  process.stdout.write(`budget ${verdict}: .${cls} ${size} bytes gzip of ${limit}\n`);
  if (size > limit) bad += 1;
}
if (!totals.has('js')) {
  process.stderr.write('budget: the build has no .js file, so nothing was measured\n');
  bad += 1;
}
process.exit(bad === 0 ? 0 : 1);
