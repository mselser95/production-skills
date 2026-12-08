import Core

/// The STRICT schema of `GET /accounts/{id}`: an unknown key, a missing key and a wrong type are each an issue; money stays a
/// decimal string; the id is a positive integer; the timestamp is a UTC ISO 8601 string and stays a string.
struct SchemaIssues: Error, Equatable, Sendable {
  let list: [SchemaIssue]
  init(_ list: [SchemaIssue]) { self.list = list }
}

enum AccountSchema {
  static let maxIssues = 20

  static func validate(_ value: JSONValue) -> Result<Account, SchemaIssues> {
    var issues: [SchemaIssue] = []
    func add(_ path: String, _ code: IssueCode) {
      if issues.count < maxIssues { issues.append(SchemaIssue(path: path, code: code)) }
    }
    guard case .object(let root) = value else { return .failure(SchemaIssues([SchemaIssue(path: "$", code: .type)])) }
    for key in root.keys.sorted() where !["id", "displayName", "balance", "updatedAt"].contains(key) {
      add("$." + key, .unknownKey)
    }
    var id = 0
    switch root["id"] {
    case .int(let n)?:
      if n > 0 { id = n } else { add("$.id", .range) }
    case nil: add("$.id", .other)
    default: add("$.id", .type)
    }
    var name = ""
    switch root["displayName"] {
    case .string(let s)?:
      if s.isEmpty || s.count > 200 { add("$.displayName", .range) } else { name = s }
    case nil: add("$.displayName", .other)
    default: add("$.displayName", .type)
    }
    var amount = ""
    var currency = ""
    switch root["balance"] {
    case .object(let balance)?:
      for key in balance.keys.sorted() where key != "amount" && key != "currency" { add("$.balance." + key, .unknownKey) }
      switch balance["amount"] {
      case .string(let s)?:
        if DecimalGrammar.isValid(s) { amount = s } else { add("$.balance.amount", .format) }
      case nil: add("$.balance.amount", .other)
      default: add("$.balance.amount", .type)
      }
      switch balance["currency"] {
      case .string(let s)?:
        if DecimalGrammar.isCurrency(s) { currency = s } else { add("$.balance.currency", .format) }
      case nil: add("$.balance.currency", .other)
      default: add("$.balance.currency", .type)
      }
    case nil: add("$.balance", .other)
    default: add("$.balance", .type)
    }
    var updatedAt = ""
    switch root["updatedAt"] {
    case .string(let s)?:
      if Timestamp.isValid(s) { updatedAt = s } else { add("$.updatedAt", .format) }
    case nil: add("$.updatedAt", .other)
    default: add("$.updatedAt", .type)
    }
    guard issues.isEmpty else { return .failure(SchemaIssues(issues)) }
    return .success(Account(id: id, displayName: name, balance: Money(amount: amount, currency: currency), updatedAt: updatedAt))
  }
}

enum Timestamp {
  /// `YYYY-MM-DDTHH:MM:SS` with an optional fraction of 1 to 9 digits, then `Z`. Calendar ranges are checked (leap years too).
  static func isValid(_ text: String) -> Bool {
    let b = Array(text.utf8)
    guard b.count >= 20 else { return false }
    func num(_ from: Int, _ count: Int) -> Int? {
      var n = 0
      for i in from..<(from + count) {
        guard DecimalGrammar.isDigit(b[i]) else { return nil }
        n = n * 10 + Int(b[i] - UInt8(ascii: "0"))
      }
      return n
    }
    guard b[4] == UInt8(ascii: "-"), b[7] == UInt8(ascii: "-"), b[10] == UInt8(ascii: "T"),
      b[13] == UInt8(ascii: ":"), b[16] == UInt8(ascii: ":"), b[b.count - 1] == UInt8(ascii: "Z"),
      let year = num(0, 4), let month = num(5, 2), let day = num(8, 2),
      let hour = num(11, 2), let minute = num(14, 2), let second = num(17, 2)
    else { return false }
    if b.count > 20 {
      guard b[19] == UInt8(ascii: "."), b.count >= 22, b.count <= 30 else { return false }
      for i in 20..<(b.count - 1) where !DecimalGrammar.isDigit(b[i]) { return false }
    } else if b[19] != UInt8(ascii: "Z") {
      return false
    }
    let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    guard month >= 1, month <= 12, day >= 1, day <= days[month - 1] else { return false }
    return hour <= 23 && minute <= 59 && second <= 59
  }
}
