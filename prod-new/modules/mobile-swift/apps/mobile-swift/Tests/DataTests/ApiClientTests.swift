import Core
import Foundation
import Testing

@testable import Data

@Suite("ApiClient")
struct ApiClientTests {
  @Test func buildsTheRequestAndDecodesTheRecordedAnswer() async throws {
    let transport = ScriptedTransport([.respond(json(200, Fixtures.account200))])
    let result = await AccountApi(client: client(transport)).account(id: 4821)
    let account = try result.get()
    #expect(account.id == 4821)
    #expect(account.displayName == "Operating account")
    #expect(account.balance == Money(amount: "1234567.8900", currency: "EUR"))
    #expect(account.updatedAt == "2026-11-24T09:14:06.512Z")
    let sent = await transport.requests
    #expect(sent.count == 1)
    #expect(sent[0].method == "GET")
    #expect(sent[0].url.absoluteString == "https://api.example.test/v1/accounts/4821")
    #expect(sent[0].headers == ["accept": "application/json"])
    #expect(sent[0].body == nil)
  }

  @Test func aTrailingSlashOnTheBaseIsNormalised() async throws {
    let transport = ScriptedTransport([.respond(json(200, Fixtures.account200))])
    _ = await AccountApi(client: client(transport, base: "https://api.example.test/v1/")).account(id: 7)
    #expect(await transport.requests.first?.url.absoluteString == "https://api.example.test/v1/accounts/7")
  }

  @Test func sendsTheBearerFromTheStorePortAndNothingElse() async {
    let transport = ScriptedTransport([.respond(json(200, Fixtures.account200))])
    _ = await AccountApi(client: client(transport, tokens: MemoryTokens("abc.def-123"))).account(id: 1)
    #expect(await transport.requests.first?.headers["authorization"] == "Bearer abc.def-123")
  }

  @Test func aTokenThatCouldSplitAHeaderIsRefusedBeforeAnythingIsSent() async {
    let transport = ScriptedTransport([])
    let result = await AccountApi(client: client(transport, tokens: MemoryTokens("a\r\nX-Evil: 1"))).account(id: 1)
    #expect(result == .failure(.request(endpoint: "GET /accounts/{accountId}", reason: .badCredential)))
    #expect(await transport.requests.isEmpty)
  }

  @Test(arguments: [
    "http://api.example.test", "ftp://x.test", "https://", "https://u:p@api.example.test", "https://api.example.test?x=1",
    "https://api.example.test#f", "", "api.example.test",
  ])
  func refusesABadBaseBeforeAnythingIsSent(base: String) async {
    let transport = ScriptedTransport([])
    let result = await AccountApi(client: client(transport, base: base)).account(id: 1)
    #expect(result == .failure(.request(endpoint: "GET /accounts/{accountId}", reason: .badBaseUrl)))
    #expect(ApiClient.isValidBaseURL(base) == false)
    #expect(await transport.requests.isEmpty)
  }

  @Test(arguments: [0, -1, Int.min])
  func refusesABadId(id: Int) async {
    let transport = ScriptedTransport([])
    let result = await AccountApi(client: client(transport)).account(id: id)
    #expect(result == .failure(.request(endpoint: "GET /accounts/{accountId}", reason: .badPathParam)))
    #expect(await transport.requests.isEmpty)
  }

  @Test func refusesAnUnusableTimeout() async {
    let transport = ScriptedTransport([])
    let result = await AccountApi(client: client(transport, timeout: .zero)).account(id: 1)
    #expect(result == .failure(.request(endpoint: "GET /accounts/{accountId}", reason: .badTimeout)))
  }

  @Test func aGoodBaseIsAccepted() {
    #expect(ApiClient.isValidBaseURL("https://api.example.test"))
    #expect(ApiClient.isValidBaseURL("https://api.example.test:8443/v1/"))
  }
}

@Suite("ApiClient responses")
struct ResponseTests {
  private func run(_ response: HTTPResponse) async -> Result<Account, ApiError> {
    await AccountApi(client: client(ScriptedTransport([.respond(response)]))).account(id: 4821)
  }

  private let endpoint = "GET /accounts/{accountId}"

  @Test func a404IsAnHttpErrorAndItsBodyIsNotData() async {
    #expect(
      await run(json(404, Fixtures.account404, requestId: "req-5e20ab9917cd"))
        == .failure(.http(endpoint: endpoint, requestId: "req-5e20ab9917cd", status: 404)))
  }

  @Test func a502HtmlPageIsAnHttpErrorNotABodyError() async {
    let result = await run(json(502, Fixtures.account502, type: "text/html; charset=utf-8", requestId: "req-a14c6d03e7b2"))
    #expect(result == .failure(.http(endpoint: endpoint, requestId: "req-a14c6d03e7b2", status: 502)))
  }

  @Test func anyOther2xxIsRefused() async {
    #expect(
      await run(json(201, Fixtures.account200)) == .failure(.http(endpoint: endpoint, requestId: "req-7f3a9c2e41b8", status: 201))
    )
    #expect(await run(json(204, "")) == .failure(.http(endpoint: endpoint, requestId: "req-7f3a9c2e41b8", status: 204)))
  }

  @Test func theRequestIdIsEchoedOnlyWhenItIsAPlainToken() async {
    #expect(
      await run(json(500, "", requestId: "bad id\nwith newline"))
        == .failure(.http(endpoint: endpoint, requestId: nil, status: 500)))
    #expect(
      await run(json(500, "", requestId: String(repeating: "a", count: 65)))
        == .failure(.http(endpoint: endpoint, requestId: nil, status: 500)))
    #expect(await run(json(500, "", requestId: nil)) == .failure(.http(endpoint: endpoint, requestId: nil, status: 500)))
  }

  @Test func aBodyOverTheCapIsTypedAndNotParsed() async {
    let small = AccountApi(client: client(ScriptedTransport([.respond(json(200, Fixtures.account200))]), maxBody: 10))
    #expect(await small.account(id: 1) == .failure(.body(endpoint: endpoint, requestId: "req-7f3a9c2e41b8", reason: .tooLarge)))
    let exact = Fixtures.account200.utf8.count
    let fits = AccountApi(client: client(ScriptedTransport([.respond(json(200, Fixtures.account200))]), maxBody: exact))
    #expect((try? await fits.account(id: 1).get()) != nil)
    let over = AccountApi(client: client(ScriptedTransport([.respond(json(200, Fixtures.account200))]), maxBody: exact - 1))
    #expect(await over.account(id: 1) == .failure(.body(endpoint: endpoint, requestId: "req-7f3a9c2e41b8", reason: .tooLarge)))
  }

  @Test func theWrongContentTypeIsABodyError() async {
    #expect(
      await run(json(200, Fixtures.account200, type: "text/html"))
        == .failure(.body(endpoint: endpoint, requestId: "req-7f3a9c2e41b8", reason: .contentType)))
    #expect(
      await run(json(200, Fixtures.account200, type: "application/jsonx"))
        == .failure(.body(endpoint: endpoint, requestId: "req-7f3a9c2e41b8", reason: .contentType)))
  }

  @Test func anEmptyBodyAndATruncatedBody() async {
    #expect(await run(json(200, "")) == .failure(.body(endpoint: endpoint, requestId: "req-7f3a9c2e41b8", reason: .empty)))
    let truncated = String(Fixtures.account200.prefix(40))
    #expect(
      await run(json(200, truncated)) == .failure(.body(endpoint: endpoint, requestId: "req-7f3a9c2e41b8", reason: .invalidJson)))
  }

  @Test func theErrorNeverCarriesAValueFromTheBody() async {
    let leaky = Fixtures.account200.replacingOccurrences(of: "\"id\": 4821", with: "\"id\": \"Operating account\"")
    let result = await run(json(200, leaky))
    guard case .failure(let error) = result else { Issue.record("expected a failure"); return }
    #expect("\(error)".contains("Operating") == false)
    #expect(error == .schema(endpoint: endpoint, requestId: "req-7f3a9c2e41b8", issues: [SchemaIssue(path: "$.id", code: .type)]))
  }
}

@Suite("Account schema")
struct SchemaTests {
  private func validate(_ text: String) -> Result<Account, SchemaIssues> {
    guard let value = JSONParser.parse(Array(text.utf8)) else {
      return .failure(SchemaIssues([SchemaIssue(path: "parse", code: .other)]))
    }
    return AccountSchema.validate(value)
  }

  private func mutate(_ from: String, _ to: String) -> Result<Account, SchemaIssues> {
    let changed = Fixtures.account200.replacingOccurrences(of: from, with: to)
    precondition(changed != Fixtures.account200, "the mutation did not apply")
    return validate(changed)
  }

  @Test func theRecordedAnswerPasses() {
    #expect((try? validate(Fixtures.account200).get()) != nil)
  }

  @Test(arguments: [
    ("\"id\": 4821", "\"id\": \"4821\"", "$.id", IssueCode.type), ("\"id\": 4821", "\"id\": 0", "$.id", .range),
    ("\"id\": 4821", "\"id\": 1.5", "$.id", .type), ("\"id\": 4821", "\"id\": null", "$.id", .type),
    ("\"displayName\": \"Operating account\"", "\"displayName\": \"\"", "$.displayName", .range),
    ("\"displayName\": \"Operating account\"", "\"displayName\": 5", "$.displayName", .type),
    ("\"1234567.8900\"", "\"1,234.5\"", "$.balance.amount", .format),
    ("\"1234567.8900\"", "1234567.89", "$.balance.amount", .type),
    ("\"EUR\"", "\"eur\"", "$.balance.currency", .format),
    ("\"2026-11-24T09:14:06.512Z\"", "\"2026-02-30T09:14:06Z\"", "$.updatedAt", .format),
    ("\"2026-11-24T09:14:06.512Z\"", "\"2026-11-24T09:14:06+01:00\"", "$.updatedAt", .format),
    ("\"2026-11-24T09:14:06.512Z\"", "1", "$.updatedAt", .type),
  ])
  func eachBadFieldIsOneIssue(from: String, to: String, path: String, code: IssueCode) {
    #expect(mutate(from, to) == .failure(SchemaIssues([SchemaIssue(path: path, code: code)])))
  }

  @Test(arguments: ["1.0", "1e0", "1E2", "4821.0", "-0", "0.0"])
  func anIntegerFieldRefusesAnyNumberWrittenAsAFloat(number: String) {
    let text = Fixtures.account200.replacingOccurrences(of: "4821", with: number)
    guard case .failure(let issues) = validate(text) else { Issue.record("accepted \(number)"); return }
    #expect(issues.list.first?.path == "$.id")
  }

  @Test func aDuplicateKeyIsRefusedAnywhere() {
    #expect(JSONParser.parse(Array("{\"a\": 1, \"a\": 2}".utf8)) == nil)
    let nested = Fixtures.account200.replacingOccurrences(
      of: "\"currency\": \"EUR\"", with: "\"currency\": \"EUR\", \"currency\": \"USD\"")
    #expect(JSONParser.parse(Array(nested.utf8)) == nil)
  }

  @Test(arguments: [
    "{\"a\":1} x", "\u{FEFF}{}", "{\"a\":1,}", "[1,]", "{'a':1}", "{\"a\":01}", "{\"a\":.5}", "{\"a\":1.}", "{\"a\":+1}",
    "\"\u{0001}\"", "\"\\ud800\"", "\"\\udc00\"", "nul", "", "  ", "{\"a\"}", "[1 2]", "NaN", "1e999",
  ])
  func theParserRefusesWhatJSONDecoderWouldFlatten(text: String) {
    #expect(JSONParser.parse(Array(text.utf8)) == nil)
  }

  @Test func theParserReadsTheRestOfJSON() {
    #expect(
      JSONParser.parse(Array(" {\"a\": [1, -2, 3.5, 1e2, true, false, null, \"x\\n\\u00e9\\ud83d\\ude00\"]} ".utf8))
        == .object([
          "a": .array([
            .int(1), .int(-2), .double(3.5), .double(100), .bool(true), .bool(false), .null, .string("x\n\u{e9}\u{1F600}"),
          ])
        ]))
    #expect(
      JSONParser.parse(Array(String(repeating: "[", count: 33).utf8) + Array(String(repeating: "]", count: 33).utf8)) == nil)
    #expect(
      JSONParser.parse(Array(String(repeating: "[", count: 32).utf8) + Array(String(repeating: "]", count: 32).utf8)) != nil)
  }

  @Test func unknownAndMissingKeys() {
    #expect(
      mutate("\"id\": 4821,", "\"id\": 4821, \"extra\": 1,")
        == .failure(SchemaIssues([SchemaIssue(path: "$.extra", code: .unknownKey)])))
    #expect(
      mutate("{ \"amount\": \"1234567.8900\", \"currency\": \"EUR\" }", "{ \"amount\": \"1\", \"currency\": \"EUR\", \"x\": 1 }")
        == .failure(SchemaIssues([SchemaIssue(path: "$.balance.x", code: .unknownKey)])))
    #expect(
      validate("{}")
        == .failure(
          SchemaIssues([
            SchemaIssue(path: "$.id", code: .other), SchemaIssue(path: "$.displayName", code: .other),
            SchemaIssue(path: "$.balance", code: .other), SchemaIssue(path: "$.updatedAt", code: .other),
          ])))
    #expect(validate("[]") == .failure(SchemaIssues([SchemaIssue(path: "$", code: .type)])))
    #expect(validate("null") == .failure(SchemaIssues([SchemaIssue(path: "$", code: .type)])))
  }

  @Test func issuesAreCapped() {
    let keys = (0..<50).map { "\"k\($0)\": 1" }.joined(separator: ",")
    guard case .failure(let issues) = validate("{" + keys + "}") else { Issue.record("expected a failure"); return }
    #expect(issues.list.count == AccountSchema.maxIssues)
  }

  @Test(arguments: ["2024-02-29T00:00:00Z", "2026-12-31T23:59:59.123456789Z", "2026-01-01T00:00:00.0Z"])
  func timestampsThatPass(text: String) { #expect(Timestamp.isValid(text)) }

  @Test(arguments: [
    "2023-02-29T00:00:00Z", "2026-13-01T00:00:00Z", "2026-00-10T00:00:00Z", "2026-01-01T24:00:00Z", "2026-01-01T00:60:00Z",
    "2026-01-01T00:00:60Z", "2026-01-01T00:00:00", "2026-01-01 00:00:00Z", "2026-01-01T00:00:00.Z",
    "2026-01-01T00:00:00.1234567890Z", "26-01-01T00:00:00Z", "",
  ])
  func timestampsThatFail(text: String) { #expect(!Timestamp.isValid(text)) }
}

@Suite("ApiClient deadline and cancellation")
struct TimeoutTests {
  @Test func aTransportThatNeverAnswersTimesOutOnTime() async {
    let start = ContinuousClock.now
    let result = await AccountApi(client: client(ScriptedTransport([.hang]), timeout: .milliseconds(100))).account(id: 1)
    #expect(result == .failure(.network(endpoint: "GET /accounts/{accountId}", reason: .timeout)))
    #expect(ContinuousClock.now - start < .seconds(5))
  }

  @Test func theCallersCancellationIsAnAbort() async {
    let api = AccountApi(client: client(ScriptedTransport([.hang]), timeout: .seconds(30)))
    let task = Task { await api.account(id: 1) }
    try? await Task.sleep(for: .milliseconds(50))
    task.cancel()
    #expect(await task.value == .failure(.network(endpoint: "GET /accounts/{accountId}", reason: .abort)))
  }

  @Test func aCallerThatIsAlreadyCancelledSendsNothing() async {
    let transport = ScriptedTransport([.respond(json(200, Fixtures.account200))])
    let api = AccountApi(client: client(transport))
    let task = Task {
      try? await Task.sleep(for: .seconds(3600))
      return await api.account(id: 1)
    }
    task.cancel()
    #expect(await task.value == .failure(.network(endpoint: "GET /accounts/{accountId}", reason: .abort)))
    #expect(await transport.requests.isEmpty)
  }

  @Test(arguments: [(TransportFailure.failed, NetworkReason.failed), (.timedOut, .timeout), (.cancelled, .abort)])
  func transportFailuresMapToTypedReasons(failure: TransportFailure, reason: NetworkReason) async {
    let result = await AccountApi(client: client(ScriptedTransport([.fail(failure)]))).account(id: 1)
    #expect(result == .failure(.network(endpoint: "GET /accounts/{accountId}", reason: reason)))
  }
}
