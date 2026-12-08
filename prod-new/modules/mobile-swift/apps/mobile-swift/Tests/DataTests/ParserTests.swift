import Core
import Foundation
import Testing

@testable import Data

@Suite("JSON parser, strictness")
struct ParserTests {
  private func parse(_ text: String) -> JSONValue? { JSONParser.parse(Array(text.utf8)) }

  @Test func integersAtAndBeyondTheIntRange() {
    #expect(parse("9223372036854775807") == .int(Int.max))
    #expect(parse("-9223372036854775808") == .int(Int.min))
    // one past: never wrapped, never an .int; it becomes a double, which an integer field refuses (typed `type` issue)
    #expect(parse("9223372036854775808") == .double(9_223_372_036_854_775_808))
    if case .double(let d)? = parse("-9223372036854775809") { #expect(d < -9.2e18) } else { Issue.record("expected a double") }
    let text = Fixtures.account200.replacingOccurrences(of: "4821", with: "9223372036854775808")
    guard let value = parse(text), case .failure(let issues) = AccountSchema.validate(value) else {
      Issue.record("an id beyond Int must be refused")
      return
    }
    #expect(issues.list == [SchemaIssue(path: "$.id", code: .type)])
  }

  @Test func rawInvalidUTF8InsideAStringIsRefused() {
    #expect(JSONParser.parse([0x22, 0xFF, 0x22]) == nil)
    #expect(JSONParser.parse([0x22, 0xC3, 0x28, 0x22]) == nil)
    #expect(JSONParser.parse([0x22, 0xE2, 0x82, 0x22]) == nil)
    #expect(JSONParser.parse([0x22, 0xC3, 0xA9, 0x22]) == .string("é"))
  }

  @Test func surrogateEdgeCases() {
    #expect(parse("\"\\ud800A\"") == nil)
    #expect(parse("\"\\ud800\\u0041\"") == nil)
    #expect(parse("\"\\ud800\"") == nil)
    #expect(parse("\"\\udc00\\ud800\"") == nil)
    #expect(parse("\"\\ud83d\\ude00\"") == .string("\u{1F600}"))
  }

  @Test func keysEqualOnlyAfterUnescapingAreDuplicates() {
    #expect(parse("{\"a\":1,\"\\u0061\":2}") == nil)
    #expect(parse("{\"\\u0061\":1,\"a\":2}") == nil)
    #expect(parse("{\"a\":1,\"b\":2}") != nil)
  }

  @Test func keysEqualOnlyByUnicodeCanonicalEquivalenceAreDuplicatesToo() {
    // Swift string equality treats U+00E9 and "e" + U+0301 as the same key: stricter than most parsers, and documented.
    #expect(parse("{\"\u{00E9}\":1,\"e\u{0301}\":2}") == nil)
  }

  @Test(arguments: ["-", "1e", "-01", "1e+", "--1", "0x10", "1.e3", "-.5", "+1", "01", "00", "1.5.5"])
  func malformedNumbers(text: String) {
    #expect(parse(text) == nil)
  }

  @Test func aOneMebibyteBodyParsesFastAndExactly() {
    var body = "["
    var i = 0
    while body.utf8.count < 1_048_000 {
      body += "{\"id\":\(i),\"name\":\"item-\(i)\",\"v\":[1,2.5,null,true]},"
      i += 1
    }
    body += "0]"
    let bytes = Array(body.utf8)
    #expect(bytes.count > 1_000_000 && bytes.count <= 1_048_576)
    let start = ContinuousClock.now
    let parsed = JSONParser.parse(bytes)
    let elapsed = ContinuousClock.now - start
    guard case .array(let items)? = parsed else {
      Issue.record("a 1 MiB array did not parse")
      return
    }
    #expect(items.count == i + 1)
    #expect(elapsed < .seconds(5), "took \(elapsed)")
  }
}
