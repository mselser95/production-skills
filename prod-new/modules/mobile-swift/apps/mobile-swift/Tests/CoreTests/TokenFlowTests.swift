import Testing

@testable import Core

/// A scripted item: each call answers the next status of its script and is recorded.
final class ScriptedItem: ItemBackend, @unchecked Sendable {
  private var updates: [ItemStatus]
  private var adds: [ItemStatus]
  private(set) var calls: [String] = []

  init(updates: [ItemStatus], adds: [ItemStatus] = []) {
    self.updates = updates
    self.adds = adds
  }

  func update(_ data: [UInt8]) -> ItemStatus {
    calls.append("update")
    return updates.isEmpty ? .other : updates.removeFirst()
  }

  func add(_ data: [UInt8]) -> ItemStatus {
    calls.append("add")
    return adds.isEmpty ? .other : adds.removeFirst()
  }
}

@Suite("TokenFlow")
struct TokenFlowTests {
  @Test func anExistingItemIsUpdatedAndNothingIsAdded() {
    let item = ScriptedItem(updates: [.success])
    #expect(TokenFlow.save("t", backend: item) == .done)
    #expect(item.calls == ["update"])
  }

  @Test func aMissingItemIsAdded() {
    let item = ScriptedItem(updates: [.notFound], adds: [.success])
    #expect(TokenFlow.save("t", backend: item) == .done)
    #expect(item.calls == ["update", "add"])
  }

  @Test func anAddThatReportsADuplicateRetriesTheUpdateOnce() {
    let item = ScriptedItem(updates: [.notFound, .success], adds: [.duplicate])
    #expect(TokenFlow.save("t", backend: item) == .done)
    #expect(item.calls == ["update", "add", "update"])
  }

  @Test func aSecondRaceIsNotRetriedForever() {
    let item = ScriptedItem(updates: [.notFound, .notFound], adds: [.duplicate])
    #expect(TokenFlow.save("t", backend: item) == .failed)
    #expect(item.calls == ["update", "add", "update"])
  }

  @Test func aLockedDeviceIsUnavailableAtEveryStep() {
    #expect(TokenFlow.save("t", backend: ScriptedItem(updates: [.interactionNotAllowed])) == .unavailable)
    #expect(TokenFlow.save("t", backend: ScriptedItem(updates: [.notFound], adds: [.interactionNotAllowed])) == .unavailable)
    #expect(
      TokenFlow.save("t", backend: ScriptedItem(updates: [.notFound, .interactionNotAllowed], adds: [.duplicate])) == .unavailable
    )
  }

  @Test func anyOtherFailureIsAFailureAndTheBackendHasNoDelete() {
    #expect(TokenFlow.save("t", backend: ScriptedItem(updates: [.other])) == .failed)
    #expect(TokenFlow.save("t", backend: ScriptedItem(updates: [.notFound], adds: [.other])) == .failed)
  }

  @Test func readSeparatesNoTokenFromCannotTell() {
    #expect(TokenFlow.read(status: .success, data: Array("abc".utf8)) == .token("abc"))
    #expect(TokenFlow.read(status: .success, data: nil) == .none)
    #expect(TokenFlow.read(status: .success, data: [0xFF, 0xFE]) == .none)
    #expect(TokenFlow.read(status: .notFound, data: nil) == .none)
    for status in [ItemStatus.interactionNotAllowed, .duplicate, .other] {
      #expect(TokenFlow.read(status: status, data: nil) == .unavailable)
    }
  }
}
