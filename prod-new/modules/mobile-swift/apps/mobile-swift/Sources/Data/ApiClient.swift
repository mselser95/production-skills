import Core
import Foundation

/// The ONE place that builds a request and reads a response. It returns the typed `Result`, never throws, and never returns a
/// value that did not pass a schema. Mirrors the web `api-client`: the same error kinds, the same strictness, the same wording
/// table (in `Core`).
public struct ApiClient: Sendable {
  public struct Config: Sendable {
    public let baseURL: String
    public let timeout: Duration
    /// The largest response body read as data. A bigger one is a typed `body` error: the schema is never run on it.
    public let maxBodyBytes: Int
    public init(baseURL: String, timeout: Duration = .seconds(10), maxBodyBytes: Int = 1_048_576) {
      self.baseURL = baseURL
      self.timeout = timeout
      self.maxBodyBytes = maxBodyBytes
    }
  }

  let config: Config
  let transport: any Transport
  let tokens: (any TokenStore)?

  public init(config: Config, transport: any Transport, tokens: (any TokenStore)? = nil) {
    self.config = config
    self.transport = transport
    self.tokens = tokens
  }

  /// A `GET` whose route is a literal template with ONE positive-integer path parameter, answered by `schema`.
  func get<T: Sendable>(
    endpoint: String, route: String, parameter: (name: String, value: Int),
    schema: @Sendable (JSONValue) -> Result<T, SchemaIssues>
  ) async -> Result<T, ApiError> {
    guard !Task.isCancelled else { return .failure(.network(endpoint: endpoint, reason: .abort)) }
    let url: URL
    switch buildURL(route: route, parameter: parameter) {
    case .success(let built): url = built
    case .failure(let reason): return .failure(.request(endpoint: endpoint, reason: reason))
    }
    guard config.timeout >= .milliseconds(1), config.timeout <= .seconds(300) else {
      return .failure(.request(endpoint: endpoint, reason: .badTimeout))
    }
    var headers = ["accept": "application/json"]
    if let tokens {
      switch await tokens.read() {
      case .token(let token):
        guard Self.isHeaderSafe(token) else { return .failure(.request(endpoint: endpoint, reason: .badCredential)) }
        headers["authorization"] = "Bearer " + token
      case .none:
        break
      case .unavailable:
        return .failure(.request(endpoint: endpoint, reason: .credentialUnavailable))
      }
    }
    let request = HTTPRequest(method: "GET", url: url, headers: headers, body: nil, timeout: config.timeout)
    let transport = self.transport
    let outcome: Result<HTTPResponse, NetworkReason> = await Self.race(timeout: config.timeout) {
      do throws(TransportFailure) {
        return .success(try await transport.send(request))
      } catch {
        switch error {
        case .cancelled: return .failure(.abort)
        case .timedOut: return .failure(.timeout)
        case .failed: return .failure(.failed)
        }
      }
    }
    switch outcome {
    case .failure(let reason): return .failure(.network(endpoint: endpoint, reason: reason))
    case .success(let response): return Self.read(response, endpoint: endpoint, maxBody: config.maxBodyBytes, schema: schema)
    }
  }

  static func read<T: Sendable>(
    _ response: HTTPResponse, endpoint: String, maxBody: Int, schema: (JSONValue) -> Result<T, SchemaIssues>
  ) -> Result<T, ApiError> {
    let requestId = Self.requestId(response.headers["x-request-id"])
    // A success status is declared, never guessed: the ONE 2xx the endpoint names. Any other status is an error and its body is
    // NOT read as data.
    guard response.status == 200 else {
      return .failure(.http(endpoint: endpoint, requestId: requestId, status: response.status))
    }
    let type = (response.headers["content-type"] ?? "").lowercased()
    guard type == "application/json" || type.hasPrefix("application/json;") else {
      return .failure(.body(endpoint: endpoint, requestId: requestId, reason: .contentType))
    }
    guard response.body.count <= maxBody else {
      return .failure(.body(endpoint: endpoint, requestId: requestId, reason: .tooLarge))
    }
    guard !response.body.isEmpty else {
      return .failure(.body(endpoint: endpoint, requestId: requestId, reason: .empty))
    }
    guard let json = JSONParser.parse(response.body) else {
      return .failure(.body(endpoint: endpoint, requestId: requestId, reason: .invalidJson))
    }
    switch schema(json) {
    case .success(let value): return .success(value)
    case .failure(let issues): return .failure(.schema(endpoint: endpoint, requestId: requestId, issues: issues.list))
    }
  }

  /// The id is echoed only when the header is a plain token (letters, digits, `.`, `_`, `-`, at most 64): it can reach logs.
  static func requestId(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty, raw.utf8.count <= 64 else { return nil }
    let ok = raw.utf8.allSatisfy {
      DecimalGrammar.isDigit($0) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 46 || $0 == 95 || $0 == 45
    }
    return ok ? raw : nil
  }

  static func isHeaderSafe(_ token: String) -> Bool {
    !token.isEmpty && token.utf8.count <= 4096 && token.utf8.allSatisfy { $0 >= 33 && $0 <= 126 }
  }

  /// `https` only, a host, no credentials, no query, no fragment. The startup check of the composition root.
  public static func isValidBaseURL(_ text: String) -> Bool {
    let client = ApiClient(config: Config(baseURL: text), transport: UnreachableTransport())
    if case .success = client.buildURL(route: "/{id}", parameter: (name: "id", value: 1)) { return true }
    return false
  }

  func buildURL(route: String, parameter: (name: String, value: Int)) -> Result<URL, RequestReason> {
    guard let base = URLComponents(string: config.baseURL), base.scheme == "https", let host = base.host, !host.isEmpty,
      base.user == nil, base.password == nil, base.query == nil, base.fragment == nil
    else { return .failure(.badBaseUrl) }
    guard parameter.value > 0, route.contains("{" + parameter.name + "}") else { return .failure(.badPathParam) }
    var prefix = base.percentEncodedPath
    while prefix.hasSuffix("/") { prefix.removeLast() }
    let path = prefix + route.replacingOccurrences(of: "{" + parameter.name + "}", with: String(parameter.value))
    var built = base
    built.percentEncodedPath = path
    guard let url = built.url, let check = URLComponents(url: url, resolvingAgainstBaseURL: false),
      check.scheme == "https", check.host == host, check.port == base.port, check.percentEncodedPath == path,
      check.query == nil, check.fragment == nil
    else { return .failure(.urlEscaped) }
    return .success(url)
  }

  /// Runs `work` against the deadline and the caller's cancellation: the first to finish wins, the loser is cancelled.
  static func race(
    timeout: Duration, work: @escaping @Sendable () async -> Result<HTTPResponse, NetworkReason>
  ) async -> Result<HTTPResponse, NetworkReason> {
    await withTaskGroup(of: Result<HTTPResponse, NetworkReason>.self) { group in
      group.addTask { await work() }
      group.addTask {
        do {
          try await Task.sleep(for: timeout)
          return .failure(.timeout)
        } catch {
          return .failure(.abort)
        }
      }
      let first = await group.next() ?? .failure(.failed)
      group.cancelAll()
      return first
    }
  }
}

/// The `AccountSource` over the typed client: `GET /accounts/{accountId}`.
public struct AccountApi: AccountSource {
  let client: ApiClient
  public init(client: ApiClient) { self.client = client }

  public func account(id: Int) async -> Result<Account, ApiError> {
    await client.get(
      endpoint: "GET /accounts/{accountId}", route: "/accounts/{accountId}", parameter: (name: "accountId", value: id),
      schema: { AccountSchema.validate($0) })
  }
}

private struct UnreachableTransport: Transport {
  func send(_ request: HTTPRequest) async throws(TransportFailure) -> HTTPResponse { throw TransportFailure.failed }
}
