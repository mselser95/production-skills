#if canImport(SwiftUI)
  import Presentation
  import SwiftUI

  /// The root of the account screen: binds a `ScreenModel` to the screen and starts the first load.
  public struct RootView: View {
    let model: any ScreenModel
    @State private var viewState: AccountViewState

    public init(model: any ScreenModel) {
      self.model = model
      self._viewState = State(initialValue: model.viewState)
    }

    public var body: some View {
      AccountScreen(viewState: viewState, intents: model)
        .task {
          model.observe { update in
            viewState = update.viewState
            announce(update.announcement)
          }
          await model.load()
        }
    }
  }

  /// Shown instead of the screen when the API address is not usable. Nothing is requested.
  public struct StartupErrorView: View {
    let state: StartupErrorViewState
    public init(state: StartupErrorViewState) { self.state = state }

    public var body: some View {
      VStack {
        Text(state.title)
        Text(state.detail)
      }
      .a11y(state.a11y)
    }
  }
#endif
