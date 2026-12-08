// The device adapter of the `TokenStore` port: the ONLY place a credential is stored. Keychain, this device only, readable after
// the first unlock. NOT compiled on Linux (no Security framework) and NOT proven by any Linux gate (README, "Not proven").
// Semantics the port promises and this adapter must keep: "no token" is `.none`; a device that cannot answer yet (locked before the
// first unlock, `errSecInteractionNotAllowed`) is `.unavailable`, never `.none`; a failed save never loses the stored token (update
// first, add only when the item does not exist).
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

    func read() async -> TokenRead {
      var query = base
      query[kSecReturnData as String] = true
      query[kSecMatchLimit as String] = kSecMatchLimitOne
      var item: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &item)
      switch status {
      case errSecSuccess:
        guard let data = item as? Data, let text = String(data: data, encoding: .utf8) else { return .none }
        return .token(text)
      case errSecItemNotFound:
        return .none
      default:
        return .unavailable
      }
    }

    func save(_ token: String) async -> TokenWrite {
      let data = Data(token.utf8)
      let updated = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
      switch updated {
      case errSecSuccess:
        return .done
      case errSecItemNotFound:
        var attributes = base
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return Self.outcome(SecItemAdd(attributes as CFDictionary, nil))
      default:
        return Self.outcome(updated)
      }
    }

    func clear() async -> TokenWrite {
      let status = SecItemDelete(base as CFDictionary)
      return status == errSecItemNotFound ? .done : Self.outcome(status)
    }

    private static func outcome(_ status: OSStatus) -> TokenWrite {
      switch status {
      case errSecSuccess: return .done
      case errSecInteractionNotAllowed: return .unavailable
      default: return .failed
      }
    }
  }
#endif
