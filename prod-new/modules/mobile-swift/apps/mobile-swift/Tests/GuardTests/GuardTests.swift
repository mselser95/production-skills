import Foundation
import Testing

// The guard of the template, in the web-vue style: every rule has a BAD fixture it must flag and a GOOD fixture it must pass, and
// the live tree must have no finding. The fixtures that look like secrets are assembled from parts so this file is not itself one.
// Trust model: the rules guard against the mistakes of an ordinary maintainer, not against a deliberate evasion.

struct Fixture: Sendable {
  let rule: String
  let path: String
  let bad: String
  let good: String
}

let akia = "AKI" + "A" + String(repeating: "Q", count: 16)
let pem = "-----BEGIN " + "RSA PRIVATE KEY-----"
let ghToken = "ghp" + "_" + String(repeating: "a", count: 36)

let fixtures: [Fixture] = [
  Fixture(rule: "secrets", path: "Sources/Data/Keys.swift", bad: "let id = \"\(akia)\"\n", good: "let id = \"not a key\"\n"),
  Fixture(rule: "secrets", path: "Sources/Data/Keys.swift", bad: "// \(pem)\n", good: "// a key lives in the Keychain\n"),
  Fixture(rule: "secrets", path: "Sources/Data/Keys.swift", bad: "let t = \"\(ghToken)\"\n", good: "let t = 1\n"),
  Fixture(
    rule: "secrets", path: "Sources/Data/Keys.swift", bad: "let apiKey = \"abcdef0123456789abcdef\"\n",
    good: "let apiKey = \"\"\n"),
  Fixture(
    rule: "secrets", path: "Config/Info.plist", bad: "<key>ClientSecret</key>\n<string>hunter2hunter2</string>\n",
    good: "<key>CFBundleVersion</key>\n<string>1</string>\n"),
  Fixture(
    rule: "http-endpoint", path: "Sources/Data/Base.swift", bad: "let base = \"http://api.example.test\"\n",
    good: "let base = \"https://api.example.test\"\n"),
  Fixture(
    rule: "http-endpoint", path: "Config/Info.plist", bad: "<string>http://api.example.test</string>\n",
    good: "<string>https://api.example.test</string>\n"),
  Fixture(
    rule: "ats", path: "Config/Info.plist", bad: "<key>NSAppTransportSecurity</key>\n<dict/>\n",
    good: "<key>ApiBaseURL</key>\n<string>https://api.example.test</string>\n"),
  Fixture(
    rule: "ats", path: "Config/Info.plist", bad: "<key>NSAllowsArbitraryLoads</key>\n<true/>\n",
    good: "<key>ITSAppUsesNonExemptEncryption</key>\n<false/>\n"),
  Fixture(
    rule: "ats", path: "Config/Info.plist", bad: "<key>ApiBaseURL</key>\n<string>ws://x.test</string>\n",
    good: "<key>ApiBaseURL</key>\n<string>https://x.test</string>\n"),
  Fixture(
    rule: "no-userdefaults", path: "Xcode/Store.swift", bad: "let d = UserDefaults.standard\n",
    good: "let d = \"UserDefaults is refused\" // UserDefaults\n"),
  Fixture(
    rule: "no-userdefaults", path: "Sources/App/V.swift", bad: "@AppStorage(\"t\") var t = \"\"\n", good: "@State var t = \"\"\n"),
  Fixture(rule: "no-print", path: "Sources/Data/C.swift", bad: "print(response)\n", good: "let s = \"print(x)\"\n"),
  Fixture(
    rule: "no-print", path: "Sources/Data/C.swift", bad: "NSLog(\"%@\", body)\n", good: "// NSLog is refused\nlet blueprint = 1\n"
  ),
  Fixture(rule: "no-print", path: "Sources/Data/C.swift", bad: "let s = \"\\(dump(x))\"\n", good: "let s = \"\\(x)\"\n"),
  Fixture(rule: "no-force", path: "Sources/Data/C.swift", bad: "let a = try! f()\n", good: "let a = try? f()\n"),
  Fixture(rule: "no-force", path: "Sources/Data/C.swift", bad: "let a = x as! Int\n", good: "let a = x as? Int\n"),
  Fixture(
    rule: "no-force", path: "Sources/Data/C.swift", bad: "let a = url!.host\n",
    good: "let ok = a != b\nlet n = !flag\nlet s = \"wow!\"\n"),
  Fixture(
    rule: "no-force", path: "Sources/Data/C.swift", bad: "fatalError(\"x\")\n", good: "let fatalErrorCount = 0 // fatalError\n"),
  Fixture(rule: "no-force", path: "Sources/Data/C.swift", bad: "var a: Int! = nil\n", good: "var a: Int? = nil\n"),
  Fixture(rule: "no-force", path: "Sources/Data/C.swift", bad: "let s = \"\\(x!)\"\n", good: "let s = \"\\(x ?? 1)\"\n"),
  Fixture(rule: "no-dynamic-code", path: "Sources/Data/C.swift", bad: "let h = dlopen(path, 1)\n", good: "let dlopenCount = 1\n"),
  Fixture(
    rule: "no-dynamic-code", path: "Sources/Data/C.swift", bad: "let c = NSClassFromString(name)\n",
    good: "let c = \"NSClassFromString\"\n"),
  Fixture(rule: "no-dynamic-code", path: "Sources/Data/C.swift", bad: "import WebKit\n", good: "import Foundation\n"),
  Fixture(
    rule: "no-dynamic-code", path: "Sources/Data/C.swift", bad: "let b = Bundle(path: p)?.load()\n", good: "let b = Bundle.main\n"
  ),
  Fixture(rule: "layering", path: "Sources/Core/X.swift", bad: "import Data\n", good: "// import Data\nlet a = 1\n"),
  Fixture(rule: "layering", path: "Sources/Core/X.swift", bad: "import Foundation\n", good: "let a = 1\n"),
  Fixture(rule: "layering", path: "Sources/Data/X.swift", bad: "import Presentation\n", good: "import Core\nimport Foundation\n"),
  Fixture(rule: "layering", path: "Sources/Presentation/X.swift", bad: "import SwiftUI\n", good: "import Core\nimport Data\n"),
  Fixture(
    rule: "layering", path: "Sources/App/X.swift", bad: "import Data\n",
    good: "import Presentation\nimport SwiftUI\nimport DesignTokens\n"),
  Fixture(
    rule: "layering", path: "Sources/App/X.swift", bad: "import Core\n",
    good: "#if canImport(SwiftUI)\n  import SwiftUI\n#endif\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = a == b\n", good: "let v = a\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = a ? b : c\n", good: "let v = a?.title\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = a && b\n", good: "let v = \"a && b\"\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "if state.ready { x }\n", good: "if let r = state.retry { x }\n"),
  Fixture(
    rule: "thin-views", path: "Sources/App/X.swift", bad: "for r in rows { x }\n", good: "ForEach(rows, id: \\.caption) { x }\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = rows.filter { $0 }\n", good: "let v = rows\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = a + b\n", good: "let f = { (a: Int) -> Int in a }\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = rows.count\n", good: "#if canImport(SwiftUI)\n#endif\n"),
  Fixture(
    rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = t.reduce(0) { $0 }\n",
    good: "switch viewState.kind { case .loading: x }\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = \"\\(a == b)\"\n", good: "let v = \"\\(a)\"\n"),
  // the six ways around the first rule, each now a bad fixture
  Fixture(
    rule: "thin-views", path: "Sources/App/X.swift", bad: "case .loading where viewState.title.hasPrefix(\"x\"):\n",
    good: "case .loading:\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = a ?? b\n", good: "let v = a?.title\n"),
  Fixture(
    rule: "thin-views", path: "Sources/App/X.swift", bad: "switch (a, b) { case (.loading, .ready): c }\n",
    good: "switch viewState.kind { case .ready: c }\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = c ?a: b\n", good: "let v = c\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = !b\n", good: "let v = b\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = b!\n", good: "let v = b\n"),
  Fixture(
    rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = viewState.title.hasPrefix(\"x\")\n",
    good: "let v = viewState.title\n"),
  Fixture(
    rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = viewState.title.uppercased()\n",
    good: "let v = viewState.title\n"),
  Fixture(
    rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = viewState.title.dropLast()\n",
    good: "let v = viewState.title\n"),
  Fixture(
    rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = viewState.rows.reversed()\n", good: "let v = viewState.rows\n"),
  Fixture(
    rule: "thin-views", path: "Sources/App/X.swift", bad: "Button { Task { await intents.refresh(); other() } }\n",
    good: "Button { Task { await intents.refresh() } }\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "let v = a...b\n", good: "let v = a\n"),
  Fixture(
    rule: "thin-views", path: "Sources/App/X.swift", bad: "if let retry = viewState.retry, case .error = viewState.kind { x }\n",
    good: "if let retry = viewState.retry { x }\n"),
  Fixture(
    rule: "thin-views", path: "Sources/App/X.swift", bad: "if case .error = viewState.kind, let r = viewState.retry { x }\n",
    good: "if case .error = viewState.kind { x }\n"),
  Fixture(rule: "thin-views", path: "Sources/App/X.swift", bad: "Text(max(row.text, row.caption))\n", good: "Text(row.text)\n"),
  Fixture(
    rule: "availability", path: "Sources/Data/X.swift", bad: "let s = String(validating: b, as: UTF8.self)\n",
    good: "let s = String(decoding: b, as: UTF8.self)\n"),
  Fixture(rule: "availability", path: "Sources/Data/X.swift", bad: "import Synchronization\n", good: "import Foundation\n"),
  Fixture(rule: "availability", path: "Sources/Data/X.swift", bad: "let m = Mutex<Int>(0)\n", good: "let m = NSLock()\n"),
  Fixture(rule: "availability", path: "Sources/Data/X.swift", bad: "let t = Task(name: \"x\") { }\n", good: "let t = Task { }\n"),
  Fixture(
    rule: "layering", path: "Sources/App/A11y.swift", bad: "import Data\n",
    good: "import Accessibility\nimport Presentation\nimport SwiftUI\n"),
  Fixture(rule: "layering", path: "Sources/App/RootView.swift", bad: "import Accessibility\n", good: "import SwiftUI\n"),
  Fixture(
    rule: "theme-resolver", path: "Sources/App/X.swift", bad: "let c = Tokens.Light.textPrimary\n",
    good: "let c = Theme.palette(a).textPrimary\n"),
  Fixture(
    rule: "theme-resolver", path: "Sources/Presentation/X.swift", bad: "let c = Theme.palette(.light)\n",
    good: "let c = Theme.palette(appearance)\n"),
  Fixture(
    rule: "theme-resolver", path: "Sources/Presentation/X.swift", bad: "let c = Tokens.Dark.surfacePage\n",
    good: "let c = Tokens.Space.insetMd\n"),
  Fixture(rule: "no-raw-values", path: "Sources/App/X.swift", bad: ".padding(8)\n", good: ".padding(Tokens.Space.insetMd)\n"),
  Fixture(
    rule: "no-raw-values", path: "Sources/App/X.swift", bad: ".foregroundColor(.red)\n",
    good: ".foregroundStyle(Color(token: t))\n"),
  Fixture(rule: "no-raw-values", path: "Sources/App/X.swift", bad: "let c = Color.blue\n", good: "let c = token.blue\n"),
  Fixture(rule: "no-raw-values", path: "Sources/App/X.swift", bad: "let c = UIColor(x)\n", good: "let h1 = token\n"),
  Fixture(rule: "no-raw-values", path: "Sources/App/X.swift", bad: ".font(.system(size: lg))\n", good: ".font(.system(.body))\n"),
  Fixture(rule: "no-raw-values", path: "Sources/App/X.swift", bad: "let c = 0xFF0000\n", good: "let c = a.b2\n"),
]

@Suite("Guard rules")
struct GuardRuleTests {
  @Test(arguments: fixtures)
  func badIsFlaggedByThatRuleAndGoodIsNot(fixture: Fixture) throws {
    let rule = try #require(Rules.all.first { $0.name == fixture.rule })
    #expect(rule.applies(fixture.path), "the fixture path must be in the rule's scope")
    let bad = SourceFile(path: fixture.path, text: fixture.bad)
    let good = SourceFile(path: fixture.path, text: fixture.good)
    #expect(!rule.check(bad).isEmpty, "bad fixture not flagged: \(fixture.bad)")
    #expect(rule.check(good).isEmpty, "good fixture flagged: \(fixture.good)")
  }

  @Test func everyRuleHasAtLeastOneBadAndOneGoodFixture() {
    for rule in Rules.all {
      #expect(fixtures.contains { $0.rule == rule.name }, "rule \(rule.name) has no fixture")
    }
    #expect(Set(fixtures.map(\.rule)).isSubset(of: Set(Rules.all.map(\.name))))
  }

  @Test func ruleNamesAreUnique() {
    #expect(Set(Rules.all.map(\.name)).count == Rules.all.count)
  }

  @Test func theAdapterFileMayReduceAndNoOtherView() {
    let rule = Rules.all.first { $0.name == "thin-views" }
    let text = "let v = t.reduce(into: x) { $0.formUnion($1) }\n"
    #expect(rule?.check(SourceFile(path: "Sources/App/A11y.swift", text: text)).isEmpty == true)
    #expect(rule?.check(SourceFile(path: "Sources/App/RootView.swift", text: text)).isEmpty == false)
  }

  @Test func rulesOnlyLookInsideTheirScope() {
    let http = Rules.all.first { $0.name == "http-endpoint" }
    #expect(http?.applies("Tests/DataTests/ApiClientTests.swift") == false)
    #expect(http?.applies("Sources/Data/ApiClient.swift") == true)
    #expect(Rules.all.first { $0.name == "no-raw-values" }?.applies("Sources/Presentation/ButtonViewState.swift") == false)
    #expect(Rules.all.first { $0.name == "secrets" }?.applies("Tests/GuardTests/GuardTests.swift") == false)
  }
}

@Suite("Lexer")
struct LexerTests {
  @Test func commentsAndStringContentsAreBlankedCodeAndInterpolationStay() {
    let s = Lexer.strip("let a = \"x!y\" // z!\nlet b = \"\\(c!)\" /* d! /* e! */ f! */ g\n")
    #expect(!s.contains("x!y") && !s.contains("z!") && !s.contains("d!") && !s.contains("e!") && !s.contains("f!"))
    #expect(s.contains("c!"))
    #expect(s.hasSuffix(" g\n"))
  }

  @Test func rawAndMultilineStringsAndLineNumbers() {
    let src = "let a = #\"\"\"\n  x! \"quoted\"\n  \"\"\"#\nlet b = c!\n"
    let s = Lexer.strip(src)
    #expect(!s.contains("x!"))
    #expect(
      s.split(separator: "\n", omittingEmptySubsequences: false).count
        == src.split(separator: "\n", omittingEmptySubsequences: false).count)
    #expect(lines("!", in: s) == [4])
  }

  @Test func escapedQuotesAndNestedInterpolations() {
    let s = Lexer.strip("let a = \"q\\\"!\" + \"\\(f(\"in!\"))\" + z!\n")
    #expect(!s.contains("q") && !s.contains("in!"))
    #expect(lines("!", in: s) == [1])
    #expect(s.hasSuffix("z!\n"))
  }
}

// MARK: tree rules

let goodTree: [String: String] = [
  "Package.swift":
    "let package = Package(products: [.library(name: \"App\", targets: [\"App\"]), .library(name: \"Core\", targets: [\"Core\"])], dependencies: [], targets: [])\n",
  "Sources/Presentation/A11y.swift":
    "public struct A11y {\n  public let label: String\n  public let identifier: String\n  public init() {}\n}\n",
  "Xcode/Shell.swift": "import SwiftUI\nimport App\nimport Core\n",
  "Config/PrivacyInfo.xcprivacy":
    "<key>NSPrivacyTracking</key>\n<false/>\n<key>NSPrivacyTrackingDomains</key>\n<array/>\n<key>NSPrivacyCollectedDataTypes</key>\n<array/>\n<key>NSPrivacyAccessedAPITypes</key>\n<array/>\n",
  "Sources/Presentation/AccessibilityID.swift":
    "public enum AccessibilityID {\n  public static let screen = \"a\"\n  public static let refresh = \"b\"\n}\n",
  "Tests/PresentationTests/T.swift": "let a = AccessibilityID.screen\nlet b = AccessibilityID.refresh\n",
  "Sources/Presentation/AccountViewState.swift": "public enum Kind: String { case loading, ready }\n",
  "Sources/Presentation/ScreenModel.swift":
    "protocol ScreenIntents {\n  func refresh() async\n}\nprotocol ScreenModel {\n  var viewState: Int { get }\n}\n",
  "Sources/App/AccountScreen.swift": "switch k {\ncase .loading: a\ncase .ready: b\n}\nintents.refresh()\n",
  "Sources/App/A11y.swift":
    "x.accessibilityIdentifier(data.identifier).accessibilityLabel(data.label)\nAccessibilityNotification.Announcement(announcement.text).post()\n",
]

struct TreeFixture: Sendable {
  let rule: String
  let label: String
  let edit: @Sendable ([String: String]) -> [String: String]
}

func replacing(_ path: String, _ old: String, _ new: String) -> @Sendable ([String: String]) -> [String: String] {
  { tree in
    var t = tree
    precondition(t[path]?.contains(old) == true, "the fixture edit must apply: \(path) \(old)")
    t[path] = t[path]?.replacingOccurrences(of: old, with: new)
    return t
  }
}

func removing(_ path: String) -> @Sendable ([String: String]) -> [String: String] {
  { tree in
    var t = tree
    precondition(t.removeValue(forKey: path) != nil)
    return t
  }
}

let treeFixtures: [TreeFixture] = [
  TreeFixture(
    rule: "dependencies", label: "a package",
    edit: replacing("Package.swift", "dependencies: []", "dependencies: [.package(url: \"https://x.test/a\", from: \"1.0.0\")]")),
  TreeFixture(rule: "dependencies", label: "no manifest", edit: removing("Package.swift")),
  TreeFixture(
    rule: "dependencies", label: "a lockfile",
    edit: {
      var t = $0; t["Package.resolved"] = "{}"; return t
    }),
  TreeFixture(rule: "privacy-manifest", label: "no manifest", edit: removing("Config/PrivacyInfo.xcprivacy")),
  TreeFixture(
    rule: "privacy-manifest", label: "tracking on",
    edit: replacing(
      "Config/PrivacyInfo.xcprivacy", "<key>NSPrivacyTracking</key>\n<false/>", "<key>NSPrivacyTracking</key>\n<true/>")),
  TreeFixture(
    rule: "privacy-manifest", label: "a key missing",
    edit: replacing("Config/PrivacyInfo.xcprivacy", "<key>NSPrivacyCollectedDataTypes</key>\n<array/>\n", "")),
  TreeFixture(
    rule: "privacy-manifest", label: "the code uses UserDefaults, the manifest says nothing",
    edit: {
      var t = $0; t["Xcode/S.swift"] = "let d = UserDefaults.standard\n"; return t
    }),
  TreeFixture(
    rule: "privacy-manifest", label: "the code reads a file date",
    edit: {
      var t = $0; t["Sources/Data/F.swift"] = "let d = attrs.fileModificationDate\n"; return t
    }),
  TreeFixture(
    rule: "privacy-manifest", label: "the code reads the uptime",
    edit: {
      var t = $0; t["Sources/Data/F.swift"] = "let d = ProcessInfo.processInfo.systemUptime\n"; return t
    }),
  TreeFixture(
    rule: "privacy-manifest", label: "a category is declared and unused",
    edit: replacing(
      "Config/PrivacyInfo.xcprivacy", "<key>NSPrivacyAccessedAPITypes</key>\n<array/>",
      "<key>NSPrivacyAccessedAPITypes</key>\n<array><dict><key>NSPrivacyAccessedAPIType</key>\n<string>NSPrivacyAccessedAPICategoryUserDefaults</string>\n<key>NSPrivacyAccessedAPITypeReasons</key>\n<array>\n<string>CA92.1</string></array></dict></array>"
    )),
  TreeFixture(
    rule: "a11y-identifiers", label: "a literal in a view",
    edit: {
      var t = $0; t["Sources/App/V.swift"] = "Text(\"x\").accessibilityIdentifier(\"raw\")\n"; return t
    }),
  TreeFixture(
    rule: "a11y-identifiers", label: "the adapter applies something else",
    edit: replacing("Sources/App/A11y.swift", "data.identifier", "\"raw\"")),
  TreeFixture(
    rule: "a11y-identifiers", label: "a constant no test names",
    edit: replacing("Tests/PresentationTests/T.swift", "AccessibilityID.refresh", "AccessibilityID.screen")),
  TreeFixture(
    rule: "a11y-rendered", label: "a field nothing renders",
    edit: replacing(
      "Sources/Presentation/A11y.swift", "public let identifier: String",
      "public let identifier: String\n  public let hint: String")),
  TreeFixture(
    rule: "a11y-rendered", label: "the adapter stops posting the announcement",
    edit: replacing("Sources/App/A11y.swift", "AccessibilityNotification.Announcement(announcement.text).post()", "")),
  TreeFixture(
    rule: "a11y-rendered", label: "a view posts its own notification",
    edit: {
      var t = $0; t["Sources/App/V.swift"] = "AccessibilityNotification.Announcement(x).post()\n"; return t
    }),
  TreeFixture(
    rule: "xcode-products", label: "the shell imports a target that is no product",
    edit: replacing("Xcode/Shell.swift", "import Core", "import Data")),
  TreeFixture(
    rule: "xcode-products", label: "a product is removed",
    edit: replacing("Package.swift", ", .library(name: \"Core\", targets: [\"Core\"])", "")),
  TreeFixture(
    rule: "view-contract", label: "a view-state kind the screen does not draw",
    edit: replacing("Sources/Presentation/AccountViewState.swift", "case loading, ready", "case loading, ready, empty")),
  TreeFixture(rule: "view-contract", label: "no screen", edit: removing("Sources/App/AccountScreen.swift")),
  TreeFixture(
    rule: "intents", label: "a call that is not an intent",
    edit: replacing("Sources/App/AccountScreen.swift", "intents.refresh()", "intents.resetEverything()")),
  TreeFixture(
    rule: "intents", label: "the model is reached for something else",
    edit: {
      var t = $0; t["Sources/App/R.swift"] = "model.state.mutate()\n"; return t
    }),
  TreeFixture(rule: "intents", label: "no protocol file", edit: removing("Sources/Presentation/ScreenModel.swift")),
]

func tree(_ t: [String: String]) -> [Finding] {
  TreeRules.run(
    t.map { SourceFile(path: $0.key, text: $0.value) }.sorted { $0.path < $1.path },
    extraPaths: t.keys.filter { $0.hasSuffix("Package.resolved") })
}

@Suite("Guard tree rules")
struct GuardTreeTests {
  @Test func theGoodTreeIsClean() { #expect(tree(goodTree).isEmpty, "\(tree(goodTree))") }

  @Test(arguments: treeFixtures.map(\.label))
  func eachBadTreeIsFlaggedByItsRule(label: String) throws {
    let fixture = try #require(treeFixtures.first { $0.label == label })
    let findings = tree(fixture.edit(goodTree))
    #expect(findings.contains { $0.rule == fixture.rule }, "not flagged: \(label) -> \(findings)")
  }

  @Test func everyTreeRuleHasABadFixture() {
    for name in TreeRules.names { #expect(treeFixtures.contains { $0.rule == name }, "tree rule \(name) has no fixture") }
  }
}

// MARK: the live tree

func packageRoot() -> URL {
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}

func liveFiles() throws -> (files: [SourceFile], paths: [String]) {
  let root = packageRoot().standardizedFileURL
  var files: [SourceFile] = []
  var paths: [String] = []
  let skip: Set<String> = [".build", ".cache", ".swiftpm", ".git"]
  guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
    return ([], [])
  }
  for case let url as URL in walker {
    let rel = String(url.standardizedFileURL.path.dropFirst(root.path.count + 1))
    if skip.contains(rel.split(separator: "/").first.map(String.init) ?? "") { walker.skipDescendants(); continue }
    guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
    paths.append(rel)
    if rel.hasSuffix(".swift") || rel.hasSuffix(".plist") || rel.hasSuffix(".xcprivacy") {
      files.append(SourceFile(path: rel, text: try String(contentsOf: url, encoding: .utf8)))
    }
  }
  return (files.sorted { $0.path < $1.path }, paths)
}

@Suite("Guard on the live tree")
struct LiveTreeTests {
  @Test func theTreeIsLargeEnoughToMeanSomething() throws {
    let live = try liveFiles()
    #expect(live.files.count >= 30, "found \(live.files.count) files: the walk is broken or the tree is gone")
    #expect(live.files.contains { $0.path == "Sources/App/RootView.swift" })
    #expect(live.files.contains { $0.path == "Config/Info.plist" })
  }

  @Test func noFileRuleFindsAnything() throws {
    let findings = Rules.run(try liveFiles().files)
    #expect(findings.isEmpty, "\(findings)")
  }

  @Test func noTreeRuleFindsAnything() throws {
    let live = try liveFiles()
    let findings = TreeRules.run(live.files, extraPaths: live.paths)
    #expect(findings.isEmpty, "\(findings)")
  }
}
