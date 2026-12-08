// The device adapter of the `TokenStore` port: the ONLY place a credential is stored. Keychain, this device only, readable after
// the first unlock. NOT compiled on Linux (no Security framework) and NOT proven by any Linux gate (README, "Not proven").
// It only translates: the DECISIONS (update first, add when missing, retry the update once on a duplicate, a locked device is
// `unavailable` and never `none`, nothing is deleted before it is replaced) are `Core.TokenFlow`, tested on Linux.
#if canImport(Security)
  import Core
  import Foundation
  import Security

  struct KeychainTokenStore: TokenStore {
    private static func base() -> [String: Any] {
      [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.token",
        kSecAttrAccount as String: "api",
      ]
    }

    private static func status(_ code: OSStatus) -> ItemStatus {
      switch code {
      case errSecSuccess: return .success
      case errSecItemNotFound: return .notFound
      case errSecDuplicateItem: return .duplicate
      case errSecInteractionNotAllowed: return .interactionNotAllowed
      default: return .other
      }
    }

    private struct Backend: ItemBackend {
      func update(_ data: [UInt8]) -> ItemStatus {
        KeychainTokenStore.status(
          SecItemUpdate(KeychainTokenStore.base() as CFDictionary, [kSecValueData as String: Data(data)] as CFDictionary))
      }

      func add(_ data: [UInt8]) -> ItemStatus {
        var attributes = KeychainTokenStore.base()
        attributes[kSecValueData as String] = Data(data)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return KeychainTokenStore.status(SecItemAdd(attributes as CFDictionary, nil))
      }
    }

    func read() async -> TokenRead {
      var query = Self.base()
      query[kSecReturnData as String] = true
      query[kSecMatchLimit as String] = kSecMatchLimitOne
      var item: CFTypeRef?
      let code = SecItemCopyMatching(query as CFDictionary, &item)
      return TokenFlow.read(status: Self.status(code), data: (item as? Data).map { [UInt8]($0) })
    }

    func save(_ token: String) async -> TokenWrite {
      TokenFlow.save(token, backend: Backend())
    }

    func clear() async -> TokenWrite {
      let code = SecItemDelete(Self.base() as CFDictionary)
      return code == errSecItemNotFound || code == errSecSuccess
        ? .done : (code == errSecInteractionNotAllowed ? .unavailable : .failed)
    }
  }
#endif
