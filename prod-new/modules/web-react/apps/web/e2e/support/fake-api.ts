// The fake API of the browser test tier: plain node:http, no dependency, started by the runner's webServer (see playwright.config.ts).
// It replays the api-client's RECORDED fixtures. Each test owns one SESSION: it scripts its answers with `PUT /_control/<id>` and the
// browser's request is sent to `/t/<id>/accounts/4821` (the test's fixture rewrites the URL, the request still crosses the real
// network), so parallel tests never share state. The script is a list of steps: request N gets step N, the last step repeats.
import { createServer } from 'node:http';
import type { IncomingMessage, ServerResponse } from 'node:http';
import { ACCOUNT_PATH, API_PORT, APP_ORIGIN, HOST, NOKEY_ORIGIN } from './constants.ts';
import type { ServedEntry, Step } from './protocol.ts';
import { loadRecorded } from './recorded.ts';

interface Session {
  steps: readonly Step[];
  requests: number;
  served: ServedEntry[];
}

const sessions = new Map<string, Session>();
const ALLOWED_ORIGINS: readonly string[] = [APP_ORIGIN, NOKEY_ORIGIN];

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function cors(req: IncomingMessage, res: ServerResponse): void {
  const origin = req.headers.origin;
  if (origin !== undefined && ALLOWED_ORIGINS.includes(origin)) res.setHeader('access-control-allow-origin', origin);
  res.setHeader('vary', 'origin');
  res.setHeader('access-control-allow-methods', 'GET, OPTIONS');
  res.setHeader('access-control-allow-headers', 'accept, content-type');
  res.setHeader('cache-control', 'no-store');
}

function send(res: ServerResponse, status: number, headers: Record<string, string>, body: string): void {
  res.writeHead(status, headers);
  res.end(body);
}

async function readBody(req: IncomingMessage): Promise<string> {
  const chunks: Buffer[] = [];
  for await (const chunk of req) chunks.push(chunk as Buffer);
  return Buffer.concat(chunks).toString('utf8');
}

function parseSteps(text: string): Step[] {
  const raw: unknown = JSON.parse(text);
  if (!Array.isArray(raw) || raw.length === 0) throw new Error('steps must be a non-empty array');
  return raw.map((item: unknown): Step => {
    if (typeof item !== 'object' || item === null) throw new Error('a step must be an object');
    const s = item as Record<string, unknown>;
    const delayMs = typeof s['delayMs'] === 'number' ? s['delayMs'] : undefined;
    if (s['kind'] === 'drop') return { kind: 'drop' };
    if (s['kind'] === 'schema-invalid') return delayMs === undefined ? { kind: 'schema-invalid' } : { kind: 'schema-invalid', delayMs };
    if (s['kind'] === 'account-of' && typeof s['fixture'] === 'string') {
      const item = typeof s['item'] === 'number' ? s['item'] : undefined;
      const step: { kind: 'account-of'; fixture: string; item?: number; delayMs?: number } = { kind: 'account-of', fixture: s['fixture'] };
      if (item !== undefined) step.item = item;
      if (delayMs !== undefined) step.delayMs = delayMs;
      return step;
    }
    if (s['kind'] === 'fixture' && typeof s['fixture'] === 'string') {
      return delayMs === undefined ? { kind: 'fixture', fixture: s['fixture'] } : { kind: 'fixture', fixture: s['fixture'], delayMs };
    }
    throw new Error('unknown step');
  });
}

async function answer(req: IncomingMessage, res: ServerResponse, session: Session, path: string): Promise<void> {
  if (path !== ACCOUNT_PATH) {
    session.served.push({ path, kind: 'unexpected-route', status: 501 });
    send(res, 501, { 'content-type': 'text/plain' }, 'fake api: no such route');
    return;
  }
  const step = session.steps[Math.min(session.requests, session.steps.length - 1)];
  session.requests += 1;
  if (step === undefined) throw new Error('no step');
  if (step.kind === 'drop') {
    session.served.push({ path, kind: 'drop', status: null });
    req.socket.destroy();
    return;
  }
  if ('delayMs' in step && step.delayMs !== undefined) await sleep(step.delayMs);
  if (step.kind === 'schema-invalid') {
    const good = loadRecorded('account-get.200');
    const body = structuredClone(good.body) as { balance: Record<string, unknown> };
    delete body.balance['currency'];
    session.served.push({ path, kind: step.kind, status: 200 });
    send(res, 200, { 'content-type': 'application/json; charset=utf-8' }, JSON.stringify(body));
    return;
  }
  if (step.kind === 'account-of') {
    const rec = loadRecorded(step.fixture);
    const body = step.item === undefined ? rec.body : (rec.body as { items: unknown[] }).items[step.item];
    if (typeof body !== 'object' || body === null) throw new Error(`no account in ${step.fixture}`);
    session.served.push({ path, kind: step.kind, status: 200 });
    send(res, 200, { 'content-type': 'application/json; charset=utf-8' }, JSON.stringify(body));
    return;
  }
  const rec = loadRecorded(step.fixture);
  const headers: Record<string, string> = { 'content-type': rec.headers['content-type'] ?? 'application/octet-stream' };
  const requestId = rec.headers['x-request-id'];
  if (requestId !== undefined) headers['x-request-id'] = requestId;
  session.served.push({ path, kind: step.kind, status: rec.status });
  send(res, rec.status, headers, rec.bodyText ?? JSON.stringify(rec.body));
}

async function handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
  cors(req, res);
  if (req.method === 'OPTIONS') return send(res, 204, {}, '');
  const url = new URL(req.url ?? '/', `http://${HOST}`);
  const parts = url.pathname.split('/');
  if (url.pathname === '/_health') return send(res, 200, { 'content-type': 'text/plain' }, 'ok');
  if (parts[1] === '_control' && parts[2] !== undefined && /^[a-f0-9-]{8,64}$/.test(parts[2])) {
    const id = parts[2];
    if (req.method === 'PUT') {
      sessions.set(id, { steps: parseSteps(await readBody(req)), requests: 0, served: [] });
      return send(res, 204, {}, '');
    }
    if (req.method === 'GET') return send(res, 200, { 'content-type': 'application/json' }, JSON.stringify(sessions.get(id)?.served ?? []));
  }
  if (parts[1] === 't' && parts[2] !== undefined && req.method === 'GET') {
    const session = sessions.get(parts[2]);
    if (session === undefined) return send(res, 404, { 'content-type': 'text/plain' }, 'fake api: no session');
    return answer(req, res, session, `/${parts.slice(3).join('/')}`);
  }
  send(res, 404, { 'content-type': 'text/plain' }, 'fake api: not found');
}

createServer((req, res) => {
  handle(req, res).catch(() => {
    if (res.headersSent) res.destroy();
    else send(res, 500, { 'content-type': 'text/plain' }, 'fake api: internal error');
  });
}).listen(API_PORT, HOST);
