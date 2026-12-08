#if canImport(SwiftUI)
  import DesignTokens
  import Presentation
  import SwiftUI

  /// Draws a `ButtonViewState`. Busy and enabled are the view-state's answers, not decided here.
  struct ButtonView: View {
    let state: ButtonViewState
    let action: @MainActor () -> Void

    var body: some View {
      Button(action: action) {
        HStack(spacing: Tokens.Space.inlineSm) {
          if let spinner = state.spinner {
            ProgressView()
              .frame(width: spinner.size, height: spinner.size)
          }
          Text(state.label)
            .font(.system(.body))
        }
        .padding(.horizontal, state.style.paddingHorizontal)
        .padding(.vertical, state.style.paddingVertical)
        .frame(minHeight: state.style.minHeight)
        .foregroundStyle(Color(token: state.style.foreground))
        .background(Color(token: state.style.background))
        .clipShape(RoundedRectangle(cornerRadius: state.style.cornerRadius))
        .overlay(
          RoundedRectangle(cornerRadius: state.style.cornerRadius)
            .stroke(Color(token: state.style.border), lineWidth: state.style.borderWidth))
      }
      .disabled(!state.isEnabled)
      .a11y(state.a11y)
    }
  }
#endif
