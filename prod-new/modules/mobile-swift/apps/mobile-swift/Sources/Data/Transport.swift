import Foundation

/// A request as the client built it. Plain data, so a test sees exactly what would go on the wire.
public struct HTTPRequest: Equatable, Sendable {
  public let method: String
  public let url: URL
  public let headers: [String: String]
  public let body: [UInt8]?
  public let timeout: Duration

  public init(method: String, url: URL, headers: [String: String], body: [UInt8]?, timeout: Duration) {
    self.method = method
    self.url = url
    self.headers = headers
    self.body = body
    self.timeout = timeout
  }
}

/// A response with header names lower-cased.
public struct HTTPResponse: Equatable, Sendable {
  public let status: Int
  public let headers: [String: String]
  public let body: [UInt8]

  public init(status: Int, headers: [String: String], body: [UInt8]) {
    self.status = status
    self.headers = headers
    self.body = body
  }
}

public enum TransportFailure: Error, Equatable, Sendable { case cancelled, timedOut, failed }

/// THE PORT over the network. The real one is `URLSessionTransport`; a test injects its own. An implementation must honour task
/// cancellation (URLSession does): the client races the call against its deadline, and a call that ignores cancellation holds
/// the answer back until it returns.
public protocol Transport: Sendable {
  func send(_ request: HTTPRequest) async throws(TransportFailure) -> HTTPResponse
}
