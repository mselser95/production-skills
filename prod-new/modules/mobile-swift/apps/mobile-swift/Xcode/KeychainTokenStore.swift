// The device adapter of the `TokenStore` port: the ONLY place a credential is stored. Keychain, this device only, readable after
// the first unlock. NOT compiled on Linux (no Security framework) and NOT proven by any Linux gate (README, "Not proven").
#if canImport(Security)
  import Core
  import Foundation
  import Security

  struct KeychainTokenStore: TokenStore {
    private static let service = "app.token"
    private static let account = "api"

    private var base: [String: Any] {
      [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: Self.service,
        kSecAttrAccount as String: Self.account,
      ]
    }

    func token() async -> String? {
      var query = base
      query[kSecReturnData as String] = true
      query[kSecMatchLimit as String] = kSecMatchLimitOne
      var item: CFTypeRef?
      guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
        return nil
      }
      return String(data: data, encoding: .utf8)
    }

    func save(_ token: String) async {
      await clear()
      var attributes = base
      attributes[kSecValueData as String] = Data(token.utf8)
      attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      SecItemAdd(attributes as CFDictionary, nil)
    }

    func clear() async {
      SecItemDelete(base as CFDictionary)
    }
  }
#endif
