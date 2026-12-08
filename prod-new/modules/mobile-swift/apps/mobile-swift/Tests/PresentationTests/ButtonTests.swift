import Testing

@testable import Presentation

@Suite("Button contract")
struct ButtonTests {
  @Test(arguments: ButtonVariant.allCases, ButtonSize.allCases)
  func everyVariantAndSizeHasAStyleFromTokens(variant: ButtonVariant, size: ButtonSize) {
    let state = ButtonViewState(label: "Go", variant: variant, size: size, identifier: "x")
    #expect(state.isEnabled && !state.isBusy && !state.showsSpinner)
    #expect(state.style.minHeight > 0)
    #expect(state.a11y.traits == [.button])
  }

  @Test func sizesGrow() {
    let heights = ButtonSize.allCases.map { ButtonViewState(label: "Go", size: $0, identifier: "x").style.minHeight }
    #expect(heights == heights.sorted())
    #expect(Set(heights).count == 4)
  }

  @Test(arguments: ButtonVariant.allCases, [false, true])
  func whileLoadingTheControlIsBusyAndInertWhateverTheCallerPassed(variant: ButtonVariant, disabled: Bool) {
    let state = ButtonViewState(label: "Go", variant: variant, loading: true, disabled: disabled, identifier: "x")
    #expect(state.isBusy)
    #expect(state.showsSpinner)
    #expect(!state.isEnabled)
    #expect(state.a11y.value == "Busy")
    #expect(state.a11y.traits.contains(.notEnabled))
  }

  @Test func disabledIsInertAndNotBusy() {
    let state = ButtonViewState(label: "Go", disabled: true, identifier: "x")
    #expect(!state.isEnabled && !state.isBusy && !state.showsSpinner)
    #expect(state.a11y.value == "")
    #expect(state.a11y.traits == [.button, .notEnabled])
  }

  @Test func theLoadingLookIsTheEnabledLookAndTheDisabledLookIsDifferent() {
    let enabled = ButtonViewState(label: "Go", identifier: "x").style
    #expect(ButtonViewState(label: "Go", loading: true, identifier: "x").style == enabled)
    #expect(ButtonViewState(label: "Go", disabled: true, identifier: "x").style != enabled)
  }

  @Test func variantsLookDifferent() {
    let looks = ButtonVariant.allCases.map { ButtonViewState(label: "Go", variant: $0, identifier: "x").style.background.hex }
    #expect(Set(looks).count == 3)
  }
}
