import Testing

@testable import DesignTokens

@Suite("Tokens")
struct TokensTests {
  @Test func colourComponents() {
    let blue = TokenColor(hex: 0x0000FF)
    #expect(blue.red == 0 && blue.green == 0 && blue.blue == 1)
    let grey = TokenColor(hex: 0x808080)
    #expect(abs(grey.red - 128.0 / 255.0) < 1e-12)
  }

  @Test func rawValuesOfTheTokensTheButtonUses() {
    #expect(Tokens.ControlHeight.md == 40)
    #expect(Tokens.Space.inlineMd == 16)
    #expect(Tokens.Light.actionPrimaryDefault.hex == 0x2559C4)
  }
}
