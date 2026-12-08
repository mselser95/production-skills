// The Xcode app target's entry point: NOT part of the Swift package (SwiftPM cannot build an iOS app), NOT compiled on Linux and
// NOT type-checked by any Linux gate (see README, "Not proven"). Copy it into the app target of the Xcode project that depends on
// the package's `App` product. It holds wiring only: the address comes from Info.plist, the model comes from `Composition`.
#if canImport(SwiftUI)
  import App
  import Foundation
  import Presentation
  import SwiftUI

  @main
  struct MobileSwiftApp: SwiftUI.App {
    var body: some Scene {
      WindowGroup {
        switch Composition.makeAccountModel(
          baseURL: Bundle.main.object(forInfoDictionaryKey: "ApiBaseURL") as? String ?? "",
          accountId: 4821,
          tokens: KeychainTokenStore())
        {
        case .success(let model): RootView(model: model)
        case .failure(let startup): StartupErrorView(state: startup)
        }
      }
    }
  }
#endif
