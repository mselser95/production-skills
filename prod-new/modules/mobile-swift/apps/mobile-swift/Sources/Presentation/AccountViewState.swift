import Core

/// Everything the account screen draws, as data. The view reads this and calls the intents; it decides nothing.
public struct AccountViewState: Equatable, Sendable {
  public enum Kind: String, Equatable, Sendable, CaseIterable { case loading, empty, error, ready }

  public struct Row: Equatable, Sendable {
    public let caption: String
    public let text: String
    public let a11y: A11y
  }

  public let kind: Kind
  public let heading: String
  public let headingA11y: A11y
  public let screenA11y: A11y
  public let refresh: ButtonViewState
  /// The title line of the state (a notice, an error title); empty for `ready`.
  public let title: String
  public let detail: String
  public let titleA11y: A11y
  public let detailA11y: A11y
  public let rows: [Row]
  /// Present only for a retryable error.
  public let retry: ButtonViewState?
}

enum Wording {
  struct Text {
    let title: String
    let detail: String
  }

  static let loading = Text(title: "Loading the account.", detail: "")
  static let empty = Text(title: "There is no account to show.", detail: "")

  /// One entry per `ErrorView.Kind`, exhaustive by `switch`. Nothing here is read from a response.
  static func error(_ kind: ErrorView.Kind) -> Text {
    switch kind {
    case .offline: return Text(title: "Cannot reach the server", detail: "Check your connection and try again.")
    case .timeout: return Text(title: "The server took too long to answer", detail: "Try again in a moment.")
    case .cancelled: return Text(title: "The request was cancelled", detail: "Nothing was loaded.")
    case .serverUnavailable:
      return Text(title: "The service is not available right now", detail: "This is on our side. Try again in a moment.")
    case .notFound: return Text(title: "Account not found", detail: "There is no account with that number.")
    case .signIn: return Text(title: "Sign in to continue", detail: "Your session is missing or has ended.")
    case .forbidden: return Text(title: "No access", detail: "You are not allowed to see this account.")
    case .rejected: return Text(title: "The request was rejected", detail: "The service refused it. Trying again will not help.")
    case .unexpectedData:
      return Text(
        title: "The response was not understood",
        detail: "The service answered with data this app cannot read, so nothing is shown. Trying again will not help.")
    case .deviceLocked:
      return Text(title: "Your device is locked", detail: "Unlock it and try again. You are still signed in.")
    case .bug: return Text(title: "Something went wrong in the app", detail: "This is a defect, not a network problem.")
    }
  }
}

public enum AccountViewMapper {
  public static let heading = "Account"

  /// state -> view-state. Pure.
  public static func map(_ state: AccountState) -> AccountViewState {
    let loading: Bool
    if case .loading = state { loading = true } else { loading = false }
    let refresh = ButtonViewState(
      label: "Refresh", variant: .secondary, size: .md, loading: loading, identifier: AccessibilityID.refreshButton)
    var kind = AccountViewState.Kind.loading
    var text = Wording.loading
    var rows: [AccountViewState.Row] = []
    var retry: ButtonViewState?
    var titleId = AccessibilityID.loading
    switch state {
    case .loading:
      break
    case .empty:
      kind = .empty
      text = Wording.empty
      titleId = AccessibilityID.empty
    case .failed(let error):
      let view = error.view
      kind = .error
      text = Wording.error(view.kind)
      titleId = AccessibilityID.errorTitle
      if view.retryable {
        retry = ButtonViewState(label: "Try again", variant: .secondary, identifier: AccessibilityID.retryButton)
      }
    case .loaded(let account):
      kind = .ready
      text = Wording.Text(title: "", detail: "")
      let balance = MoneyFormat.orPlaceholder(account.balance)
      rows = [
        AccountViewState.Row(
          caption: "Name", text: account.displayName,
          a11y: A11y(label: "Name", value: account.displayName, traits: [.staticText], identifier: AccessibilityID.nameRow)),
        AccountViewState.Row(
          caption: "Balance", text: balance,
          a11y: A11y(label: "Balance", value: balance, traits: [.staticText], identifier: AccessibilityID.balanceRow)),
      ]
    }
    return AccountViewState(
      kind: kind, heading: heading,
      headingA11y: A11y(label: heading, traits: [.header], identifier: AccessibilityID.heading),
      screenA11y: A11y(label: heading, traits: [], identifier: AccessibilityID.screen),
      refresh: refresh, title: text.title, detail: text.detail,
      titleA11y: A11y(label: text.title, traits: [.staticText], identifier: titleId),
      detailA11y: A11y(label: text.detail, traits: [.staticText], identifier: AccessibilityID.errorDetail),
      rows: rows, retry: retry)
  }
}

/// What a screen reader is told when the screen changes: ONE live announcement, posted by `A11y.swift`.
public struct Announcement: Equatable, Sendable {
  public let text: String
}

extension AccountViewMapper {
  public static let loadedAnnouncement = "Account loaded."

  /// The announcement for a change of view-state; `nil` when nothing changed that a person needs to hear (the same kind and the same
  /// title). Loading, empty and an error say their title; an error adds its detail; a loaded account says so.
  public static func announcement(from old: AccountViewState?, to new: AccountViewState) -> Announcement? {
    if let old, old.kind == new.kind, old.title == new.title { return nil }
    switch new.kind {
    case .loading, .empty: return Announcement(text: new.title)
    case .error: return Announcement(text: new.title + ". " + new.detail)
    case .ready: return Announcement(text: loadedAnnouncement)
    }
  }
}
