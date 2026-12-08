// The Xcode app target's entry point: NOT part of the Swift package (SwiftPM cannot build an iOS app), NOT compiled on Linux and
// NOT type-checked by any Linux gate (see README, "Not proven"). Copy it into the app target of the Xcode project that depends on
// the package's `App` and `Presentation` products. It holds wiring only: the address comes from Info.plist, the model comes from
// `Composition` and is built ONCE, in `init`, never in `body` (a second `body` pass must not replace the model the root observes).
#if canImport(SwiftUI)
  import App
  import Foundation
  import Presentation
  import SwiftUI

  @main
  struct MobileSwiftApp: SwiftUI.App {
    private let built: Result<AccountScreenModel, StartupErrorViewState>

    init() {
      built = Composition.makeAccountModel(
        baseURL: Bundle.main.object(forInfoDictionaryKey: "ApiBaseURL") as? String ?? "",
        accountId: 4821,
        tokens: KeychainTokenStore())
    }

    var body: some Scene {
      WindowGroup {
        switch built {
        case .success(let model): RootView(model: model)
        case .failure(let startup): StartupErrorView(state: startup)
        }
      }
    }
  }
#endif
