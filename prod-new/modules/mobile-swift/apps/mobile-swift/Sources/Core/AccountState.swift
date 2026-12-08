/// The state machine of the account slice: loading, empty, error, success, and ONE action (refresh, which is also the retry).
public enum AccountState: Equatable, Sendable {
  case loading
  /// Reachable only through a source that may answer "nothing". The template's endpoint never does (one account is there or it is
  /// an error), exactly as in the web clients, but the state exists and is rendered.
  case empty
  case failed(ApiError)
  case loaded(Account)
}

public enum AccountEvent: Equatable, Sendable {
  /// The first load: the screen is born `.loading` with its fetch not yet started.
  case start
  /// The one user action (also the retry).
  case refresh
  case fetched(AccountFetch)
}

public enum AccountFetch: Equatable, Sendable {
  case account(Account)
  case nothing
  case error(ApiError)
}

public enum AccountEffect: Equatable, Sendable {
  case none
  /// Start exactly one request.
  case fetch
}

public enum AccountMachine {
  /// The initial state is `.loading` with the first fetch pending, so a screen is never shown unloaded.
  public static let initial = AccountState.loading

  /// Pure. `refresh` while a request is in flight is ignored (one request at a time, so a double tap cannot double the work);
  /// a result that arrives when nothing is in flight is ignored too (a late answer never overwrites a newer state).
  public static func reduce(_ state: AccountState, _ event: AccountEvent) -> (AccountState, AccountEffect) {
    switch (state, event) {
    case (.loading, .start):
      return (.loading, .fetch)
    case (_, .start):
      return (state, .none)
    case (.loading, .refresh):
      return (.loading, .none)
    case (_, .refresh):
      return (.loading, .fetch)
    case (.loading, .fetched(let result)):
      switch result {
      case .account(let account): return (.loaded(account), .none)
      case .nothing: return (.empty, .none)
      case .error(let error): return (.failed(error), .none)
      }
    case (_, .fetched):
      return (state, .none)
    }
  }
}

/// The port of the slice: everything the screen knows about the backend. Never throws; the result is the typed answer.
public protocol AccountSource: Sendable {
  func account(id: Int) async -> Result<Account, ApiError>
}

/// What reading the credential found. `unavailable` is NOT `none`: a locked device (before the first unlock) cannot answer, and a
/// caller that treated it as "signed out" would drop a session that is still there.
public enum TokenRead: Equatable, Sendable {
  case token(String)
  case none
  case unavailable
}

public enum TokenWrite: Equatable, Sendable {
  case done
  case unavailable
  case failed
}

/// Where a credential lives. The port exists so that no code outside the device adapter names a storage API: the Keychain
/// adapter is in `Xcode/`, the module check refuses `UserDefaults` anywhere. A failed write never loses the token already stored.
public protocol TokenStore: Sendable {
  func read() async -> TokenRead
  func save(_ token: String) async -> TokenWrite
  func clear() async -> TokenWrite
}
