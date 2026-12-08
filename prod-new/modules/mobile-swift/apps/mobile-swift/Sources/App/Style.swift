#if canImport(SwiftUI)
  import DesignTokens
  import SwiftUI

  extension Color {
    /// A colour from a design token. The views never write a colour of their own.
    init(token: TokenColor) {
      self.init(red: token.red, green: token.green, blue: token.blue)
    }
  }
#endif
