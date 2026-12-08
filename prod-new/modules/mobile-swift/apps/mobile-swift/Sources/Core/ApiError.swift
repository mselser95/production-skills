/// The typed errors. Plain values, never thrown across the port: a caller `switch`es and the compiler proves the switch is
/// exhaustive. NO case carries a value read from a response (a body, a header, an exception message): only static paths,
/// codes, statuses and a sanitised request id, because responses can hold personal data and errors get logged.
public enum ApiError: Error, Equatable, Sendable {
  case schema(endpoint: String, requestId: String?, issues: [SchemaIssue])
  case http(endpoint: String, requestId: String?, status: Int)
  case network(endpoint: String, reason: NetworkReason)
  case body(endpoint: String, requestId: String?, reason: BodyReason)
  case request(endpoint: String, reason: RequestReason)
}

public enum IssueCode: String, Equatable, Sendable { case type, format, range, unknownKey, other }

public struct SchemaIssue: Equatable, Sendable {
  /// `$` is the document root; `$.balance.amount` a nested field. Static names only, never data.
  public let path: String
  public let code: IssueCode
  public init(path: String, code: IssueCode) {
    self.path = path
    self.code = code
  }
}

public enum NetworkReason: String, Error, Equatable, Sendable { case abort, timeout, failed }
public enum BodyReason: String, Equatable, Sendable { case contentType, empty, invalidJson, tooLarge }
public enum RequestReason: String, Error, Equatable, Sendable {
  case badBaseUrl, badPathParam, badTimeout, badCredential, credentialUnavailable, urlEscaped
}

/// What a UI shows, and whether trying the same call again can help.
public struct ErrorView: Equatable, Sendable {
  public enum Kind: String, Equatable, Sendable, CaseIterable {
    case unexpectedData, signIn, forbidden, notFound, rejected, serverUnavailable, offline, timeout, cancelled, deviceLocked, bug
  }
  public let kind: Kind
  public let retryable: Bool
}

extension ApiError {
  /// The same table as the web `describeError`.
  public var view: ErrorView {
    switch self {
    case .schema:
      return ErrorView(kind: .unexpectedData, retryable: false)
    case .body:
      return ErrorView(kind: .unexpectedData, retryable: false)
    case .http(_, _, let status):
      switch status {
      case 401: return ErrorView(kind: .signIn, retryable: false)
      case 403: return ErrorView(kind: .forbidden, retryable: false)
      case 404: return ErrorView(kind: .notFound, retryable: false)
      case 408, 429, 500...: return ErrorView(kind: .serverUnavailable, retryable: true)
      default: return ErrorView(kind: .rejected, retryable: false)
      }
    case .network(_, let reason):
      switch reason {
      case .timeout: return ErrorView(kind: .timeout, retryable: true)
      case .abort: return ErrorView(kind: .cancelled, retryable: false)
      case .failed: return ErrorView(kind: .offline, retryable: true)
      }
    case .request(_, let reason):
      if reason == .credentialUnavailable { return ErrorView(kind: .deviceLocked, retryable: true) }
      return ErrorView(kind: .bug, retryable: false)
    }
  }
}
