/// The outcome of one operation on the stored credential item, as the device adapter reports it (the adapter maps the platform's
/// status codes to these). Keeping the flow HERE, over this small port, is what lets Linux test the save and read decisions that the
/// uncompilable Keychain adapter used to hold.
public enum ItemStatus: Equatable, Sendable {
  case success
  case notFound
  /// An add found the item already there: another add won a race.
  case duplicate
  /// The device cannot answer yet (locked before the first unlock).
  case interactionNotAllowed
  case other
}

public protocol ItemBackend: Sendable {
  func update(_ data: [UInt8]) -> ItemStatus
  func add(_ data: [UInt8]) -> ItemStatus
}

public enum TokenFlow {
  /// Update first; add only when the item is missing; when the add reports a duplicate (a race), update ONCE more. Nothing is ever deleted
  /// before it is replaced, so a failed save keeps the token that was stored. A locked device is `unavailable`, never `failed`.
  public static func save(_ token: String, backend: some ItemBackend) -> TokenWrite {
    let data = Array(token.utf8)
    switch backend.update(data) {
    case .notFound:
      switch backend.add(data) {
      case .duplicate: return write(backend.update(data))
      case let other: return write(other)
      }
    case let other:
      return write(other)
    }
  }

  /// The read decision: a found item is the token (an item that is not UTF-8 text is no token); not found is `none`; ANYTHING else
  /// (locked, interaction not allowed, an unknown status) is `unavailable`, never `none`: a caller must not treat "cannot tell" as signed out.
  public static func read(status: ItemStatus, data: [UInt8]?) -> TokenRead {
    switch status {
    case .success:
      guard let data else { return .none }
      let text = String(decoding: data, as: UTF8.self)
      return Array(text.utf8) == data ? .token(text) : .none
    case .notFound:
      return .none
    case .duplicate, .interactionNotAllowed, .other:
      return .unavailable
    }
  }

  static func write(_ status: ItemStatus) -> TokenWrite {
    switch status {
    case .success: return .done
    case .interactionNotAllowed: return .unavailable
    case .notFound, .duplicate, .other: return .failed
    }
  }
}
