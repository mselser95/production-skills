/// One account, as the API contract describes it (the same shape the web clients validate). Money stays a decimal STRING:
/// nothing in this package converts an amount to a binary floating-point number.
public struct Account: Equatable, Sendable {
  public let id: Int
  public let displayName: String
  public let balance: Money
  /// An ISO 8601 UTC timestamp, kept as the string the API sent.
  public let updatedAt: String

  public init(id: Int, displayName: String, balance: Money, updatedAt: String) {
    self.id = id
    self.displayName = displayName
    self.balance = balance
    self.updatedAt = updatedAt
  }
}

public struct Money: Equatable, Sendable {
  /// A decimal string in the shared grammar (see `DecimalGrammar`).
  public let amount: String
  /// An ISO 4217 style code: three capital ASCII letters.
  public let currency: String

  public init(amount: String, currency: String) {
    self.amount = amount
    self.currency = currency
  }
}

/// THE SHARED DECIMAL RULE with the web clients' `api-client` and `format` packages: an optional "-", an integer part with no
/// leading zero, an optional "." and at least one digit, ASCII only, at most `maxLength` characters.
public enum DecimalGrammar {
  public static let maxLength = 128

  public static func isValid(_ text: String) -> Bool {
    let bytes = Array(text.utf8)
    guard !bytes.isEmpty, bytes.count <= maxLength else { return false }
    var i = 0
    if bytes[i] == UInt8(ascii: "-") { i += 1 }
    let intStart = i
    while i < bytes.count, isDigit(bytes[i]) { i += 1 }
    let intLength = i - intStart
    guard intLength > 0 else { return false }
    if intLength > 1, bytes[intStart] == UInt8(ascii: "0") { return false }
    if i == bytes.count { return true }
    guard bytes[i] == UInt8(ascii: ".") else { return false }
    i += 1
    let fracStart = i
    while i < bytes.count, isDigit(bytes[i]) { i += 1 }
    return i == bytes.count && i > fracStart
  }

  public static func isCurrency(_ text: String) -> Bool {
    let bytes = Array(text.utf8)
    return bytes.count == 3 && bytes.allSatisfy { $0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z") }
  }

  public static func isDigit(_ b: UInt8) -> Bool { b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") }
}
