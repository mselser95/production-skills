// The fake API of the opt-in device lane (README, "End to end on a device"): plain node:http, no dependency, answering the api-client's RECORDED fixtures.
//   node e2e/fake-api.ts [ready|flaky|down] [port]
// ready: GET /accounts/4821 is the recorded 200. flaky: the first request is the recorded 502, every later one the 200 (the retry flow). down: always the 502.
// The emulator reaches the host as 10.0.2.2 (Android) or localhost (iOS simulator); a development build may use http to a local address, a release build may not.
import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { join } from 'node:path';

export type Scenario = 'ready' | 'flaky' | 'down';
export const SCENARIOS: readonly Scenario[] = ['ready', 'flaky', 'down'];
// import.meta.dirname under node; __dirname under the test runner (which transforms to CommonJS)
const HERE = typeof import.meta.dirname === 'string' ? import.meta.dirname : __dirname;
const FIXTURES = join(HERE, '..', '..', '..', 'packages', 'api-client', 'fixtures');

export interface Answer {
  readonly status: number;
  readonly contentType: string;
  readonly body: string;
}

interface Recorded {
  readonly status: number;
  readonly headers: Readonly<Record<string, string>>;
  readonly body?: unknown;
  readonly bodyText?: string;
}

function recorded(name: string): Answer {
  const r = JSON.parse(readFileSync(join(FIXTURES, name), 'utf8')) as Recorded;
  return { status: r.status, contentType: r.headers['content-type'] ?? 'application/json', body: r.bodyText ?? JSON.stringify(r.body) };
}

/** The answer to request number `n` (1 based) for `path` under `scenario`. Pure: the tests call it without a socket. */
export function respond(scenario: Scenario, path: string, n: number): Answer {
  if (path !== '/accounts/4821') return { status: 404, contentType: 'application/json', body: '{"error":"not found"}' };
  const failing = scenario === 'down' || (scenario === 'flaky' && n === 1);
  return recorded(failing ? 'account-get.502.json' : 'account-get.200.json');
}

if (process.argv[1] !== undefined && import.meta.filename === process.argv[1]) {
  const scenario = (process.argv[2] ?? 'ready') as Scenario;
  if (!SCENARIOS.includes(scenario)) throw new Error(`scenario must be one of ${SCENARIOS.join(', ')}`);
  const port = Number(process.argv[3] ?? 8787);
  let n = 0;
  createServer((req, res) => {
    n += 1;
    const a = respond(scenario, new URL(req.url ?? '/', 'http://x').pathname.replace(/^\/v1/, ''), n);
    res.writeHead(a.status, { 'content-type': a.contentType, 'cache-control': 'no-store' });
    res.end(a.body);
  }).listen(port, '0.0.0.0', () => process.stdout.write(`fake api (${scenario}) on :${port}\n`));
}
