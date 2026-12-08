import Core

/// The only calls a view may make. The module check ties the views to exactly these names.
@MainActor
public protocol ScreenIntents: AnyObject {
  func load() async
  func refresh() async
}

@MainActor
public protocol ScreenModel: ScreenIntents {
  var viewState: AccountViewState { get }
  /// The observer is called now with the current view-state, then after every change.
  func observe(_ observer: @escaping @MainActor (AccountViewState) -> Void)
}

/// The view model: plain Swift (no `ObservableObject`, no Combine, nothing Apple-only), so it runs on Linux.
@MainActor
public final class AccountScreenModel: ScreenModel {
  private let source: any AccountSource
  private let accountId: Int
  private var state: AccountState = AccountMachine.initial
  private var started = false
  private var observer: (@MainActor (AccountViewState) -> Void)?

  public init(source: any AccountSource, accountId: Int) {
    self.source = source
    self.accountId = accountId
  }

  public var viewState: AccountViewState { AccountViewMapper.map(state) }

  public func observe(_ observer: @escaping @MainActor (AccountViewState) -> Void) {
    self.observer = observer
    observer(viewState)
  }

  public func load() async {
    guard !started else { return }
    started = true
    await run(.start)
  }

  public func refresh() async { await run(.refresh) }

  private func run(_ event: AccountEvent) async {
    guard apply(event) == .fetch else { return }
    let result = await source.account(id: accountId)
    switch result {
    case .success(let account): _ = apply(.fetched(.account(account)))
    case .failure(let error): _ = apply(.fetched(.error(error)))
    }
  }

  private func apply(_ event: AccountEvent) -> AccountEffect {
    let (next, effect) = AccountMachine.reduce(state, event)
    if next != state {
      state = next
      observer?(viewState)
    }
    return effect
  }
}
