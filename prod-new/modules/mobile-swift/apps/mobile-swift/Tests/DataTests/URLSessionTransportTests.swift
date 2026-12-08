import Foundation
import Testing

@testable import Data

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// What the stub server saw and what it will answer, behind a lock (URLProtocol instances run on URLSession's own threads).
final class StubServer: @unchecked Sendable {
  enum Answer {
    case respond(status: Int, headers: [String: String], body: [UInt8])
    case fail(URLError.Code)
  }
  private let lock = NSLock()
  private var seen: [URLRequest] = []
  private var answer = Answer.respond(status: 200, headers: [:], body: [])

  func set(_ answer: Answer) { lock.withLock { self.answer = answer } }
  func record(_ request: URLRequest) { lock.withLock { seen.append(request) } }
  func current() -> Answer { lock.withLock { answer } }
  var requests: [URLRequest] { lock.withLock { seen } }
}

let stub = StubServer()

final class StubProtocol: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    stub.record(request)
    guard let url = request.url else { return }
    switch stub.current() {
    case .respond(let status, let headers, let body):
      guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
        return
      }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(body))
      client?.urlProtocolDidFinishLoading(self)
    case .fail(let code):
      client?.urlProtocol(self, didFailWithError: URLError(code))
    }
  }
}

@Suite("URLSessionTransport over FoundationNetworking", .serialized)
struct URLSessionTransportTests {
  private func request() -> HTTPRequest {
    HTTPRequest(
      method: "GET", url: URL(string: "https://api.example.test/v1/accounts/4821")!,
      headers: ["accept": "application/json", "authorization": "Bearer t"],
      body: nil, timeout: .seconds(5))
  }

  @Test func sendsTheRequestAsBuiltAndLowerCasesResponseHeaders() async throws {
    stub.set(
      .respond(status: 200, headers: ["Content-Type": "application/json", "X-Request-Id": "req-1"], body: Array("{}".utf8)))
    let before = stub.requests.count
    let response = try await URLSessionTransport(protocolClasses: [StubProtocol.self]).send(request())
    #expect(response.status == 200)
    #expect(response.headers["content-type"] == "application/json")
    #expect(response.headers["x-request-id"] == "req-1")
    #expect(response.body == Array("{}".utf8))
    let sent = Array(stub.requests.dropFirst(before))
    #expect(sent.count == 1)
    #expect(sent[0].httpMethod == "GET")
    #expect(sent[0].url?.absoluteString == "https://api.example.test/v1/accounts/4821")
    #expect(sent[0].value(forHTTPHeaderField: "Accept") == "application/json")
    #expect(sent[0].value(forHTTPHeaderField: "Authorization") == "Bearer t")
  }

  @Test func aNonSuccessStatusIsAResponseNotAnError() async throws {
    stub.set(.respond(status: 502, headers: [:], body: Array("x".utf8)))
    let response = try await URLSessionTransport(protocolClasses: [StubProtocol.self]).send(request())
    #expect(response.status == 502)
  }

  @Test func aConnectionFailureIsTyped() async {
    stub.set(.fail(.notConnectedToInternet))
    await #expect(throws: TransportFailure.failed) {
      try await URLSessionTransport(protocolClasses: [StubProtocol.self]).send(request())
    }
    stub.set(.fail(.timedOut))
    await #expect(throws: TransportFailure.timedOut) {
      try await URLSessionTransport(protocolClasses: [StubProtocol.self]).send(request())
    }
  }
}
