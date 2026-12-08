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
  /// True while the control must not activate (busy or disabled): the one flag the view hands to `.disabled`.
  public let isInert: Bool
  private let lookDisabled: Bool
  public let a11y: A11y

  /// The look in one theme.
  public func style(_ appearance: Appearance) -> ButtonStyleSpec {
    ButtonStyleSpec.make(variant: variant, size: size, disabled: lookDisabled, appearance: appearance)
  }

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
    self.isInert = loading || disabled
    self.lookDisabled = disabled && !loading
    var traits: [A11yTrait] = [.button]
    if loading || disabled { traits.append(.notEnabled) }
    self.a11y = A11y(
      label: label, value: loading ? "Busy" : "", traits: traits, identifier: identifier)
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

  /// The look for one theme: every colour comes from that theme's `Palette`.
  static func make(variant: ButtonVariant, size: ButtonSize, disabled: Bool, appearance: Appearance) -> ButtonStyleSpec {
    let palette = Theme.palette(appearance)
    let background: TokenColor
    switch (variant, disabled) {
    case (.primary, false): background = palette.actionPrimaryDefault
    case (.primary, true): background = palette.actionPrimaryDisabled
    case (.secondary, false): background = palette.actionSecondaryDefault
    case (.secondary, true): background = palette.actionSecondaryDisabled
    case (.destructive, false): background = palette.actionDestructiveDefault
    case (.destructive, true): background = palette.actionDestructiveDisabled
    }
    let foreground: TokenColor
    switch (variant, disabled) {
    case (_, true): foreground = palette.textDisabled
    case (.secondary, false): foreground = palette.textPrimary
    default: foreground = palette.textOnAction
    }
    let border = variant == .secondary ? palette.borderDefault : background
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
      background: background, foreground: foreground, border: border, focusRing: palette.borderFocus,
      minHeight: height, paddingHorizontal: horizontal, paddingVertical: Tokens.Space.insetXs,
      cornerRadius: Tokens.Radius.md, borderWidth: Tokens.BorderWidth.thin, fontSize: font)
  }
}

public struct SpinnerViewState: Equatable, Sendable {
  public let size: Double
}
