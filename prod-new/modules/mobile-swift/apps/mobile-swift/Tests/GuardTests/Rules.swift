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
        // a file may name ONE more system module when a platform needs it: nothing else, nowhere else
        let extra: [String: [String]] = ["Sources/App/A11y.swift": ["Accessibility"]]
        let allowed: [String: [String]] = [
          "Core": [], "DesignTokens": [], "Data": ["Core", "Foundation", "FoundationNetworking"],
          "Presentation": ["Core", "Data", "DesignTokens"], "App": ["Presentation", "DesignTokens", "SwiftUI"],
        ]
        guard let base = allowed[String(target)] else { return [1] }
        let ok = base + (extra[f.path] ?? [])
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
        let code = f.code
        var out: [Int] = []
        // 1. keywords that make a decision or leave the declared shapes (`where`, `as`, `is`, loops, a plain `if`, a switch on anything but a path)
        out += lines(
          "(?<![#\\w.])(guard|for|while|repeat|defer|do|try|throw|catch|else|where|as|is)\\b|(?<![#\\w.])if\\b(?!\\s+(let|case)\\b)",
          in: code)
        out += lines("(?<![\\w.])switch\\b(?!\\s+[A-Za-z_][\\w.]*\\s*\\{)", in: code)
        out += lines("\\bcase\\b[^:\\n]*[(,]", in: code)
        out += lines("\\.\\.", in: code)
        out += conditionListViolations(code)
        out += lines("\\bTask\\s*\\{(?!\\s*await\\s+intents\\.\\w+\\(\\)\\s*\\})", in: code)
        // 2. every operator run: only `=` and `->`, and `?` only as optional chaining (`x?.y`)
        out += operatorViolations(code)
        // 3. the allow-list of reachable names
        for (name, line) in nameOccurrences("\\.([A-Za-z_]\\w*)", in: code)
        where !(AppAllowList.members.contains(name) || (adapter && AppAllowList.adapterMembers.contains(name))) {
          out.append(line)
        }
        for (name, line) in nameOccurrences("(?<![.\\w])([A-Za-z_]\\w*)\\s*\\(", in: code)
        where !AppAllowList.calls.contains(name) {
          out.append(line)
        }
        return out
      }),
    Rule(
      name: "availability", applies: Scope.prod,
      check: { f in lines(AvailabilityDeny.pattern, in: f.code) }),
    Rule(
      name: "theme-resolver", applies: { Scope.prod($0) && $0 != "Sources/Presentation/Palette.swift" },
      check: { f in lines("\\bTokens\\s*\\.\\s*(Light|Dark)\\b|Theme\\.palette\\(\\s*\\.(light|dark)\\s*\\)", in: f.code) }),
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

/// (name, line) of the first capture group of every match.
func nameOccurrences(_ pattern: String, in text: String) -> [(String, Int)] {
  guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [("?", -1)] }
  let ns = text as NSString
  return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
    let before = ns.substring(to: m.range.location)
    return (ns.substring(with: m.range(at: 1)), before.reduce(1) { $1 == "\n" ? $0 + 1 : $0 })
  }
}

/// Lines holding an operator run that a view may not use. Allowed: `=` (a binding), `->` (a function type), and `?` directly before `.`
/// and directly after a name or `)` (optional chaining). Everything else (`==`, `??`, `!` in any position, `&&`, `+`, `<`, a ternary
/// `?` in ANY spacing, `...`) is refused.
func operatorViolations(_ code: String) -> [Int] {
  guard let regex = try? NSRegularExpression(pattern: "[-+*/%<>=!&|?^~]+", options: []) else { return [-1] }
  let ns = code as NSString
  var out: [Int] = []
  for m in regex.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
    let run = ns.substring(with: m.range)
    let next =
      m.range.location + m.range.length < ns.length
      ? ns.substring(with: NSRange(location: m.range.location + m.range.length, length: 1)) : ""
    let prev = m.range.location > 0 ? ns.substring(with: NSRange(location: m.range.location - 1, length: 1)) : ""
    let chaining = run == "?" && next == "." && prev.range(of: "[A-Za-z0-9_)\\]]", options: .regularExpression) != nil
    let optionalType =
      run == "?" && prev.range(of: "[A-Za-z0-9_\\]]", options: .regularExpression) != nil
      && [")", ",", "=", "{", "\n", ""].contains(next)
    if run == "=" || run == "->" || chaining || optionalType { continue }
    out.append(ns.substring(to: m.range.location).reduce(1) { $1 == "\n" ? $0 + 1 : $0 })
  }
  return out
}

/// Symbols the code may not name because they are newer than the declared minimum (iOS 17 / macOS 14): a Linux build has no
/// availability gate and would stay green, a Mac build would fail. Add a symbol here when a review finds one.
enum AvailabilityDeny {
  static let pattern =
    "String\\(\\s*validating\\s*:|\\bimport\\s+Synchronization\\b|\\bMutex\\s*<|\\bAtomic\\s*<|\\bInlineArray\\b|\\bRawSpan\\b|\\bMutableSpan\\b|\\bSpan\\s*<|\\bMeshGradient\\b|@Entry\\b|\\bObservations\\s*[<{(]|\\bTask\\s*\\(\\s*name\\s*:|\\.addTask\\s*\\(\\s*name\\s*:|\\bTask\\.immediate\\b|\\bisolated\\s+deinit\\b"
}

/// Lines holding an `if` whose condition has a comma at nesting depth 0 before its `{`: a condition LIST decides in the view. A view
/// `if` takes exactly one clause (`if let x = y` or `if case .z = y`).
func conditionListViolations(_ code: String) -> [Int] {
  let chars = Array(code)
  var out: [Int] = []
  var i = 0
  var line = 1
  func wordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }
  while i < chars.count {
    if chars[i] == "\n" { line += 1 }
    let before = i == 0 ? " " : chars[i - 1]
    let after = i + 2 < chars.count ? chars[i + 2] : " "
    if chars[i] == "i", i + 1 < chars.count, chars[i + 1] == "f", !wordChar(before), before != "#", before != ".",
      !wordChar(after)
    {
      var j = i + 2
      var depth = 0
      var comma = false
      while j < chars.count, !(chars[j] == "{" && depth == 0) {
        if chars[j] == "(" || chars[j] == "[" { depth += 1 }
        if chars[j] == ")" || chars[j] == "]" { depth -= 1 }
        if chars[j] == "," && depth == 0 { comma = true }
        j += 1
      }
      if comma { out.append(line) }
    }
    i += 1
  }
  return out
}
