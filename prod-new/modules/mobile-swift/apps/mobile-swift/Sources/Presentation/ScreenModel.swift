import Core

/// The only calls a view may make. The module check ties the views to exactly these names.
@MainActor
public protocol ScreenIntents: AnyObject {
  func load() async
  func refresh() async
}

/// One change of the screen: the new view-state and what to announce for it (`nil` for the first call and for a change nobody needs to hear).
public struct ScreenUpdate: Equatable, Sendable {
  public let viewState: AccountViewState
  public let announcement: Announcement?
}

@MainActor
public protocol ScreenModel: ScreenIntents {
  var viewState: AccountViewState { get }
  /// The observer is called now with the current view-state (no announcement), then after every change.
  func observe(_ observer: @escaping @MainActor (ScreenUpdate) -> Void)
}

/// The view model: plain Swift (no `ObservableObject`, no Combine, nothing Apple-only), so it runs on Linux.
@MainActor
public final class AccountScreenModel: ScreenModel {
  private let source: any AccountSource
  private let accountId: Int
  private var state: AccountState = AccountMachine.initial
  private var started = false
  private var observer: (@MainActor (ScreenUpdate) -> Void)?

  public init(source: any AccountSource, accountId: Int) {
    self.source = source
    self.accountId = accountId
  }

  public var viewState: AccountViewState { AccountViewMapper.map(state) }

  public func observe(_ observer: @escaping @MainActor (ScreenUpdate) -> Void) {
    self.observer = observer
    observer(ScreenUpdate(viewState: viewState, announcement: nil))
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
      let before = viewState
      state = next
      let after = viewState
      observer?(ScreenUpdate(viewState: after, announcement: AccountViewMapper.announcement(from: before, to: after)))
    }
    return effect
  }
}
