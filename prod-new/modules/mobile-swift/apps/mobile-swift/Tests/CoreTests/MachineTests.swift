import Testing

@testable import Core

let sample = Account(
  id: 4821, displayName: "Operating account", balance: Money(amount: "1234567.8900", currency: "EUR"),
  updatedAt: "2026-11-24T09:14:06.512Z")

@Suite("AccountMachine")
struct MachineTests {
  @Test func startsLoading() {
    #expect(AccountMachine.initial == .loading)
  }

  @Test func refreshFromEveryRestingStateStartsOneFetch() {
    let rest: [AccountState] = [.empty, .failed(.network(endpoint: "e", reason: .failed)), .loaded(sample)]
    for state in rest {
      let (next, effect) = AccountMachine.reduce(state, .refresh)
      #expect(next == .loading)
      #expect(effect == .fetch)
    }
  }

  @Test func startFetchesOnceFromTheInitialStateAndIsInertElsewhere() {
    #expect(AccountMachine.reduce(.loading, .start) == (.loading, .fetch))
    for state in [AccountState.empty, .loaded(sample), .failed(.request(endpoint: "e", reason: .badTimeout))] {
      #expect(AccountMachine.reduce(state, .start) == (state, .none))
    }
  }

  @Test func refreshWhileLoadingIsIgnored() {
    let (next, effect) = AccountMachine.reduce(.loading, .refresh)
    #expect(next == .loading)
    #expect(effect == .none)
  }

  @Test func fetchedResultsLeaveLoading() {
    #expect(AccountMachine.reduce(.loading, .fetched(.account(sample))).0 == .loaded(sample))
    #expect(AccountMachine.reduce(.loading, .fetched(.nothing)).0 == .empty)
    let error = ApiError.http(endpoint: "e", requestId: nil, status: 404)
    #expect(AccountMachine.reduce(.loading, .fetched(.error(error))).0 == .failed(error))
  }

  @Test func aLateAnswerNeverOverwritesANewerState() {
    for state in [AccountState.empty, .loaded(sample), .failed(.request(endpoint: "e", reason: .badTimeout))] {
      let (next, effect) = AccountMachine.reduce(state, .fetched(.account(sample)))
      #expect(next == state)
      #expect(effect == .none)
    }
  }
}

@Suite("ErrorView table")
struct ErrorViewTests {
  @Test(arguments: [
    (401, ErrorView.Kind.signIn, false), (403, .forbidden, false), (404, .notFound, false), (408, .serverUnavailable, true),
    (429, .serverUnavailable, true), (500, .serverUnavailable, true), (502, .serverUnavailable, true), (400, .rejected, false),
    (301, .rejected, false),
  ])
  func httpStatuses(status: Int, kind: ErrorView.Kind, retryable: Bool) {
    let view = ApiError.http(endpoint: "e", requestId: nil, status: status).view
    #expect(view.kind == kind)
    #expect(view.retryable == retryable)
  }

  @Test func networkAndBodyAndSchema() {
    #expect(ApiError.network(endpoint: "e", reason: .timeout).view == ErrorView(kind: .timeout, retryable: true))
    #expect(ApiError.network(endpoint: "e", reason: .abort).view == ErrorView(kind: .cancelled, retryable: false))
    #expect(ApiError.network(endpoint: "e", reason: .failed).view == ErrorView(kind: .offline, retryable: true))
    #expect(ApiError.body(endpoint: "e", requestId: nil, reason: .empty).view.kind == .unexpectedData)
    #expect(ApiError.schema(endpoint: "e", requestId: nil, issues: []).view == ErrorView(kind: .unexpectedData, retryable: false))
    #expect(ApiError.request(endpoint: "e", reason: .badBaseUrl).view.kind == .bug)
  }
}

@Suite("Credential outcomes")
struct CredentialTests {
  @Test func aLockedDeviceIsATypedRetryableErrorNotASignOut() {
    let view = ApiError.request(endpoint: "e", reason: .credentialUnavailable).view
    #expect(view == ErrorView(kind: .deviceLocked, retryable: true))
    #expect(ApiError.request(endpoint: "e", reason: .badCredential).view.kind == .bug)
  }

  @Test func theThreeReadOutcomesAreDistinct() {
    #expect(TokenRead.none != TokenRead.unavailable)
    #expect(TokenRead.token("") != TokenRead.none)
    #expect(TokenWrite.done != TokenWrite.unavailable && TokenWrite.unavailable != TokenWrite.failed)
  }
}
