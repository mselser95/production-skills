import DesignTokens
import Testing

@testable import Presentation

@Suite("Button contract")
struct ButtonTests {
  @Test(arguments: ButtonVariant.allCases, ButtonSize.allCases)
  func everyVariantAndSizeHasAStyleFromTokens(variant: ButtonVariant, size: ButtonSize) {
    let state = ButtonViewState(label: "Go", variant: variant, size: size, identifier: "x")
    #expect(state.isEnabled && !state.isBusy && !state.showsSpinner && !state.isInert)
    #expect(state.style(.light).minHeight > 0)
    #expect(state.a11y.traits == [.button])
  }

  @Test func sizesGrow() {
    let heights = ButtonSize.allCases.map { ButtonViewState(label: "Go", size: $0, identifier: "x").style(.light).minHeight }
    #expect(heights == heights.sorted())
    #expect(Set(heights).count == 4)
  }

  @Test(arguments: ButtonVariant.allCases, [false, true])
  func whileLoadingTheControlIsBusyAndInertWhateverTheCallerPassed(variant: ButtonVariant, disabled: Bool) {
    let state = ButtonViewState(label: "Go", variant: variant, loading: true, disabled: disabled, identifier: "x")
    #expect(state.isBusy)
    #expect(state.showsSpinner)
    #expect(!state.isEnabled && state.isInert)
    #expect(state.a11y.value == "Busy")
    #expect(state.a11y.traits.contains(.notEnabled))
  }

  @Test func disabledIsInertAndNotBusy() {
    let state = ButtonViewState(label: "Go", disabled: true, identifier: "x")
    #expect(!state.isEnabled && !state.isBusy && !state.showsSpinner)
    #expect(state.a11y.value == "")
    #expect(state.a11y.traits == [.button, .notEnabled])
  }

  @Test(arguments: Appearance.allCases)
  func theLoadingLookIsTheEnabledLookAndTheDisabledLookIsDifferent(appearance: Appearance) {
    let enabled = ButtonViewState(label: "Go", identifier: "x").style(appearance)
    #expect(ButtonViewState(label: "Go", loading: true, identifier: "x").style(appearance) == enabled)
    #expect(ButtonViewState(label: "Go", disabled: true, identifier: "x").style(appearance) != enabled)
  }

  @Test(arguments: Appearance.allCases)
  func variantsLookDifferent(appearance: Appearance) {
    let looks = ButtonVariant.allCases.map {
      ButtonViewState(label: "Go", variant: $0, identifier: "x").style(appearance).background.hex
    }
    #expect(Set(looks).count == 3)
  }

  @Test func theTwoThemesDrawDifferently() {
    for variant in ButtonVariant.allCases {
      let state = ButtonViewState(label: "Go", variant: variant, identifier: "x")
      #expect(state.style(.light) != state.style(.dark))
    }
  }

  @Test func theStyleTakesItsColoursFromTheThemeItIsAskedFor() {
    let primary = ButtonViewState(label: "Go", variant: .primary, identifier: "x")
    #expect(primary.style(.dark).background == Tokens.Dark.actionPrimaryDefault)
    #expect(primary.style(.light).background == Tokens.Light.actionPrimaryDefault)
    #expect(primary.style(.dark).foreground == Tokens.Dark.textOnAction)
    let secondary = ButtonViewState(label: "Go", variant: .secondary, identifier: "x")
    #expect(secondary.style(.dark).foreground == Tokens.Dark.textPrimary)
    #expect(secondary.style(.dark).border == Tokens.Dark.borderDefault)
    #expect(ButtonViewState(label: "Go", disabled: true, identifier: "x").style(.dark).foreground == Tokens.Dark.textDisabled)
  }
}
