import DesignTokens

public enum ButtonVariant: String, Equatable, Sendable, CaseIterable { case primary, secondary, destructive }
public enum ButtonSize: String, Equatable, Sendable, CaseIterable { case sm, md, lg, xl }

/// The Button's contract, the one the design system's `Button` states, as logic a Linux test can run:
/// variants and sizes; `loading` and `disabled`; and WHILE LOADING the control reports busy and does not activate, whatever the
/// caller passed. The look is token data (`ButtonStyleSpec`); the view draws it.
public struct ButtonViewState: Equatable, Sendable {
  public let label: String
  public let variant: ButtonVariant
  public let size: ButtonSize
  /// The caller's request, kept for the record.
  public let requestedDisabled: Bool
  public let isBusy: Bool
  /// False while busy and when disabled: a press does nothing.
  public let isEnabled: Bool
  /// Present exactly while loading.
  public let spinner: SpinnerViewState?
  public var showsSpinner: Bool { spinner != nil }
  public let style: ButtonStyleSpec
  public let a11y: A11y

  public init(
    label: String, variant: ButtonVariant = .primary, size: ButtonSize = .md, loading: Bool = false,
    disabled: Bool = false, identifier: String
  ) {
    self.label = label
    self.variant = variant
    self.size = size
    self.requestedDisabled = disabled
    self.isBusy = loading
    self.isEnabled = !loading && !disabled
    self.spinner = loading ? SpinnerViewState(size: Tokens.Space.inlineMd) : nil
    self.style = ButtonStyleSpec.make(variant: variant, size: size, disabled: disabled && !loading)
    var traits: [A11yTrait] = [.button]
    if loading || disabled { traits.append(.notEnabled) }
    self.a11y = A11y(
      label: label, value: loading ? "Busy" : "", traits: traits, identifier: identifier,
      announcesChanges: false)
  }
}

public struct ButtonStyleSpec: Equatable, Sendable {
  public let background: TokenColor
  public let foreground: TokenColor
  public let border: TokenColor
  public let focusRing: TokenColor
  public let minHeight: Double
  public let paddingHorizontal: Double
  public let paddingVertical: Double
  public let cornerRadius: Double
  public let borderWidth: Double
  public let fontSize: Double

  /// Light theme values; the view takes the dark ones from `Tokens.Dark` by the same names through the environment.
  static func make(variant: ButtonVariant, size: ButtonSize, disabled: Bool) -> ButtonStyleSpec {
    let background: TokenColor
    switch (variant, disabled) {
    case (.primary, false): background = Tokens.Light.actionPrimaryDefault
    case (.primary, true): background = Tokens.Light.actionPrimaryDisabled
    case (.secondary, false): background = Tokens.Light.actionSecondaryDefault
    case (.secondary, true): background = Tokens.Light.actionSecondaryDisabled
    case (.destructive, false): background = Tokens.Light.actionDestructiveDefault
    case (.destructive, true): background = Tokens.Light.actionDestructiveDisabled
    }
    let foreground: TokenColor
    switch (variant, disabled) {
    case (_, true): foreground = Tokens.Light.textDisabled
    case (.secondary, false): foreground = Tokens.Light.textPrimary
    default: foreground = Tokens.Light.textOnAction
    }
    let border = variant == .secondary ? Tokens.Light.borderDefault : background
    let height: Double
    let horizontal: Double
    let font: Double
    switch size {
    case .sm: (height, horizontal, font) = (Tokens.ControlHeight.sm, Tokens.Space.inlineSm, Tokens.FontSize.sm)
    case .md: (height, horizontal, font) = (Tokens.ControlHeight.md, Tokens.Space.inlineMd, Tokens.FontSize.md)
    case .lg: (height, horizontal, font) = (Tokens.ControlHeight.lg, Tokens.Space.inlineLg, Tokens.FontSize.lg)
    case .xl: (height, horizontal, font) = (Tokens.ControlHeight.xl, Tokens.Space.inlineLg, Tokens.FontSize.xl)
    }
    return ButtonStyleSpec(
      background: background, foreground: foreground, border: border, focusRing: Tokens.Light.borderFocus,
      minHeight: height, paddingHorizontal: horizontal, paddingVertical: Tokens.Space.insetXs,
      cornerRadius: Tokens.Radius.md, borderWidth: Tokens.BorderWidth.thin, fontSize: font)
  }
}

public struct SpinnerViewState: Equatable, Sendable {
  public let size: Double
}
