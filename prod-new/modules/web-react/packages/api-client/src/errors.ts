// The typed errors. Plain readonly data with a `kind` tag, never thrown: a caller `switch`es on `kind` and the
// compiler proves the switch is exhaustive. NO error carries a value read from a response body or a header (a
// response can hold personal data and errors get logged): only paths, codes, statuses and a sanitised request id.

export type IssueCode = 'type' | 'format' | 'range' | 'unknown-key' | 'other';

export interface SchemaIssue {
  /** `$` is the document root; `$.items[0].balance.amount` a nested field. Static names only, never data. */
  readonly path: string;
  readonly code: IssueCode;
}

/** The body was JSON but not the shape the UI expects. */
export interface SchemaError {
  readonly kind: 'schema';
  readonly endpoint: string;
  readonly requestId: string | null;
  readonly issues: readonly SchemaIssue[];
}

/** The server answered with a non-2xx status, or with a 2xx other than the one the endpoint declares. The body is NOT read as data. */
export interface HttpError {
  readonly kind: 'http';
  readonly endpoint: string;
  readonly requestId: string | null;
  readonly status: number;
}

export type NetworkReason = 'abort' | 'timeout' | 'failed';

/** fetch rejected, or the request was aborted / timed out before a response was read. */
export interface NetworkError {
  readonly kind: 'network';
  readonly endpoint: string;
  readonly reason: NetworkReason;
}

export type BodyReason = 'content-type' | 'empty' | 'invalid-json' | 'read-failed' | 'unexpected-body';

/**
 * A 2xx response whose body is not usable JSON (wrong content type, empty, truncated, the stream broke), or, for an
 * endpoint declared `expect: 'no-content'`, a 2xx that is not an empty 204 / 205 (`unexpected-body`).
 */
export interface BodyError {
  readonly kind: 'body';
  readonly endpoint: string;
  readonly requestId: string | null;
  readonly reason: BodyReason;
}

export type RequestReason = 'bad-route' | 'missing-path-param' | 'unused-path-param' | 'bad-path-param' | 'bad-query' | 'bad-body' | 'bad-timeout' | 'bad-base-url' | 'url-escaped' | 'unusable-input';

/** The call itself was malformed (a programming error): nothing was sent. */
export interface RequestError {
  readonly kind: 'request';
  readonly endpoint: string;
  readonly reason: RequestReason;
}

export type ApiError = SchemaError | HttpError | NetworkError | BodyError | RequestError;
export type ApiErrorKind = ApiError['kind'];

export type ParseResult<T> = { readonly ok: true; readonly value: T } | { readonly ok: false; readonly error: ApiError };

/** What a UI shows. `retryable` says whether trying the same call again can help. */
export interface ErrorView {
  readonly view: 'unexpected-data' | 'sign-in' | 'forbidden' | 'not-found' | 'rejected' | 'server-unavailable' | 'offline' | 'timeout' | 'cancelled' | 'bug';
  readonly retryable: boolean;
}

export function describeError(error: ApiError): ErrorView {
  switch (error.kind) {
    case 'schema':
      return { view: 'unexpected-data', retryable: false };
    case 'body':
      return { view: 'unexpected-data', retryable: error.reason === 'read-failed' };
    case 'http':
      if (error.status === 401) return { view: 'sign-in', retryable: false };
      if (error.status === 403) return { view: 'forbidden', retryable: false };
      if (error.status === 404) return { view: 'not-found', retryable: false };
      if (error.status === 408 || error.status === 429 || error.status >= 500) return { view: 'server-unavailable', retryable: true };
      return { view: 'rejected', retryable: false };
    case 'network':
      if (error.reason === 'timeout') return { view: 'timeout', retryable: true };
      if (error.reason === 'abort') return { view: 'cancelled', retryable: false };
      return { view: 'offline', retryable: true };
    case 'request':
      return { view: 'bug', retryable: false };
  }
}
