import type { z } from 'zod';
import type { ApiError, BodyReason, IssueCode, NetworkReason, ParseResult, SchemaIssue } from './errors.ts';

// parseResponse is the ONLY code in the package that reads a response body (`.text()` and `JSON.parse` appear here
// and nowhere else; test/guard.test.ts pins it). It never throws for anything a server or the network can do, and it
// never returns a value that did not pass the schema.

/** The part of a fetch `Response` this package uses. A real `Response` satisfies it. */
export interface ResponseLike {
  readonly status: number;
  readonly headers: { get(name: string): string | null };
  text(): Promise<string>;
}

export interface ParseContext {
  /** A route label such as `GET /accounts/{accountId}`: constant text, never user input. */
  readonly endpoint: string;
  /** The signal the request ran under: lets a body read that dies on abort or timeout be told from a broken stream. */
  readonly signal?: AbortSignal | undefined;
  /** The one 2xx status that is a success with a body (`request` passes the spec's `status`, default 200); any other 2xx is an `http` error. Absent: any 2xx with a body. */
  readonly expectStatus?: number | undefined;
}

const MAX_ISSUES = 20;
const REQUEST_ID = /^[A-Za-z0-9._:-]{1,128}$/;
const JSON_TYPE = /^application\/(?:[a-z0-9.+-]+\+)?json\s*(?:;.*)?$/;
const SEGMENT = /^[A-Za-z_][A-Za-z0-9_]{0,63}$/;

/** 'timeout' / 'abort' when the signal has fired, null while it has not (or when there is none). */
export function classifyAbort(signal: AbortSignal | undefined): Extract<NetworkReason, 'abort' | 'timeout'> | null {
  if (signal === undefined || !signal.aborted) return null;
  const reason: unknown = signal.reason;
  const named = typeof reason === 'object' && reason !== null && 'name' in reason && reason.name === 'TimeoutError';
  return named ? 'timeout' : 'abort';
}

function requestIdOf(response: ResponseLike): string | null {
  try {
    const v = response.headers.get('x-request-id');
    return typeof v === 'string' && REQUEST_ID.test(v) ? v : null;
  } catch {
    return null;
  }
}

function pathOf(path: readonly PropertyKey[]): string {
  let out = '$';
  for (const seg of path) {
    if (typeof seg === 'number') out += `[${seg}]`;
    else if (typeof seg === 'string' && SEGMENT.test(seg)) out += `.${seg}`;
    else out += '.?';
  }
  return out;
}

function codeOf(code: string): IssueCode {
  switch (code) {
    case 'invalid_type':
    case 'invalid_value':
    case 'invalid_union':
      return 'type';
    case 'invalid_format':
      return 'format';
    case 'too_small':
    case 'too_big':
    case 'not_multiple_of':
      return 'range';
    case 'unrecognized_keys':
      return 'unknown-key';
    default:
      return 'other';
  }
}

function issuesOf(error: z.ZodError): SchemaIssue[] {
  return error.issues.slice(0, MAX_ISSUES).map((i) => ({ path: pathOf(i.path), code: codeOf(i.code) }));
}

function fail(error: ApiError): { readonly ok: false; readonly error: ApiError } {
  return { ok: false, error };
}

type TextRead = { readonly ok: true; readonly content: string } | { readonly ok: false; readonly error: ApiError };

/** The ONE body read of the package: `response.text()`, a failed read told apart as abort / timeout or `read-failed`. */
async function readText(response: ResponseLike, endpoint: string, requestId: string | null, signal: AbortSignal | undefined): Promise<TextRead> {
  try {
    const text = await response.text();
    return typeof text === 'string' ? { ok: true, content: text } : { ok: false, error: { kind: 'body', endpoint, requestId, reason: 'empty' } };
  } catch {
    const aborted = classifyAbort(signal);
    if (aborted !== null) return { ok: false, error: { kind: 'network', endpoint, reason: aborted } };
    return { ok: false, error: { kind: 'body', endpoint, requestId, reason: 'read-failed' } };
  }
}

export async function parseResponse<S extends z.ZodType>(schema: S, response: ResponseLike, context: ParseContext): Promise<ParseResult<z.output<S>>> {
  const endpoint = context.endpoint;
  let requestId: string | null = null;
  const bodyFail = (reason: BodyReason): ParseResult<never> => fail({ kind: 'body', endpoint, requestId, reason });
  try {
    requestId = requestIdOf(response);
    const status = response.status;
    if (!Number.isInteger(status) || status < 200 || status >= 300) {
      return fail({ kind: 'http', endpoint, requestId, status: Number.isInteger(status) ? status : 0 });
    }
    if (status === 204 || status === 205) return bodyFail('empty');
    if (context.expectStatus !== undefined && status !== context.expectStatus) return fail({ kind: 'http', endpoint, requestId, status });
    const contentType = response.headers.get('content-type');
    if (typeof contentType !== 'string' || !JSON_TYPE.test(contentType.trim().toLowerCase())) return bodyFail('content-type');
    const read = await readText(response, endpoint, requestId, context.signal);
    if (!read.ok) return fail(read.error);
    const text = read.content;
    if (text.trim() === '') return bodyFail('empty');
    let raw: unknown;
    try {
      raw = JSON.parse(text);
    } catch {
      return bodyFail('invalid-json');
    }
    const parsed = schema.safeParse(raw);
    if (!parsed.success) return fail({ kind: 'schema', endpoint, requestId, issues: issuesOf(parsed.error) });
    return { ok: true, value: parsed.data };
  } catch {
    // A hostile response object or a throwing schema: still a typed error, never an exception.
    return bodyFail('read-failed');
  }
}

/**
 * The answer of an endpoint declared `expect: 'no-content'`: `{ ok: true, value: undefined }` ONLY for a 204 / 205
 * whose body is EMPTY: zero characters (a body of one space or a newline is a body, not an empty one; a `content-length` header is not read). A non-2xx is the same `http` error as everywhere. Any other 2xx (a 200 with a JSON body, a 200
 * with none) and a body on a 204 / 205 are a `body` error `unexpected-body`: an unexpected response stays an error.
 * No body is ever parsed here: there is no schema to parse it with.
 */
export async function parseNoContent(response: ResponseLike, context: ParseContext): Promise<ParseResult<undefined>> {
  const endpoint = context.endpoint;
  let requestId: string | null = null;
  const bodyFail = (reason: BodyReason): ParseResult<never> => fail({ kind: 'body', endpoint, requestId, reason });
  try {
    requestId = requestIdOf(response);
    const status = response.status;
    if (!Number.isInteger(status) || status < 200 || status >= 300) {
      return fail({ kind: 'http', endpoint, requestId, status: Number.isInteger(status) ? status : 0 });
    }
    if (status !== 204 && status !== 205) return bodyFail('unexpected-body');
    const read = await readText(response, endpoint, requestId, context.signal);
    if (!read.ok) return fail(read.error);
    return read.content === '' ? { ok: true, value: undefined } : bodyFail('unexpected-body');
  } catch {
    return bodyFail('read-failed');
  }
}
