/// The typed errors of the API client: plain data with a closed set of kinds, never thrown. A caller `switch`es on the sealed type and the
/// compiler proves the switch exhaustive. Mirrors the shared `api-client` package of web-react (src/errors.ts): the same five kinds, the
/// same reasons, the same `describeError`. NO error carries a value read from a response body or a header (a response can hold personal
/// data and errors get logged): only paths, codes, statuses and a sanitised request id.
library;

enum IssueCode { type, format, range, unknownKey, other }

/// One schema violation. `path` is `$` for the document root, `$.balance.amount` for a nested field: static names only, never data.
final class SchemaIssue {
  const SchemaIssue(this.path, this.code);

  final String path;
  final IssueCode code;
}

enum NetworkReason { abort, timeout, failed }

enum BodyReason { contentType, empty, invalidJson, readFailed, unexpectedBody }

enum RequestReason {
  badRoute,
  missingPathParam,
  unusedPathParam,
  badPathParam,
  badQuery,
  badBody,
  badTimeout,
  badBaseUrl,
  urlEscaped,
  unusableInput,
}

sealed class ApiError {
  const ApiError(this.endpoint);

  /// A route label such as `GET /accounts/{accountId}`: constant text, never user input.
  final String endpoint;
}

/// The body was JSON but not the shape the UI expects.
final class SchemaError extends ApiError {
  const SchemaError(super.endpoint, this.requestId, this.issues);

  final String? requestId;
  final List<SchemaIssue> issues;
}

/// The server answered with a non-2xx status, or a 2xx other than the one the endpoint declares. The body is NOT read as data.
final class HttpError extends ApiError {
  const HttpError(super.endpoint, this.requestId, this.status);

  final String? requestId;
  final int status;
}

/// The request failed, was aborted or timed out before a response was read.
final class NetworkError extends ApiError {
  const NetworkError(super.endpoint, this.reason);

  final NetworkReason reason;
}

/// A 2xx whose body is not usable JSON (wrong content type, empty, truncated, too large, the stream broke).
final class BodyError extends ApiError {
  const BodyError(super.endpoint, this.requestId, this.reason);

  final String? requestId;
  final BodyReason reason;
}

/// The call itself was malformed (a programming error): nothing was sent.
final class RequestError extends ApiError {
  const RequestError(super.endpoint, this.reason);

  final RequestReason reason;
}

sealed class Result<T> {
  const Result();
}

final class Ok<T> extends Result<T> {
  const Ok(this.value);

  final T value;
}

final class Err<T> extends Result<T> {
  const Err(this.error);

  final ApiError error;
}

enum ErrorViewKind {
  unexpectedData,
  signIn,
  forbidden,
  notFound,
  rejected,
  serverUnavailable,
  offline,
  timeout,
  cancelled,
  bug,
}

/// What a UI shows. `retryable` says whether trying the same call again can help.
final class ErrorView {
  const ErrorView(this.view, {required this.retryable});

  final ErrorViewKind view;
  final bool retryable;
}

ErrorView describeError(ApiError error) {
  switch (error) {
    case SchemaError():
      return const ErrorView(ErrorViewKind.unexpectedData, retryable: false);
    case BodyError(:final reason):
      return ErrorView(
        ErrorViewKind.unexpectedData,
        retryable: reason == BodyReason.readFailed,
      );
    case HttpError(:final status):
      if (status == 401) {
        return const ErrorView(ErrorViewKind.signIn, retryable: false);
      }
      if (status == 403) {
        return const ErrorView(ErrorViewKind.forbidden, retryable: false);
      }
      if (status == 404) {
        return const ErrorView(ErrorViewKind.notFound, retryable: false);
      }
      if (status == 408 || status == 429 || status >= 500) {
        return const ErrorView(
          ErrorViewKind.serverUnavailable,
          retryable: true,
        );
      }
      return const ErrorView(ErrorViewKind.rejected, retryable: false);
    case NetworkError(:final reason):
      switch (reason) {
        case NetworkReason.timeout:
          return const ErrorView(ErrorViewKind.timeout, retryable: true);
        case NetworkReason.abort:
          return const ErrorView(ErrorViewKind.cancelled, retryable: false);
        case NetworkReason.failed:
          return const ErrorView(ErrorViewKind.offline, retryable: true);
      }
    case RequestError():
      return const ErrorView(ErrorViewKind.bug, retryable: false);
  }
}
