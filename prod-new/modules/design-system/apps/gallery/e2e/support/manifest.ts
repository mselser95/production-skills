import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

// The rows the app renders, as `scripts/manifest.ts` wrote them when the config loaded (the runner config). Read at collection time:
// one test per row. A missing, unreadable or empty list stops the run with the reason, never an empty tier that passes.
export interface ManifestRow {
  readonly component: string;
  readonly state: string;
  readonly id: string;
  readonly file: string;
}

export const MANIFEST_PATH = fileURLToPath(new URL('../../.e2e-out/manifest.json', import.meta.url));

export function readManifest(): ManifestRow[] {
  let parsed: unknown;
  try {
    parsed = JSON.parse(readFileSync(MANIFEST_PATH, 'utf8'));
  } catch (e) {
    throw new Error(`no row manifest at ${MANIFEST_PATH} (the config writes it when it loads): ${e instanceof Error ? e.message : String(e)}`, { cause: e });
  }
  const rows: unknown = typeof parsed === 'object' && parsed !== null ? Reflect.get(parsed, 'rows') : undefined;
  if (!Array.isArray(rows) || rows.length === 0) throw new Error(`the row manifest ${MANIFEST_PATH} lists no rows: the gallery found nothing to check`);
  return rows as ManifestRow[];
}
