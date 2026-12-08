import Core
import Foundation
import Testing

@testable import Data

/// A transport that records every request and answers from a script. Real request building and real response decoding run
/// against it; only the socket is replaced.
actor ScriptedTransport: Transport {
  enum Step: Sendable {
    case respond(HTTPResponse)
    case fail(TransportFailure)
    case hang
  }
  private var steps: [Step]
  private(set) var requests: [HTTPRequest] = []

  init(_ steps: [Step]) { self.steps = steps }

  func send(_ request: HTTPRequest) async throws(TransportFailure) -> HTTPResponse {
    requests.append(request)
    let step = steps.isEmpty ? Step.fail(.failed) : steps.removeFirst()
    switch step {
    case .respond(let response): return response
    case .fail(let failure): throw failure
    case .hang:
      do {
        try await Task.sleep(for: .seconds(3600))
      } catch {
        throw TransportFailure.cancelled
      }
      throw TransportFailure.failed
    }
  }
}

func json(
  _ status: Int, _ body: String, type: String = "application/json; charset=utf-8", requestId: String? = "req-7f3a9c2e41b8"
)
  -> HTTPResponse
{
  var headers = ["content-type": type]
  if let requestId { headers["x-request-id"] = requestId }
  return HTTPResponse(status: status, headers: headers, body: Array(body.utf8))
}

func client(
  _ transport: any Transport, base: String = "https://api.example.test/v1", timeout: Duration = .seconds(5),
  tokens: (any TokenStore)? = nil, maxBody: Int = 1_048_576
)
  -> ApiClient
{
  ApiClient(
    config: ApiClient.Config(baseURL: base, timeout: timeout, maxBodyBytes: maxBody), transport: transport, tokens: tokens)
}

actor MemoryTokens: TokenStore {
  private var value: TokenRead
  init(_ value: String?) { self.value = value.map(TokenRead.token) ?? .none }
  init(read: TokenRead) { self.value = read }
  func read() async -> TokenRead { value }
  func save(_ token: String) async -> TokenWrite {
    value = .token(token)
    return .done
  }
  func clear() async -> TokenWrite {
    value = .none
    return .done
  }
}
