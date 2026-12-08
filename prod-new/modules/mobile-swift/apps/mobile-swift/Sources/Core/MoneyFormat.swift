/// Formats a decimal STRING as money, en-US style, by string arithmetic only (no `Double`, no `Decimal`, no locale database):
/// "1234567.8900" EUR -> "€1,234,567.89"; "-0.05" USD -> "-$0.05"; "0" JPY -> "¥0".
public enum MoneyFormat {
  public static let placeholder = "—"

  /// Currencies with another number of fraction digits than two.
  static let fractionDigits: [String: Int] = ["JPY": 0, "KRW": 0, "BHD": 3, "KWD": 3]
  static let symbols: [String: String] = ["EUR": "€", "USD": "$", "GBP": "£", "JPY": "¥"]

  /// `nil` when the amount is not in the decimal grammar or the currency is not a code.
  public static func format(_ money: Money) -> String? {
    guard DecimalGrammar.isValid(money.amount), DecimalGrammar.isCurrency(money.currency) else { return nil }
    let digits = fractionDigits[money.currency] ?? 2
    var text = money.amount
    let negative = text.hasPrefix("-")
    if negative { text.removeFirst() }
    let parts = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
    var integer = Array(parts[0].utf8)
    var fraction = parts.count > 1 ? Array(parts[1].utf8) : []
    // Round half away from zero on the digit string.
    let roundUp = fraction.count > digits && fraction[digits] >= UInt8(ascii: "5")
    fraction = Array(fraction.prefix(digits))
    while fraction.count < digits { fraction.append(UInt8(ascii: "0")) }
    if roundUp {
      var carry = true
      var all = integer + fraction
      var i = all.count - 1
      while carry && i >= 0 {
        if all[i] == UInt8(ascii: "9") {
          all[i] = UInt8(ascii: "0")
          i -= 1
        } else {
          all[i] += 1
          carry = false
        }
      }
      if carry { all.insert(UInt8(ascii: "1"), at: 0) }
      integer = Array(all.prefix(all.count - digits))
      fraction = Array(all.suffix(digits))
    }
    let allZero = (integer + fraction).allSatisfy { $0 == UInt8(ascii: "0") }
    let sign = (negative && !allZero) ? "-" : ""
    let symbol = symbols[money.currency] ?? (money.currency + "\u{00A0}")
    var body = group(integer)
    if digits > 0 { body += "." + String(decoding: fraction, as: UTF8.self) }
    return sign + symbol + body
  }

  public static func orPlaceholder(_ money: Money) -> String { format(money) ?? placeholder }

  static func group(_ digits: [UInt8]) -> String {
    var out: [UInt8] = []
    for (i, d) in digits.enumerated() {
      if i > 0 && (digits.count - i) % 3 == 0 { out.append(UInt8(ascii: ",")) }
      out.append(d)
    }
    return String(decoding: out, as: UTF8.self)
  }
}
