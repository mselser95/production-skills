import Core
import DesignTokens
import Foundation
import Testing

@testable import Presentation

/// WCAG contrast ratio of two sRGB colours (the formula the design system's contrast pairs use).
func contrast(_ a: TokenColor, _ b: TokenColor) -> Double {
  func channel(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
  func luminance(_ t: TokenColor) -> Double { 0.2126 * channel(t.red) + 0.7152 * channel(t.green) + 0.0722 * channel(t.blue) }
  let (hi, lo) = (max(luminance(a), luminance(b)), min(luminance(a), luminance(b)))
  return (hi + 0.05) / (lo + 0.05)
}

@Suite("Theme")
struct ThemeTests {
  @Test func everyRoleOfTheLightPaletteIsTheLightToken() {
    let p = Theme.palette(.light)
    #expect(p.actionPrimaryDefault == Tokens.Light.actionPrimaryDefault)
    #expect(p.actionPrimaryHover == Tokens.Light.actionPrimaryHover)
    #expect(p.actionPrimaryPressed == Tokens.Light.actionPrimaryPressed)
    #expect(p.actionPrimaryDisabled == Tokens.Light.actionPrimaryDisabled)
    #expect(p.actionSecondaryDefault == Tokens.Light.actionSecondaryDefault)
    #expect(p.actionSecondaryHover == Tokens.Light.actionSecondaryHover)
    #expect(p.actionSecondaryPressed == Tokens.Light.actionSecondaryPressed)
    #expect(p.actionSecondaryDisabled == Tokens.Light.actionSecondaryDisabled)
    #expect(p.actionDestructiveDefault == Tokens.Light.actionDestructiveDefault)
    #expect(p.actionDestructiveHover == Tokens.Light.actionDestructiveHover)
    #expect(p.actionDestructivePressed == Tokens.Light.actionDestructivePressed)
    #expect(p.actionDestructiveDisabled == Tokens.Light.actionDestructiveDisabled)
    #expect(p.textPrimary == Tokens.Light.textPrimary && p.textSecondary == Tokens.Light.textSecondary)
    #expect(p.textOnAction == Tokens.Light.textOnAction && p.textDisabled == Tokens.Light.textDisabled)
    #expect(p.textNegative == Tokens.Light.textNegative)
    #expect(p.borderDefault == Tokens.Light.borderDefault && p.borderFocus == Tokens.Light.borderFocus)
    #expect(p.surfacePage == Tokens.Light.surfacePage && p.surfaceRaised == Tokens.Light.surfaceRaised)
  }

  @Test func everyRoleOfTheDarkPaletteIsTheDarkToken() {
    let p = Theme.palette(.dark)
    #expect(p.actionPrimaryDefault == Tokens.Dark.actionPrimaryDefault)
    #expect(p.actionPrimaryHover == Tokens.Dark.actionPrimaryHover)
    #expect(p.actionPrimaryPressed == Tokens.Dark.actionPrimaryPressed)
    #expect(p.actionPrimaryDisabled == Tokens.Dark.actionPrimaryDisabled)
    #expect(p.actionSecondaryDefault == Tokens.Dark.actionSecondaryDefault)
    #expect(p.actionSecondaryHover == Tokens.Dark.actionSecondaryHover)
    #expect(p.actionSecondaryPressed == Tokens.Dark.actionSecondaryPressed)
    #expect(p.actionSecondaryDisabled == Tokens.Dark.actionSecondaryDisabled)
    #expect(p.actionDestructiveDefault == Tokens.Dark.actionDestructiveDefault)
    #expect(p.actionDestructiveHover == Tokens.Dark.actionDestructiveHover)
    #expect(p.actionDestructivePressed == Tokens.Dark.actionDestructivePressed)
    #expect(p.actionDestructiveDisabled == Tokens.Dark.actionDestructiveDisabled)
    #expect(p.textPrimary == Tokens.Dark.textPrimary && p.textSecondary == Tokens.Dark.textSecondary)
    #expect(p.textOnAction == Tokens.Dark.textOnAction && p.textDisabled == Tokens.Dark.textDisabled)
    #expect(p.textNegative == Tokens.Dark.textNegative)
    #expect(p.borderDefault == Tokens.Dark.borderDefault && p.borderFocus == Tokens.Dark.borderFocus)
    #expect(p.surfacePage == Tokens.Dark.surfacePage && p.surfaceRaised == Tokens.Dark.surfaceRaised)
  }

  @Test func theThemesDiffer() {
    #expect(Theme.palette(.light) != Theme.palette(.dark))
    #expect(Theme.palette(.light).surfacePage != Theme.palette(.dark).surfacePage)
  }

  /// The pairs a screen draws: body text on the page, button text on each action, in BOTH themes (the design system's own
  /// contrast pairs for these roles are 4.5 for body text).
  @Test(arguments: Appearance.allCases)
  func theDrawnPairsKeepTheirContrast(appearance: Appearance) {
    let p = Theme.palette(appearance)
    #expect(contrast(p.textPrimary, p.surfacePage) >= 4.5)
    #expect(contrast(p.textPrimary, p.surfaceRaised) >= 4.5)
    #expect(contrast(p.textOnAction, p.actionPrimaryDefault) >= 4.5)
    #expect(contrast(p.textOnAction, p.actionDestructiveDefault) >= 4.5)
    #expect(contrast(p.textPrimary, p.actionSecondaryDefault) >= 4.5)
  }

  @Test func theContrastHelperIsRight() {
    let black = TokenColor(hex: 0x000000)
    let white = TokenColor(hex: 0xFFFFFF)
    #expect(abs(contrast(black, white) - 21) < 0.01)
    #expect(abs(contrast(white, white) - 1) < 1e-9)
  }
}

@Suite("Announcements")
struct AnnouncementTests {
  private let offline = ApiError.network(endpoint: "e", reason: .failed)

  @Test func theFirstViewStateAnnouncesNothingThroughTheModelButTheMapperSaysTheTitle() {
    let loading = AccountViewMapper.map(.loading)
    #expect(AccountViewMapper.announcement(from: nil, to: loading) == Announcement(text: "Loading the account."))
  }

  @Test func eachKindHasItsAnnouncement() {
    let loading = AccountViewMapper.map(.loading)
    let ready = AccountViewMapper.map(.loaded(account))
    let failed = AccountViewMapper.map(.failed(offline))
    let empty = AccountViewMapper.map(.empty)
    #expect(AccountViewMapper.announcement(from: loading, to: ready) == Announcement(text: "Account loaded."))
    #expect(
      AccountViewMapper.announcement(from: loading, to: failed)
        == Announcement(text: "Cannot reach the server. Check your connection and try again."))
    #expect(AccountViewMapper.announcement(from: loading, to: empty) == Announcement(text: "There is no account to show."))
    #expect(AccountViewMapper.announcement(from: failed, to: loading) == Announcement(text: "Loading the account."))
  }

  @Test func theSameKindAndTitleAnnouncesNothing() {
    let ready = AccountViewMapper.map(.loaded(account))
    #expect(AccountViewMapper.announcement(from: ready, to: ready) == nil)
    let failed = AccountViewMapper.map(.failed(offline))
    #expect(AccountViewMapper.announcement(from: failed, to: failed) == nil)
  }

  @MainActor
  @Test func theModelPostsTheAnnouncementsOfItsTransitions() async {
    let model = AccountScreenModel(source: FakeSource([.failure(offline), .success(account)]), accountId: 1)
    var updates: [ScreenUpdate] = []
    model.observe { updates.append($0) }
    await model.load()
    await model.refresh()
    #expect(updates.first?.announcement == nil)
    #expect(
      updates.compactMap(\.announcement?.text) == [
        "Cannot reach the server. Check your connection and try again.", "Loading the account.", "Account loaded.",
      ])
  }
}
