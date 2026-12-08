import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

// The api-client's RECORDED answers are the only source of payloads: the fake API replays them, the specs read the same files.
export interface Recorded {
  readonly status: number;
  readonly headers: Readonly<Record<string, string>>;
  readonly body?: unknown;
  readonly bodyText?: string;
}

const DIR = fileURLToPath(new URL('../../../../packages/api-client/fixtures/', import.meta.url));

export function loadRecorded(name: string): Recorded {
  if (!/^[a-z0-9.-]+$/.test(name)) throw new Error(`bad fixture name: ${name}`);
  const raw: unknown = JSON.parse(readFileSync(`${DIR}${name}.json`, 'utf8'));
  if (typeof raw !== 'object' || raw === null) throw new Error(`fixture ${name} is not an object`);
  const rec = raw as Record<string, unknown>;
  const headers: Record<string, string> = {};
  const h = rec['headers'];
  if (typeof h === 'object' && h !== null) {
    for (const [k, v] of Object.entries(h)) if (typeof v === 'string') headers[k.toLowerCase()] = v;
  }
  if (typeof rec['status'] !== 'number') throw new Error(`fixture ${name} has no numeric status`);
  const out: { status: number; headers: Record<string, string>; body?: unknown; bodyText?: string } = { status: rec['status'], headers };
  if ('body' in rec) out.body = rec['body'];
  if (typeof rec['bodyText'] === 'string') out.bodyText = rec['bodyText'];
  return out;
}
