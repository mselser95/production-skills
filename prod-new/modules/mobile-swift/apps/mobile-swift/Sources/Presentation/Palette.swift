import DesignTokens

/// Which theme a screen is drawn in. The view maps the system's colour scheme to this in ONE place (`ColorScheme.appearance`).
public enum Appearance: String, Equatable, Sendable, CaseIterable { case light, dark }

/// Every colour role the views and the Button use, for ONE theme. Built only by `Theme.palette(_:)`.
public struct Palette: Equatable, Sendable {
  public let actionPrimaryDefault: TokenColor
  public let actionPrimaryHover: TokenColor
  public let actionPrimaryPressed: TokenColor
  public let actionPrimaryDisabled: TokenColor
  public let actionSecondaryDefault: TokenColor
  public let actionSecondaryHover: TokenColor
  public let actionSecondaryPressed: TokenColor
  public let actionSecondaryDisabled: TokenColor
  public let actionDestructiveDefault: TokenColor
  public let actionDestructiveHover: TokenColor
  public let actionDestructivePressed: TokenColor
  public let actionDestructiveDisabled: TokenColor
  public let textPrimary: TokenColor
  public let textSecondary: TokenColor
  public let textOnAction: TokenColor
  public let textDisabled: TokenColor
  public let textNegative: TokenColor
  public let borderDefault: TokenColor
  public let borderFocus: TokenColor
  public let surfacePage: TokenColor
  public let surfaceRaised: TokenColor
}

/// THE ONE RESOLVER: the only file that names `Tokens.Light` and `Tokens.Dark` (the module check and the guard refuse them elsewhere).
public enum Theme {
  public static func palette(_ appearance: Appearance) -> Palette {
    switch appearance {
    case .light:
      return Palette(
        actionPrimaryDefault: Tokens.Light.actionPrimaryDefault,
        actionPrimaryHover: Tokens.Light.actionPrimaryHover,
        actionPrimaryPressed: Tokens.Light.actionPrimaryPressed,
        actionPrimaryDisabled: Tokens.Light.actionPrimaryDisabled,
        actionSecondaryDefault: Tokens.Light.actionSecondaryDefault,
        actionSecondaryHover: Tokens.Light.actionSecondaryHover,
        actionSecondaryPressed: Tokens.Light.actionSecondaryPressed,
        actionSecondaryDisabled: Tokens.Light.actionSecondaryDisabled,
        actionDestructiveDefault: Tokens.Light.actionDestructiveDefault,
        actionDestructiveHover: Tokens.Light.actionDestructiveHover,
        actionDestructivePressed: Tokens.Light.actionDestructivePressed,
        actionDestructiveDisabled: Tokens.Light.actionDestructiveDisabled,
        textPrimary: Tokens.Light.textPrimary,
        textSecondary: Tokens.Light.textSecondary,
        textOnAction: Tokens.Light.textOnAction,
        textDisabled: Tokens.Light.textDisabled,
        textNegative: Tokens.Light.textNegative,
        borderDefault: Tokens.Light.borderDefault,
        borderFocus: Tokens.Light.borderFocus,
        surfacePage: Tokens.Light.surfacePage,
        surfaceRaised: Tokens.Light.surfaceRaised)
    case .dark:
      return Palette(
        actionPrimaryDefault: Tokens.Dark.actionPrimaryDefault,
        actionPrimaryHover: Tokens.Dark.actionPrimaryHover,
        actionPrimaryPressed: Tokens.Dark.actionPrimaryPressed,
        actionPrimaryDisabled: Tokens.Dark.actionPrimaryDisabled,
        actionSecondaryDefault: Tokens.Dark.actionSecondaryDefault,
        actionSecondaryHover: Tokens.Dark.actionSecondaryHover,
        actionSecondaryPressed: Tokens.Dark.actionSecondaryPressed,
        actionSecondaryDisabled: Tokens.Dark.actionSecondaryDisabled,
        actionDestructiveDefault: Tokens.Dark.actionDestructiveDefault,
        actionDestructiveHover: Tokens.Dark.actionDestructiveHover,
        actionDestructivePressed: Tokens.Dark.actionDestructivePressed,
        actionDestructiveDisabled: Tokens.Dark.actionDestructiveDisabled,
        textPrimary: Tokens.Dark.textPrimary,
        textSecondary: Tokens.Dark.textSecondary,
        textOnAction: Tokens.Dark.textOnAction,
        textDisabled: Tokens.Dark.textDisabled,
        textNegative: Tokens.Dark.textNegative,
        borderDefault: Tokens.Dark.borderDefault,
        borderFocus: Tokens.Dark.borderFocus,
        surfacePage: Tokens.Dark.surfacePage,
        surfaceRaised: Tokens.Dark.surfaceRaised)
    }
  }
}
