import Core

@testable import Presentation

let account = Account(
  id: 4821, displayName: "Operating account", balance: Money(amount: "1234567.8900", currency: "EUR"),
  updatedAt: "2026-11-24T09:14:06.512Z")

/// A source whose answers a test scripts; `gate` lets a test hold an answer back to observe the loading state.
actor FakeSource: AccountSource {
  private var answers: [Result<Account, ApiError>]
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var held = false
  private(set) var calls = 0

  init(_ answers: [Result<Account, ApiError>]) { self.answers = answers }

  func hold() { held = true }
  func release() {
    held = false
    let w = waiters
    waiters = []
    for c in w { c.resume() }
  }

  func account(id: Int) async -> Result<Account, ApiError> {
    calls += 1
    if held { await withCheckedContinuation { waiters.append($0) } }
    return answers.isEmpty ? .failure(.network(endpoint: "e", reason: .failed)) : answers.removeFirst()
  }
}
