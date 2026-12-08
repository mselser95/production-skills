#if canImport(SwiftUI)
  import DesignTokens
  import Presentation
  import SwiftUI

  /// Draws an `AccountViewState` and forwards the two intents. It reads view-state and calls `intents`; it holds no rule.
  struct AccountScreen: View {
    let viewState: AccountViewState
    let intents: any ScreenIntents
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
      let palette = Theme.palette(colorScheme.appearance)
      VStack(alignment: .leading, spacing: Tokens.Space.stackSm) {
        Text(viewState.heading)
          .font(.system(.title2))
          .a11y(viewState.headingA11y)
        ButtonView(state: viewState.refresh) { Task { await intents.refresh() } }
        switch viewState.kind {
        case .loading:
          Text(viewState.title).a11y(viewState.titleA11y)
        case .empty:
          Text(viewState.title).a11y(viewState.titleA11y)
        case .error:
          VStack(alignment: .leading, spacing: Tokens.Space.stackXs) {
            Text(viewState.title).a11y(viewState.titleA11y)
            Text(viewState.detail).a11y(viewState.detailA11y)
            if let retry = viewState.retry {
              ButtonView(state: retry) { Task { await intents.refresh() } }
            }
          }
        case .ready:
          VStack(alignment: .leading, spacing: Tokens.Space.stackXs) {
            ForEach(viewState.rows, id: \.caption) { row in
              HStack {
                Text(row.caption)
                Text(row.text)
              }
              .accessibilityElement(children: .ignore)
              .a11y(row.a11y)
            }
          }
        }
      }
      .padding(Tokens.Space.insetMd)
      .frame(maxWidth: .infinity, alignment: .leading)
      .foregroundStyle(Color(token: palette.textPrimary))
      .background(Color(token: palette.surfacePage))
      .accessibilityElement(children: .contain)
      .a11y(viewState.screenA11y)
    }
  }
#endif
