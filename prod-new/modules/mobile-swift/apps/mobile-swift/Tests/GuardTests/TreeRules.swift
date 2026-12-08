import Foundation

/// Rules over the WHOLE tree (they compare two places), as opposed to `Rules`, which look at one file.
enum TreeRules {
  static let names = [
    "dependencies", "privacy-manifest", "a11y-identifiers", "a11y-rendered", "xcode-products", "view-contract", "intents",
  ]

  static func run(_ files: [SourceFile], extraPaths: [String] = []) -> [Finding] {
    var out: [Finding] = []
    let byPath = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    let all = files.map(\.path) + extraPaths

    // dependencies: ZERO third-party packages. `Package.swift` declares none and no lockfile exists (there is nothing to pin).
    if let manifest = byPath["Package.swift"] {
      for l in lines("\\.package\\s*\\(", in: manifest.code) {
        out.append(Finding(rule: "dependencies", path: "Package.swift", line: l))
      }
      if lines("dependencies:\\s*\\[\\s*\\]", in: manifest.code).isEmpty {
        out.append(Finding(rule: "dependencies", path: "Package.swift", line: 1))
      }
    } else {
      out.append(Finding(rule: "dependencies", path: "Package.swift", line: 1))
    }
    for p in all where p == "Package.resolved" || p.hasSuffix("/Package.resolved") {
      out.append(Finding(rule: "dependencies", path: p, line: 1))
    }

    // privacy-manifest: required keys present, and the declared required-reason API categories are EXACTLY the ones the code uses.
    let categories: [(String, String)] = [
      (
        "NSPrivacyAccessedAPICategoryFileTimestamp",
        "\\b(creationDate|modificationDate|fileModificationDate|fileCreationDate|creationDateKey|contentModificationDateKey|contentAccessDateKey|fstat|lstat|getattrlist|fgetattrlist|stat)\\s*(\\(|\\b)"
      ),
      ("NSPrivacyAccessedAPICategorySystemBootTime", "\\b(systemUptime|mach_absolute_time|clock_gettime)\\b"),
      (
        "NSPrivacyAccessedAPICategoryDiskSpace",
        "\\b(volumeAvailableCapacity\\w*|volumeTotalCapacity|systemFreeSize|systemSize|statfs|statvfs)\\b"
      ),
      ("NSPrivacyAccessedAPICategoryActiveKeyboards", "\\bactiveInputModes\\b"),
      ("NSPrivacyAccessedAPICategoryUserDefaults", "\\b(UserDefaults|NSUserDefaults)\\b|@AppStorage"),
    ]
    let manifestPath = "Config/PrivacyInfo.xcprivacy"
    if let manifest = byPath[manifestPath] {
      for key in ["NSPrivacyTracking", "NSPrivacyTrackingDomains", "NSPrivacyCollectedDataTypes", "NSPrivacyAccessedAPITypes"]
      where lines("<key>\(key)</key>", in: manifest.text).isEmpty {
        out.append(Finding(rule: "privacy-manifest", path: manifestPath, line: 1))
      }
      if lines("<key>NSPrivacyTracking</key>\\s*<false/>", in: manifest.text).isEmpty {
        out.append(Finding(rule: "privacy-manifest", path: manifestPath, line: 1))
      }
      for (category, pattern) in categories {
        let used = files.contains { Scope.prod($0.path) && !lines(pattern, in: $0.code).isEmpty }
        let declared = !lines(
          "<key>NSPrivacyAccessedAPIType</key>\\s*<string>\(category)</string>\\s*<key>NSPrivacyAccessedAPITypeReasons</key>\\s*<array>\\s*<string>[A-Z0-9.]+</string>",
          in: manifest.text
        ).isEmpty
        if used != declared { out.append(Finding(rule: "privacy-manifest", path: manifestPath, line: 1)) }
      }
    } else {
      out.append(Finding(rule: "privacy-manifest", path: manifestPath, line: 1))
    }

    // a11y-identifiers: an identifier is applied in ONE place (`Sources/App/A11y.swift`) from view-state data, never from a literal;
    // every constant of `AccessibilityID` is named by a test of the Presentation target.
    for f in files where Scope.views(f.path) {
      for l in lines("accessibilityIdentifier\\s*\\(", in: f.code) {
        let ok =
          f.path == "Sources/App/A11y.swift" && !lines("accessibilityIdentifier\\(data\\.identifier\\)", in: f.code).isEmpty
        if !ok { out.append(Finding(rule: "a11y-identifiers", path: f.path, line: l)) }
      }
    }
    if let ids = byPath["Sources/Presentation/AccessibilityID.swift"] {
      let names = captures("static let (\\w+) = \"", in: ids.code)
      let tests = files.filter { $0.path.hasPrefix("Tests/PresentationTests/") }.map(\.text).joined(separator: "\n")
      for name in Set(names) where lines("AccessibilityID\\.\(name)\\b", in: tests).isEmpty {
        out.append(Finding(rule: "a11y-identifiers", path: ids.path, line: 1))
      }
    }

    // a11y-rendered: every field of the `A11y` data is rendered by `Sources/App/A11y.swift` (`data.<field>`), the live announcement is posted
    // there and nowhere else, and the adapter reads `announcement.text`: a field nothing renders is a promise nobody keeps.
    if let data = byPath["Sources/Presentation/A11y.swift"], let adapter = byPath["Sources/App/A11y.swift"] {
      let body = data.code.components(separatedBy: "public struct A11y").last ?? ""
      let fields = captures("public let (\\w+)\\s*:", in: body)
      if fields.isEmpty { out.append(Finding(rule: "a11y-rendered", path: data.path, line: 1)) }
      for field in fields where lines("\\bdata\\.\(field)\\b", in: adapter.code).isEmpty {
        out.append(Finding(rule: "a11y-rendered", path: adapter.path, line: 1))
      }
      if lines("\\bannouncement\\.text\\b", in: adapter.code).isEmpty
        || lines("AccessibilityNotification", in: adapter.code).isEmpty
      {
        out.append(Finding(rule: "a11y-rendered", path: adapter.path, line: 1))
      }
    } else {
      out.append(Finding(rule: "a11y-rendered", path: "Sources/App/A11y.swift", line: 1))
    }
    for f in files where Scope.views(f.path) && f.path != "Sources/App/A11y.swift" {
      for l in lines("AccessibilityNotification|UIAccessibility\\.post", in: f.code) {
        out.append(Finding(rule: "a11y-rendered", path: f.path, line: l))
      }
    }

    // xcode-products: every module the Xcode shell imports, other than a system one, is a library PRODUCT the package declares (the app
    // target can only link products).
    if let manifest = byPath["Package.swift"] {
      let products = Set(captures("\\.library\\(\\s*name:\\s*\"(\\w+)\"", in: manifest.text))
      let system: Set<String> = ["Foundation", "FoundationNetworking", "SwiftUI", "Security", "UIKit", "Combine", "OSLog"]
      for f in files where f.path.hasPrefix("Xcode/") {
        for module in captures("(?m)^\\s*(?:@\\w+\\s+)?import\\s+(\\w+)", in: f.code)
        where !system.contains(module) && !products.contains(module) {
          out.append(Finding(rule: "xcode-products", path: f.path, line: 1))
        }
      }
    }

    // view-contract: the views draw every kind of the view-state (a `case .<kind>` for each), so a new kind is a red build.
    if let state = byPath["Sources/Presentation/AccountViewState.swift"], let screen = byPath["Sources/App/AccountScreen.swift"] {
      let kinds =
        captures("enum Kind[^{]*\\{\\s*case ([\\w, ]+)\\}", in: state.code).first?.split(separator: ",").map {
          $0.trimmingCharacters(in: .whitespaces)
        } ?? []
      if kinds.isEmpty { out.append(Finding(rule: "view-contract", path: state.path, line: 1)) }
      for kind in kinds where lines("case \\.\(kind):", in: screen.code).isEmpty {
        out.append(Finding(rule: "view-contract", path: screen.path, line: 1))
      }
    } else {
      out.append(Finding(rule: "view-contract", path: "Sources/App/AccountScreen.swift", line: 1))
    }

    // intents: the only calls a view makes on the model are the members of the two protocols in `ScreenModel.swift`.
    if let model = byPath["Sources/Presentation/ScreenModel.swift"] {
      let members = Set(captures("\\bfunc (\\w+)", in: model.code) + captures("\\bvar (\\w+)\\s*:", in: model.code))
      if members.isEmpty { out.append(Finding(rule: "intents", path: model.path, line: 1)) }
      for f in files where Scope.views(f.path) {
        for receiver in ["intents", "model"] {
          for member in captures("\\b\(receiver)\\.(\\w+)", in: f.code) where !members.contains(member) {
            out.append(Finding(rule: "intents", path: f.path, line: 1))
          }
        }
      }
    } else {
      out.append(Finding(rule: "intents", path: "Sources/Presentation/ScreenModel.swift", line: 1))
    }
    return out
  }
}

/// First capture group of every match.
func captures(_ pattern: String, in text: String) -> [String] {
  guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
  let ns = text as NSString
  return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
    m.numberOfRanges > 1 ? ns.substring(with: m.range(at: 1)) : nil
  }
}
