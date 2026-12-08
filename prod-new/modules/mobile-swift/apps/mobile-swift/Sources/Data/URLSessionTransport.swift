import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// `Transport` over `URLSession`, ephemeral (no cookie jar, no disk cache, no credential store), redirects refused.
/// `FoundationNetworking` carries the same API on Linux, which is what the tests run against, with a `URLProtocol` as the server.
public struct URLSessionTransport: Transport {
  private let session: URLSession

  public init(protocolClasses: [AnyClass]? = nil) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.httpShouldSetCookies = false
    configuration.urlCredentialStorage = nil
    if let protocolClasses { configuration.protocolClasses = protocolClasses }
    self.session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
  }

  public func send(_ request: HTTPRequest) async throws(TransportFailure) -> HTTPResponse {
    var urlRequest = URLRequest(url: request.url)
    urlRequest.httpMethod = request.method
    for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
    if let body = request.body { urlRequest.httpBody = Data(body) }
    let seconds = request.timeout.components.seconds
    urlRequest.timeoutInterval = TimeInterval(max(seconds, 1))
    do {
      let (data, response) = try await session.data(for: urlRequest)
      guard let http = response as? HTTPURLResponse else { throw TransportFailure.failed }
      var headers: [String: String] = [:]
      for (key, value) in http.allHeaderFields {
        if let name = key as? String, let text = value as? String { headers[name.lowercased()] = text }
      }
      return HTTPResponse(status: http.statusCode, headers: headers, body: [UInt8](data))
    } catch let failure as TransportFailure {
      throw failure
    } catch is CancellationError {
      throw TransportFailure.cancelled
    } catch let error as URLError {
      switch error.code {
      case .cancelled: throw TransportFailure.cancelled
      case .timedOut: throw TransportFailure.timedOut
      default: throw TransportFailure.failed
      }
    } catch {
      throw TransportFailure.failed
    }
  }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
