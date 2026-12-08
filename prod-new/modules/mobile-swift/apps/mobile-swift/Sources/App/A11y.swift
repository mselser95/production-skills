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
    /// The ONE place accessibility data is rendered: label, value, hint, traits and identifier of a view-state's `A11y`, never a literal.
    func a11y(_ data: A11y) -> some View {
      self
        .accessibilityLabel(data.label)
        .accessibilityValue(data.value)
        .accessibilityHint(data.hint)
        .accessibilityAddTraits(data.traits.reduce(into: AccessibilityTraits()) { $0.formUnion($1.swiftUI) })
        .accessibilityIdentifier(data.identifier)
    }
  }

  /// The ONE place a live announcement is posted. Presentation decides WHAT (`AccountViewMapper.announcement`, tested on Linux).
  @MainActor
  func announce(_ announcement: Announcement?) {
    if let announcement {
      AccessibilityNotification.Announcement(announcement.text).post()
    }
  }

  extension ColorScheme {
    /// The ONE mapping from the system's colour scheme to the theme Presentation resolves.
    var appearance: Appearance {
      switch self {
      case .dark: return .dark
      default: return .light
      }
    }
  }
#endif
