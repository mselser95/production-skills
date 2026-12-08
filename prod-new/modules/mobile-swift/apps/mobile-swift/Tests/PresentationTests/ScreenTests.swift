import Core
import Testing

@testable import Presentation

@MainActor
@Suite("Account screen model")
struct ScreenTests {
  private let offline = ApiError.network(endpoint: "e", reason: .failed)

  @Test func theFirstViewStateIsLoadingWithABusyRefresh() {
    let model = AccountScreenModel(source: FakeSource([]), accountId: 1)
    let view = model.viewState
    #expect(view.kind == .loading)
    #expect(view.title == "Loading the account.")
    #expect(view.refresh.isBusy && !view.refresh.isEnabled)
    #expect(view.retry == nil && view.rows.isEmpty)
    #expect(view.titleA11y.announcesChanges)
  }

  @Test func successShowsTheRowsAndAnEnabledRefresh() async {
    let model = AccountScreenModel(source: FakeSource([.success(account)]), accountId: 1)
    await model.load()
    let view = model.viewState
    #expect(view.kind == .ready)
    #expect(view.rows.map(\.caption) == ["Name", "Balance"])
    #expect(view.rows.map(\.text) == ["Operating account", "€1,234,567.89"])
    #expect(view.rows[1].a11y.value == "€1,234,567.89")
    #expect(view.refresh.isEnabled && !view.refresh.isBusy)
    #expect(view.title.isEmpty && !view.titleA11y.announcesChanges)
  }

  @Test func aMalformedBalanceShowsThePlaceholderNotAGuess() async {
    let bad = Account(id: 1, displayName: "A", balance: Money(amount: "1e3", currency: "EUR"), updatedAt: "2026-11-24T09:14:06Z")
    let model = AccountScreenModel(source: FakeSource([.success(bad)]), accountId: 1)
    await model.load()
    #expect(model.viewState.rows[1].text == MoneyFormat.placeholder)
  }

  @Test(arguments: [
    (ApiError.network(endpoint: "e", reason: .failed), "Cannot reach the server", "Check your connection and try again.", true),
    (
      ApiError.http(endpoint: "e", requestId: nil, status: 404), "Account not found", "There is no account with that number.",
      false
    ),
    (
      ApiError.http(endpoint: "e", requestId: nil, status: 502), "The service is not available right now",
      "This is on our side. Try again in a moment.", true
    ),
    (
      ApiError.schema(endpoint: "e", requestId: nil, issues: []), "The response was not understood",
      "The service answered with data this app cannot read, so nothing is shown. Trying again will not help.", false
    ),
  ])
  @MainActor
  func errorsShowWordingAndARetryOnlyWhenItCanHelp(error: ApiError, title: String, detail: String, retry: Bool) async {
    let model = AccountScreenModel(source: FakeSource([.failure(error)]), accountId: 1)
    await model.load()
    let view = model.viewState
    #expect(view.kind == .error)
    #expect(view.title == title && view.detail == detail)
    #expect((view.retry != nil) == retry)
    #expect(view.rows.isEmpty)
    #expect(view.titleA11y.announcesChanges)
  }

  @Test func everyErrorKindHasWording() {
    for kind in ErrorView.Kind.allCases {
      let text = Wording.error(kind)
      #expect(!text.title.isEmpty && !text.detail.isEmpty)
    }
  }

  @Test func retryRecoversAndTheSourceAnsweredTwice() async {
    let source = FakeSource([.failure(offline), .success(account)])
    let model = AccountScreenModel(source: source, accountId: 1)
    await model.load()
    #expect(model.viewState.retry?.isEnabled == true)
    await model.refresh()
    #expect(model.viewState.kind == .ready)
    #expect(await source.calls == 2)
  }

  @Test func theObserverSeesLoadingThenTheAnswer() async {
    let model = AccountScreenModel(source: FakeSource([.success(account)]), accountId: 1)
    var seen: [AccountViewState.Kind] = []
    model.observe { seen.append($0.kind) }
    await model.load()
    #expect(seen == [.loading, .ready])
  }

  @Test func aSecondRefreshWhileLoadingStartsNoSecondRequest() async {
    let source = FakeSource([.success(account)])
    await source.hold()
    let model = AccountScreenModel(source: source, accountId: 1)
    let first = Task { await model.load() }
    while await source.calls == 0 { await Task.yield() }
    await model.refresh()
    #expect(await source.calls == 1)
    #expect(model.viewState.kind == .loading)
    await source.release()
    await first.value
    #expect(model.viewState.kind == .ready)
  }
}

@MainActor
@Suite("Composition")
struct CompositionTests {
  @Test func aBadAddressIsAStartupErrorAndNothingIsBuilt() {
    for base in ["", "http://api.example.test", "api.example.test"] {
      guard case .failure(let startup) = Composition.makeAccountModel(baseURL: base, accountId: 1) else {
        Issue.record("expected failure for \(base)"); return
      }
      #expect(startup == Composition.startupError)
    }
    #expect(Composition.startupError.a11y.announcesChanges)
  }

  @Test func aGoodAddressBuildsTheModel() {
    guard case .success(let model) = Composition.makeAccountModel(baseURL: "https://api.example.test/v1", accountId: 1) else {
      Issue.record("expected success"); return
    }
    #expect(model.viewState.kind == .loading)
  }
}

@Suite("Accessibility identifiers")
struct IdentifierTests {
  // The module check requires every constant of `AccessibilityID` to be NAMED in a test of this target: this is that test.
  @Test func eachIdentifierAppearsOnTheViewStateItNames() async {
    let ready = AccountViewMapper.map(.loaded(account))
    let failed = AccountViewMapper.map(.failed(.network(endpoint: "e", reason: .failed)))
    let loading = AccountViewMapper.map(.loading)
    let empty = AccountViewMapper.map(.empty)
    #expect(ready.screenA11y.identifier == AccessibilityID.screen)
    #expect(ready.headingA11y.identifier == AccessibilityID.heading)
    #expect(ready.refresh.a11y.identifier == AccessibilityID.refreshButton)
    #expect(failed.retry?.a11y.identifier == AccessibilityID.retryButton)
    #expect(loading.titleA11y.identifier == AccessibilityID.loading)
    #expect(empty.titleA11y.identifier == AccessibilityID.empty)
    #expect(failed.titleA11y.identifier == AccessibilityID.errorTitle)
    #expect(failed.detailA11y.identifier == AccessibilityID.errorDetail)
    #expect(ready.rows[0].a11y.identifier == AccessibilityID.nameRow)
    #expect(ready.rows[1].a11y.identifier == AccessibilityID.balanceRow)
    #expect(Composition.startupError.a11y.identifier == AccessibilityID.startupError)
  }

  @Test func identifiersAreUniquePerScreenState() {
    #expect(Set(AccessibilityID.all).count == AccessibilityID.all.count)
    let ready = AccountViewMapper.map(.loaded(account))
    let ids = [ready.screenA11y, ready.headingA11y, ready.refresh.a11y, ready.titleA11y, ready.rows[0].a11y, ready.rows[1].a11y]
      .map(\.identifier)
    #expect(Set(ids).count == ids.count)
  }

  @Test func theViewContract() {
    // Each view's INPUT is a view-state; its OUTPUT is an intent. The kinds a view must draw:
    #expect(AccountViewState.Kind.allCases.map(\.rawValue) == ["loading", "empty", "error", "ready"])
    #expect(AccountViewMapper.map(.loading).kind == .loading)
    #expect(AccountViewMapper.map(.empty).kind == .empty)
    #expect(AccountViewMapper.map(.failed(.network(endpoint: "e", reason: .failed))).kind == .error)
    #expect(AccountViewMapper.map(.loaded(account)).kind == .ready)
  }
}
