import Foundation

/// The thin-view rule as an ALLOW-LIST, not a ban list: in `Sources/App` the only names a view may call or reach through `.` are
/// these. A new name (a string method, a collection operation, an unknown Presentation member) is a red build until a person adds it
/// here, in a reviewed diff. Locals, parameters and types a view declares itself are not names it reaches through `.` or calls.
enum AppAllowList {
  /// `x.name` and `.name` (implicit member, key path): SwiftUI modifiers and values, Presentation view-state fields, tokens, and the
  /// members of the two `ScreenModel` protocols.
  static let members: Set<String> = [
    "Announcement", "Space", "_viewState", "a11y", "accessibilityAddTraits", "accessibilityElement", "accessibilityHint",
    "accessibilityIdentifier", "accessibilityLabel", "accessibilityValue", "announcement", "appearance", "background", "blue",
    "body",
    "border", "borderWidth", "button", "caption", "clipShape", "colorScheme", "contain", "cornerRadius", "dark", "detail",
    "detailA11y",
    "disabled", "empty", "error", "font", "foreground", "foregroundStyle", "frame", "green", "header", "heading", "headingA11y",
    "hint",
    "horizontal", "identifier", "ignore", "infinity", "init", "inlineSm", "insetMd", "isButton", "isHeader", "isInert",
    "isStaticText",
    "kind", "label", "leading", "light", "load", "loading", "minHeight", "model", "notEnabled", "observe", "overlay", "padding",
    "paddingHorizontal", "paddingVertical", "palette", "post", "ready", "red", "refresh", "retry", "rows", "screenA11y", "size",
    "spinner", "stackSm", "stackXs", "state", "staticText", "stroke", "style", "surfacePage", "system", "task", "text",
    "textPrimary",
    "title", "title2", "titleA11y", "traits", "updatesFrequently", "value", "vertical", "viewState",
  ]

  /// Members only the accessibility adapter (`A11y.swift`) may use: it renders trait DATA.
  static let adapterMembers: Set<String> = ["reduce", "formUnion", "swiftUI"]

  /// `name(`: initialisers and functions a view may call.
  static let calls: Set<String> = [
    "AccessibilityTraits", "AccountScreen", "Button", "ButtonView", "Color", "Environment", "ForEach", "HStack", "MainActor",
    "ProgressView", "RoundedRectangle", "State", "Text", "VStack", "a11y", "announce", "canImport", "init",
  ]
}
