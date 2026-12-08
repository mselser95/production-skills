import Testing

@testable import Core

@Suite("MoneyFormat")
struct MoneyTests {
  @Test(arguments: [
    ("1234567.8900", "EUR", "€1,234,567.89"), ("0", "EUR", "€0.00"), ("-0.05", "USD", "-$0.05"), ("0", "JPY", "¥0"),
    ("1000", "JPY", "¥1,000"), ("0.005", "USD", "$0.01"), ("0.004", "USD", "$0.00"), ("-0.004", "USD", "$0.00"),
    ("999.995", "USD", "$1,000.00"), ("99.5", "JPY", "¥100"), ("1.5", "GBP", "£1.50"), ("12.3456", "KWD", "KWD\u{00A0}12.346"),
    ("123", "CHF", "CHF\u{00A0}123.00"), ("100000", "USD", "$100,000.00"), ("999999.999", "USD", "$1,000,000.00"),
  ])
  func formats(amount: String, currency: String, expected: String) {
    #expect(MoneyFormat.format(Money(amount: amount, currency: currency)) == expected)
  }

  @Test(arguments: ["", "-", "01", "1.", ".5", "1e3", "+1", " 1", "1,5", "--1", "١٢", "NaN", "-.5"])
  func refusesBadAmounts(amount: String) {
    #expect(DecimalGrammar.isValid(amount) == false)
    #expect(MoneyFormat.orPlaceholder(Money(amount: amount, currency: "EUR")) == MoneyFormat.placeholder)
  }

  @Test func decimalLimits() {
    #expect(DecimalGrammar.isValid(String(repeating: "1", count: 128)))
    #expect(!DecimalGrammar.isValid(String(repeating: "1", count: 129)))
    #expect(DecimalGrammar.isValid("0.0"))
    #expect(DecimalGrammar.isValid("-0"))
  }

  @Test(arguments: ["eur", "EU", "EURO", "E1R", ""])
  func refusesBadCurrency(code: String) {
    #expect(!DecimalGrammar.isCurrency(code))
    #expect(MoneyFormat.format(Money(amount: "1", currency: code)) == nil)
  }
}
