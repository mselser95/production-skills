#if canImport(SwiftUI)
  import Presentation
  import SwiftUI

  extension A11yTrait {
    fileprivate var swiftUI: AccessibilityTraits {
      switch self {
      case .button: return .isButton
      case .header: return .isHeader
      case .staticText: return .isStaticText
      case .updatesFrequently: return .updatesFrequently
      case .notEnabled: return AccessibilityTraits()
      }
    }
  }

  extension View {
    /// The ONE place an accessibility identifier is applied: from the view-state's `A11y`, never from a literal.
    func a11y(_ data: A11y) -> some View {
      self
        .accessibilityLabel(data.label)
        .accessibilityValue(data.value)
        .accessibilityHint(data.hint)
        .accessibilityAddTraits(data.traits.reduce(into: AccessibilityTraits()) { $0.formUnion($1.swiftUI) })
        .accessibilityIdentifier(data.identifier)
    }
  }
#endif
