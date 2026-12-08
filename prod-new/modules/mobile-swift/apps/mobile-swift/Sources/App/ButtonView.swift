#if canImport(SwiftUI)
  import DesignTokens
  import Presentation
  import SwiftUI

  /// Draws a `ButtonViewState`. Busy and enabled are the view-state's answers, not decided here.
  struct ButtonView: View {
    let state: ButtonViewState
    let action: @MainActor () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
      let style = state.style(colorScheme.appearance)
      Button(action: action) {
        HStack(spacing: Tokens.Space.inlineSm) {
          if let spinner = state.spinner {
            ProgressView()
              .frame(width: spinner.size, height: spinner.size)
          }
          Text(state.label)
            .font(.system(.body))
        }
        .padding(.horizontal, style.paddingHorizontal)
        .padding(.vertical, style.paddingVertical)
        .frame(minHeight: style.minHeight)
        .foregroundStyle(Color(token: style.foreground))
        .background(Color(token: style.background))
        .clipShape(RoundedRectangle(cornerRadius: style.cornerRadius))
        .overlay(
          RoundedRectangle(cornerRadius: style.cornerRadius)
            .stroke(Color(token: style.border), lineWidth: style.borderWidth))
      }
      .disabled(state.isInert)
      .a11y(state.a11y)
    }
  }
#endif
