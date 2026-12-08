import Core
import Data

/// The startup error page: the configured API address is missing or not an `https` address with a host. Nothing is requested.
public struct StartupErrorViewState: Error, Equatable, Sendable {
  public let title: String
  public let detail: String
  public let a11y: A11y
}

public enum Composition {
  public static let startupError = StartupErrorViewState(
    title: "The app is not configured",
    detail: "The API address is missing or is not an https address.",
    a11y: A11y(
      label: "The app is not configured", traits: [.staticText], identifier: AccessibilityID.startupError,
      announcesChanges: true))

  /// The composition root: the one place the real transport meets the model. `baseURL` comes from the app's Info.plist.
  @MainActor
  public static func makeAccountModel(
    baseURL: String, accountId: Int, transport: any Transport = URLSessionTransport(), tokens: (any TokenStore)? = nil
  ) -> Result<AccountScreenModel, StartupErrorViewState> {
    guard ApiClient.isValidBaseURL(baseURL) else { return .failure(startupError) }
    let client = ApiClient(config: ApiClient.Config(baseURL: baseURL), transport: transport, tokens: tokens)
    return .success(AccountScreenModel(source: AccountApi(client: client), accountId: accountId))
  }
}
