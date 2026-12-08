// VENDORED from the design system's token source (design-system/packages/tokens/src/json). Do not edit by hand:
// `scripts/mobile-swift-check.sh --print-tokens` prints this file, and the module check fails when any value differs from the source.
// One `// token <path>` marker per value; colours are sRGB 0xRRGGBB, lengths are points (1rem = 16), times are seconds.

public struct TokenColor: Equatable, Sendable {
  public let hex: Int
  public init(hex: Int) { self.hex = hex }
  public var red: Double { Double((hex >> 16) & 0xFF) / 255 }
  public var green: Double { Double((hex >> 8) & 0xFF) / 255 }
  public var blue: Double { Double(hex & 0xFF) / 255 }
}

public enum Tokens {
  public enum Light {
    public static let actionPrimaryDefault = TokenColor(hex: 0x2559C4)  // token light.color.action.primary.default
    public static let actionPrimaryHover = TokenColor(hex: 0x1C46A0)  // token light.color.action.primary.hover
    public static let actionPrimaryPressed = TokenColor(hex: 0x17377D)  // token light.color.action.primary.pressed
    public static let actionPrimaryDisabled = TokenColor(hex: 0xE4E7EB)  // token light.color.action.primary.disabled
    public static let actionSecondaryDefault = TokenColor(hex: 0xF1F3F5)  // token light.color.action.secondary.default
    public static let actionSecondaryHover = TokenColor(hex: 0xE4E7EB)  // token light.color.action.secondary.hover
    public static let actionSecondaryPressed = TokenColor(hex: 0xD0D5DC)  // token light.color.action.secondary.pressed
    public static let actionSecondaryDisabled = TokenColor(hex: 0xF1F3F5)  // token light.color.action.secondary.disabled
    public static let actionDestructiveDefault = TokenColor(hex: 0xB82A2A)  // token light.color.action.destructive.default
    public static let actionDestructiveHover = TokenColor(hex: 0x952222)  // token light.color.action.destructive.hover
    public static let actionDestructivePressed = TokenColor(hex: 0x741D1D)  // token light.color.action.destructive.pressed
    public static let actionDestructiveDisabled = TokenColor(hex: 0xE4E7EB)  // token light.color.action.destructive.disabled
    public static let textPrimary = TokenColor(hex: 0x1B2028)  // token light.color.text.primary
    public static let textSecondary = TokenColor(hex: 0x424A56)  // token light.color.text.secondary
    public static let textOnAction = TokenColor(hex: 0xFFFFFF)  // token light.color.text.onAction
    public static let textDisabled = TokenColor(hex: 0xA3ABB8)  // token light.color.text.disabled
    public static let textNegative = TokenColor(hex: 0x952222)  // token light.color.text.negative
    public static let borderDefault = TokenColor(hex: 0xD0D5DC)  // token light.color.border.default
    public static let borderFocus = TokenColor(hex: 0x2559C4)  // token light.color.border.focus
    public static let surfacePage = TokenColor(hex: 0xF8F9FA)  // token light.color.surface.page
    public static let surfaceRaised = TokenColor(hex: 0xFFFFFF)  // token light.color.surface.raised
  }
  public enum Dark {
    public static let actionPrimaryDefault = TokenColor(hex: 0x5D90F5)  // token dark.color.action.primary.default
    public static let actionPrimaryHover = TokenColor(hex: 0x8CB3FF)  // token dark.color.action.primary.hover
    public static let actionPrimaryPressed = TokenColor(hex: 0xB9D1FF)  // token dark.color.action.primary.pressed
    public static let actionPrimaryDisabled = TokenColor(hex: 0x424A56)  // token dark.color.action.primary.disabled
    public static let actionSecondaryDefault = TokenColor(hex: 0x2B323C)  // token dark.color.action.secondary.default
    public static let actionSecondaryHover = TokenColor(hex: 0x424A56)  // token dark.color.action.secondary.hover
    public static let actionSecondaryPressed = TokenColor(hex: 0x5B6471)  // token dark.color.action.secondary.pressed
    public static let actionSecondaryDisabled = TokenColor(hex: 0x2B323C)  // token dark.color.action.secondary.disabled
    public static let actionDestructiveDefault = TokenColor(hex: 0xE55A5A)  // token dark.color.action.destructive.default
    public static let actionDestructiveHover = TokenColor(hex: 0xEF8585)  // token dark.color.action.destructive.hover
    public static let actionDestructivePressed = TokenColor(hex: 0xF6B2B2)  // token dark.color.action.destructive.pressed
    public static let actionDestructiveDisabled = TokenColor(hex: 0x424A56)  // token dark.color.action.destructive.disabled
    public static let textPrimary = TokenColor(hex: 0xF8F9FA)  // token dark.color.text.primary
    public static let textSecondary = TokenColor(hex: 0xD0D5DC)  // token dark.color.text.secondary
    public static let textOnAction = TokenColor(hex: 0x11151B)  // token dark.color.text.onAction
    public static let textDisabled = TokenColor(hex: 0x5B6471)  // token dark.color.text.disabled
    public static let textNegative = TokenColor(hex: 0xEF8585)  // token dark.color.text.negative
    public static let borderDefault = TokenColor(hex: 0x424A56)  // token dark.color.border.default
    public static let borderFocus = TokenColor(hex: 0x5D90F5)  // token dark.color.border.focus
    public static let surfacePage = TokenColor(hex: 0x11151B)  // token dark.color.surface.page
    public static let surfaceRaised = TokenColor(hex: 0x1B2028)  // token dark.color.surface.raised
  }
  public enum Space {
    public static let insetXs: Double = 4  // token space.inset.xs
    public static let insetSm: Double = 8  // token space.inset.sm
    public static let insetMd: Double = 16  // token space.inset.md
    public static let insetLg: Double = 24  // token space.inset.lg
    public static let insetXl: Double = 32  // token space.inset.xl
    public static let inlineXs: Double = 4  // token space.inline.xs
    public static let inlineSm: Double = 8  // token space.inline.sm
    public static let inlineMd: Double = 16  // token space.inline.md
    public static let inlineLg: Double = 24  // token space.inline.lg
    public static let stackXs: Double = 4  // token space.stack.xs
    public static let stackSm: Double = 12  // token space.stack.sm
    public static let stackMd: Double = 24  // token space.stack.md
    public static let stackLg: Double = 40  // token space.stack.lg
  }
  public enum Radius {
    public static let sm: Double = 4  // token radius.sm
    public static let md: Double = 8  // token radius.md
    public static let lg: Double = 12  // token radius.lg
  }
  public enum BorderWidth {
    public static let thin: Double = 1  // token borderWidth.thin
    public static let medium: Double = 2  // token borderWidth.medium
  }
  public enum ControlHeight {
    public static let sm: Double = 32  // token controlHeight.sm
    public static let md: Double = 40  // token controlHeight.md
    public static let lg: Double = 48  // token controlHeight.lg
    public static let xl: Double = 56  // token controlHeight.xl
  }
  public enum FontSize {
    public static let sm: Double = 14  // token fontSize.sm
    public static let md: Double = 16  // token fontSize.md
    public static let lg: Double = 18  // token fontSize.lg
    public static let xl: Double = 20  // token fontSize.xl
    public static let _2xl: Double = 24  // token fontSize.2xl
  }
  public enum LineHeight {
    public static let tight: Double = 1.2  // token lineHeight.tight
  }
  public enum Motion {
    public static let durationFast: Double = 0.12  // token motion.duration.fast
  }
}
