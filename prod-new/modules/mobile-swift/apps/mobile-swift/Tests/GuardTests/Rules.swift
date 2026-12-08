import Foundation

struct SourceFile: Sendable {
  /// Relative to the package root, with `/`: `Sources/App/RootView.swift`.
  let path: String
  let text: String
  /// Comments and string contents blanked (see `Lexer`).
  var code: String { Lexer.strip(text) }
}

struct Finding: Equatable, Sendable {
  let rule: String
  let path: String
  let line: Int
}

struct Rule: Sendable {
  let name: String
  let applies: @Sendable (String) -> Bool
  let check: @Sendable (SourceFile) -> [Int]
}

/// Every line (1-based) where the pattern matches.
func lines(_ pattern: String, in text: String) -> [Int] {
  guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [-1] }
  let ns = text as NSString
  var out: [Int] = []
  for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
    let before = ns.substring(to: m.range.location)
    out.append(before.reduce(1) { $1 == "\n" ? $0 + 1 : $0 })
  }
  return out
}

func under(_ path: String, _ prefixes: [String]) -> Bool { prefixes.contains { path.hasPrefix($0) } }

enum Scope {
  /// Shipped Swift: the package sources and the Xcode shell.
  static let prod: @Sendable (String) -> Bool = { under($0, ["Sources/", "Xcode/"]) && $0.hasSuffix(".swift") }
  static let views: @Sendable (String) -> Bool = { $0.hasPrefix("Sources/App/") && $0.hasSuffix(".swift") }
  /// Everything a person edits, except this guard (its fixtures are built from parts but are still bad examples).
  static let everything: @Sendable (String) -> Bool = {
    !$0.hasPrefix("Tests/GuardTests/") && ($0.hasSuffix(".swift") || $0.hasSuffix(".plist") || $0.hasSuffix(".xcprivacy"))
  }
  /// What ships: the sources, the Xcode shell, the manifest and the plists.
  static let shipped: @Sendable (String) -> Bool = {
    ($0 == "Package.swift") || under($0, ["Sources/", "Xcode/"]) && $0.hasSuffix(".swift") || under($0, ["Config/"])
  }
  static let plist: @Sendable (String) -> Bool = { $0.hasPrefix("Config/") && $0.hasSuffix(".plist") }
}

enum Rules {
  static func alt(_ words: [String]) -> String { "(" + words.joined(separator: "|") + ")" }

  static let all: [Rule] = [
    Rule(
      name: "secrets", applies: Scope.everything,
      check: { f in
        let patterns = [
          "AKIA[0-9A-Z]{16}", "-----BEGIN [A-Z ]*PRIVATE KEY-----", "gh[pousr]_[A-Za-z0-9]{30,}",
          "sk_(live|test)_[A-Za-z0-9]{16,}",
          "eyJ[A-Za-z0-9_-]{10,}\\.eyJ[A-Za-z0-9_-]{10,}\\.",
          "(?i)(api[_-]?key|secret|passw(or)?d|token|bearer)\\w*\"?\\s*[:=]\\s*\"[A-Za-z0-9+/=_.\\-]{12,}\"",
          "<key>[^<]*(?i:secret|password|token|apikey)[^<]*</key>\\s*<string>[^<]{8,}</string>",
        ]
        return patterns.flatMap { lines($0, in: f.text) }
      }),
    Rule(
      name: "http-endpoint", applies: Scope.shipped,
      check: { f in lines("http://", in: f.text) }),
    Rule(
      name: "ats", applies: Scope.plist,
      check: { f in
        let keys = [
          "NSAppTransportSecurity", "NSAllowsArbitraryLoads", "NSAllowsLocalNetworking", "NSExceptionDomains",
          "NSAllowsArbitraryLoadsInWebContent",
          "NSExceptionAllowsInsecureHTTPLoads", "NSTemporaryExceptionAllowsInsecureHTTPLoads",
          "NSThirdPartyExceptionAllowsInsecureHTTPLoads",
          "NSIncludesSubdomains",
        ]
        let base = lines("<key>ApiBaseURL</key>\\s*<string>(?!https://)", in: f.text)
        return keys.flatMap { lines("<key>\($0)</key>", in: f.text) } + base
      }),
    Rule(
      name: "no-userdefaults", applies: Scope.prod,
      check: { f in lines("\\b(UserDefaults|NSUserDefaults|NSUbiquitousKeyValueStore)\\b|@AppStorage|@SceneStorage", in: f.code) }
    ),
    Rule(
      name: "no-print", applies: Scope.prod,
      check: { f in
        lines("(?<![\\w.])(print|debugPrint|NSLog|dump|os_log|vprint)\\s*\\(|\\bLogger\\s*\\(|\\bOSLog\\b", in: f.code)
      }),
    Rule(
      name: "no-force", applies: Scope.prod,
      check: { f in
        // `!` straight after a name, `)`, `]` or `}` that is not `!=`: a force unwrap, `try!`, `as!`, an implicitly unwrapped type.
        lines("(?<=[\\w\\)\\]\\}])!(?!=)", in: f.code)
          + lines("\\b(fatalError|preconditionFailure|unsafelyUnwrapped|unsafeBitCast|unsafeDowncast)\\b", in: f.code)
      }),
    Rule(
      name: "no-dynamic-code", applies: Scope.prod,
      check: { f in
        let names = [
          "dlopen", "dlsym", "NSClassFromString", "NSSelectorFromString", "NSExpression", "JSContext", "JavaScriptCore",
          "WKWebView", "WebKit",
          "evaluateJavaScript", "NSTask", "posix_spawn", "execv", "execve", "popen", "CFBundleLoadExecutable", "NSBundle",
        ]
        return lines(
          "\\b\(alt(names))\\b|\\bBundle\\s*\\([^)]*\\)\\??\\.load\\b|\\bProcess\\s*\\(|(?<![.\\w])system\\s*\\(|\\bSelector\\s*\\(",
          in: f.code)
      }),
    Rule(
      name: "layering", applies: { under($0, ["Sources/"]) && $0.hasSuffix(".swift") },
      check: { f in
        let target = f.path.split(separator: "/")[1]
        let allowed: [String: [String]] = [
          "Core": [], "DesignTokens": [], "Data": ["Core", "Foundation", "FoundationNetworking"],
          "Presentation": ["Core", "Data", "DesignTokens"], "App": ["Presentation", "DesignTokens", "SwiftUI"],
        ]
        guard let ok = allowed[String(target)] else { return [1] }
        var out: [Int] = []
        for (i, line) in f.code.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
          let t = line.trimmingCharacters(in: .whitespaces)
          guard t.hasPrefix("import ") || t.hasPrefix("@testable import ") || t.hasPrefix("@_exported import ") else { continue }
          let module = t.split(separator: " ").last.map(String.init) ?? ""
          if !ok.contains(module.split(separator: ".").first.map(String.init) ?? module) { out.append(i + 1) }
        }
        return out
      }),
    Rule(
      name: "thin-views", applies: Scope.views,
      check: { f in
        let adapter = f.path.hasSuffix("/A11y.swift")
        let banned =
          "(?<![#\\w.])(guard|for|while|repeat|defer|do|try|throw|catch|else)\\b|(?<![#\\w.])if\\b(?!\\s+(let|case)\\b)|==|!=|<=|>=|&&|\\|\\||\\s\\?\\s|\\s[-+*/%]\\s|\\s[<>]\\s|\\.\\.[.<]"
        let calls =
          "\\.(map|filter|flatMap|compactMap|sorted|sort|contains|first|last|count|isEmpty|min|max|joined|split|append|insert|remove\\w*|prefix|suffix|dropFirst)\\b"
        return lines(banned, in: f.code) + lines(calls, in: f.code) + (adapter ? [] : lines("\\.reduce\\b", in: f.code))
      }),
    Rule(
      name: "no-raw-values", applies: Scope.views,
      check: { f in
        let colours =
          "UIColor|NSColor|#colorLiteral|\\bColor\\s*\\((white|hue|red|\\.display)|(?<![\\w\\)\\]])\\.(red|green|blue|yellow|orange|purple|pink|gray|grey|black|white|cyan|mint|teal|indigo|brown|clear)\\b|\\bColor\\.(red|green|blue|yellow|orange|purple|pink|gray|grey|black|white|cyan|mint|teal|indigo|brown|clear|primary|secondary)\\b"
        return lines("(?<![\\w.$])[0-9]", in: f.code) + lines(colours, in: f.code)
          + lines("\\.system\\(\\s*size\\b|\\.custom\\(", in: f.code)
      }),
  ]

  static func run(_ files: [SourceFile]) -> [Finding] {
    var out: [Finding] = []
    for rule in all {
      for f in files where rule.applies(f.path) {
        for l in Set(rule.check(f)).sorted() { out.append(Finding(rule: rule.name, path: f.path, line: l)) }
      }
    }
    return out
  }
}
