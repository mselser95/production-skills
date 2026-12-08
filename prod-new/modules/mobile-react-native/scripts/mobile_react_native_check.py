#!/usr/bin/env python3
"""mobile-react-native module check: static, hermetic, no network, no node. `mobile_react_native_check.py [MODULE_DIR]` (default: this module).
Reads the module, and a few files of its siblings (the repository layout `prod-new/modules/<id>`): web-react (the files the app copies), design-system (the token
export), monorepo-root (the catalog, the typecheck grammar, the README), and the two architect cards that list the module.
Prints `FAIL <rule>: <message>` per finding and a last line `mobile-react-native-check: <rules> rules, <n> findings`; exit 0 clean, 1 findings, 2 cannot run."""
import json
import os
import re
import sys

MOD = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
MODULES = os.path.dirname(MOD)
REPO = os.path.dirname(os.path.dirname(MODULES))
APP = "apps/mobile"
WR = os.path.join(MODULES, "web-react", "apps", "web")
findings = []


def fail(rule, msg):
    findings.append("FAIL %s: %s" % (rule, msg))


def read(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError):
        return None


def m(rel):
    return read(os.path.join(MOD, rel))


def strip_comments(t):
    """Comments out, strings kept: the rules that read a literal. (A `//` inside a string, as in a URL, is not a comment.)"""
    out, i = [], 0
    while i < len(t):
        c, n = t[i], t[i + 1] if i + 1 < len(t) else ""
        if c == "/" and n == "/":
            while i < len(t) and t[i] != "\n":
                i += 1
        elif c == "/" and n == "*":
            e = t.find("*/", i + 2)
            i = len(t) if e == -1 else e + 2
        elif c in "'\"`":
            j = i + 1
            while j < len(t) and t[j] != c and not (c != "`" and t[j] == "\n"):
                j += 2 if t[j] == "\\" else 1
            out.append(t[i:j + 1])
            i = j + 1
        else:
            out.append(c)
            i += 1
    return "".join(out)


def blank_strings(t):
    """Comments out and the content of every string blanked: the rules that read code."""
    return re.sub(r"(['\"`])(?:\\.|(?!\1).)*\1", lambda mm: mm.group(1) + " " * (len(mm.group(0)) - 2) + mm.group(1), strip_comments(t))


def catalog(root_yaml):
    cat = re.search(r"^catalog:\n((?:  .*\n)+)", root_yaml, re.M)
    out = {}
    for line in (cat.group(1).splitlines() if cat else []):
        k, _, v = line.strip().partition(": ")
        out[k.strip("\"'")] = v.strip()
    ts6 = re.search(r"^catalogs:\n  ts6:\n    typescript: (\S+)\n", root_yaml, re.M)
    rn = re.search(r"^  rn:\n    react: (\S+)\n    react-dom: (\S+)\n", root_yaml, re.M)
    return out, (ts6.group(1) if ts6 else None), ({"react": rn.group(1), "react-dom": rn.group(2)} if rn else None)


def all_files():
    out = []
    for dp, dn, fn in os.walk(MOD):
        for f in fn:
            out.append(os.path.relpath(os.path.join(dp, f), MOD))
    return sorted(out)


def app_sources():
    """(relative path, text) of every .ts/.tsx under src plus index.ts."""
    for rel in all_files():
        if (rel.startswith(APP + "/src/") or rel == APP + "/index.ts") and rel.endswith((".ts", ".tsx")):
            yield rel, m(rel) or ""


# ---- rules ------------------------------------------------------------------------------------------------------------------------
RULE_NAMES = ("closed-world", "module-json", "manifest", "deny-list", "pins", "copy-sync", "ds-consumption", "design-tokens", "button-contract", "expo-config",
              "bundle-exposure", "no-dynamic-code", "no-secrets", "lint-config", "metro-babel", "budget", "maestro", "provenance", "no-skip", "guard", "docs",
              "default-react", "cards", "no-schedule", "tsconfig", "sdk-compat", "screen-layout")


def closed_world():
    want = (m("scripts/module-files.txt") or "").split()
    have = all_files()
    for extra in sorted(set(have) - set(want)):
        fail("closed-world", "file %s is not in scripts/module-files.txt (the module is a closed list)" % extra)
    for gone in sorted(set(want) - set(have)):
        fail("closed-world", "required file %s is missing" % gone)
    if sorted(want) != want:
        fail("closed-world", "scripts/module-files.txt is not sorted")
    for bad in have:
        if re.search(r"(^|/)(node_modules|dist|\.expo|\.metro-cache|ios|android|coverage|web-build)(/|$)|\.tsbuildinfo$|\.DS_Store$|\.(jks|p8|p12|key|mobileprovision|keystore)$|(^|/)\.env(\.[a-z]+)?$", bad) and not bad.endswith(".env.example"):
            fail("closed-world", "build output, cache, native project or credential file in the module: %s" % bad)


def module_json():
    try:
        d = json.loads(m("module.json") or "")
    except ValueError:
        return fail("module-json", "module.json is not JSON")
    if d.get("id") != "mobile-react-native":
        fail("module-json", "id must be mobile-react-native")
    if d.get("requires") != ["monorepo-root", "design-system", "web-react"]:
        fail("module-json", "requires must be exactly monorepo-root, design-system, web-react (the shared packages live in web-react)")
    if d.get("placement") != {"apps/**": "root"}:
        fail("module-json", "placement must be exactly {apps/**: root}: the module adds no root file")
    if d.get("units") != [{"id": "mobile", "kind": "app", "language": "ts", "path": "apps/mobile"}]:
        fail("module-json", "units must be exactly the one app unit mobile (kind app, language ts, path apps/mobile)")
    if set(d.get("exclude", [])) != {"README.md", "scripts/**"}:
        fail("module-json", "exclude must be README.md and scripts/** (the module's own docs and checks are not placed)")
    slot = (d.get("slots") or {}).get("SCOPE")
    if not slot or slot.get("literal") != "ds-scope" or set(d.get("slots", {})) != {"SCOPE"}:
        fail("module-json", "the only slot is SCOPE with the literal ds-scope (the slot the sibling modules declare)")


SCRIPTS = {
    "start": "expo start",
    "typecheck": "tsc -p tsconfig.json",
    "lint": "eslint .",
    "test": "pnpm --filter @ds-scope/tokens run build && eslint . && jest --ci && node scripts/bundle-check.ts",
    "bundle": "node scripts/bundle-check.ts",
    "doctor": "expo-doctor",
    "audit": "pnpm audit --prod --audit-level=high",
}
DEPS = ["@ds-scope/api-client", "@ds-scope/format", "@ds-scope/tokens", "expo", "expo-build-properties", "expo-secure-store", "expo-system-ui", "react", "react-dom", "react-native",
        "react-native-safe-area-context"]
DENY = re.compile(r"^(react-native-web|@react-native-async-storage/.*|react-native-mmkv|react-native-keychain|react-native-webview|@expo/dom-webview|expo-web-browser|expo-updates|expo-dev-client|expo-linking|"
                  r"expo-router|expo-constants|expo-file-system|expo-sqlite|expo-notifications|expo-auth-session|@react-navigation/.*|react-navigation|redux|@reduxjs/.*|zustand|mobx.*|recoil|jotai|swr|@tanstack/.*|axios|ky|got|"
                  r"node-fetch|superagent|lodash.*|underscore|ramda|moment.*|dayjs|date-fns|luxon|styled-.*|nativewind|tailwind.*|@emotion/.*|react-native-paper|native-base|@shopify/.*|react-native-reanimated|react-native-worklets|"
                  r"react-native-gesture-handler|react-native-screens|sentry.*|@sentry/.*|firebase|@firebase/.*|react-native-dotenv|dotenv|babel-plugin-transform-inline-environment-variables|core-js|webpack.*|vite|preact|vue|svelte)$")


def manifest():
    try:
        d = json.loads(m(APP + "/package.json") or "")
    except ValueError:
        return fail("manifest", "package.json is not JSON")
    if d.get("name") != "@ds-scope/mobile" or d.get("private") is not True or d.get("type") != "module" or d.get("main") != "index.ts":
        fail("manifest", "name @ds-scope/mobile, private, type module, main index.ts")
    if d.get("engines") != {"node": ">=24 <27"}:
        fail("manifest", "engines must be the root's node range")
    sc = d.get("scripts", {})
    for k, v in SCRIPTS.items():
        if sc.get(k) != v:
            fail("manifest", "scripts.%s must be exactly `%s`, found %r" % (k, v, sc.get(k)))
    if set(sc) - set(SCRIPTS):
        fail("manifest", "unexpected scripts: %s" % ", ".join(sorted(set(sc) - set(SCRIPTS))))
    if "e2e" in sc or "e2e:prepare" in sc:
        fail("manifest", "no e2e script: in the root, e2e means a browser tier with a runner image; the device lane is opt in")
    for k in sc:
        if re.match(r"^(pre|post)?(install|prepare|publish|prepublishOnly)", k):
            fail("manifest", "lifecycle script %s: no install-time script may run" % k)
    deps, dev = d.get("dependencies", {}), d.get("devDependencies", {})
    if sorted(deps) != DEPS:
        fail("manifest", "runtime dependencies are exactly: %s" % ", ".join(DEPS))
    for n in ("api-client", "format", "tokens"):
        if deps.get("@ds-scope/" + n) != "workspace:*":
            fail("manifest", "@ds-scope/%s must be workspace:*" % n)
    for n, v in {**deps, **dev}.items():
        if v not in ("catalog:", "workspace:*", "catalog:ts6", "catalog:rn"):
            fail("manifest", "%s: %r is not a catalog or workspace reference (every version lives in the root catalog)" % (n, v))
        if v == "catalog:ts6" and n != "typescript":
            fail("manifest", "only typescript may take the ts6 catalog")
        if v == "catalog:rn" and n not in ("react", "react-dom"):
            fail("manifest", "only react and react-dom may take the rn catalog (React Native pins its renderer's React version)")
        if DENY.match(n):
            fail("deny-list", "dependency %s is on the deny list (navigation, state, HTTP, storage, WebView, updates, styling, date or utility library, or a second environment loader, is a decision, not a default)" % n)
    if dev.get("typescript") != "catalog:ts6":
        fail("manifest", "typescript must be catalog:ts6 (typescript-eslint needs the JS API of TypeScript 6)")
    if deps.get("react") != "catalog:rn" or deps.get("react-dom") != "catalog:rn":
        fail("manifest", "react and react-dom must be catalog:rn (the React version React Native's renderer was built with)")
    for k in ("optionalDependencies", "peerDependencies", "overrides", "resolutions", "pnpm", "jest", "expo", "trustedDependencies"):
        if k in d:
            fail("manifest", "%s is not allowed in the app manifest" % k)
    return d


def pins(d):
    root = read(os.path.join(MODULES, "monorepo-root", "pnpm-workspace.yaml")) or ""
    cat, ts6, rn = catalog(root)
    if ts6 is None or not re.fullmatch(r"\d+\.\d+\.\d+", ts6):
        fail("pins", "monorepo-root pnpm-workspace.yaml has no exact catalogs.ts6.typescript")
    if rn is None or not all(re.fullmatch(r"\d+\.\d+\.\d+", v) for v in rn.values()) or rn["react"] != rn["react-dom"]:
        fail("pins", "monorepo-root pnpm-workspace.yaml has no exact catalogs.rn (react and react-dom at one version)")
    for k, v in cat.items():
        if not re.fullmatch(r"\d+\.\d+\.\d+", v):
            fail("pins", "catalog entry %s is not an exact version: %s" % (k, v))
    want = []
    for n, v in {**d.get("dependencies", {}), **d.get("devDependencies", {})}.items():
        if v == "workspace:*":
            continue
        ver = ts6 if v == "catalog:ts6" else (rn or {}).get(n) if v == "catalog:rn" else cat.get(n)
        if ver is None:
            fail("pins", "%s has no entry in the root catalog" % n)
        else:
            want.append("%s %s" % (n, ver))
    block = re.search(r"```pins\n(.*?)\n```", m("README.md") or "", re.S)
    have = block.group(1).split("\n") if block else []
    if sorted(want) != have:
        fail("pins", "the README pins block differs from the root catalog: %s" % ", ".join(sorted(set(want) ^ set(have))) if block else "the README has no ```pins block")
    if not os.path.isdir(os.path.join(MODULES, "monorepo-root")):
        fail("pins", "monorepo-root is not beside this module")


COPIES = {"src/shared/remote.ts": "src/remote.ts", "src/shared/openRemote.ts": "src/openRemote.ts", "src/shared/useRemote.ts": "src/useRemote.ts",
          "src/shared/source.ts": "src/source.ts", "src/shared/locale.ts": "src/locale.ts", "src/shared/wiring.ts": "src/wiring.ts"}


def copies():
    # Byte for byte: the files are identical to web-react's, so there is no comment-stripping tokenizer to fool.
    for mine, theirs in COPIES.items():
        a, b = m(APP + "/" + mine), read(os.path.join(WR, theirs))
        if a is None or b is None:
            fail("copy-sync", "%s: missing here or in web-react (%s)" % (mine, theirs))
        elif a != b:
            fail("copy-sync", "%s differs from web-react's %s: the data layer is held byte-equal, change both" % (mine, theirs))


def ds_consumption():
    tk = read(os.path.join(MODULES, "design-system", "packages", "tokens", "package.json")) or ""
    try:
        ex = json.loads(tk).get("exports")
    except ValueError:
        ex = None
    if not isinstance(ex, dict) or ex.get("./json") != "./dist/tokens.json":
        fail("ds-consumption", "design-system tokens must export ./json = ./dist/tokens.json (the neutral token export this app reads)")
    tm = m(APP + "/src/ui/tokens.ts") or ""
    if "from '@ds-scope/tokens/json'" not in tm:
        fail("ds-consumption", "src/ui/tokens.ts must read the design system's token export @ds-scope/tokens/json (no copy of a value)")
    if "declare module '@ds-scope/tokens/json'" not in (m(APP + "/src/ui/tokens-json.d.ts") or ""):
        fail("ds-consumption", "src/ui/tokens-json.d.ts must declare the token export's shape (the type check does not need the build output)")
    for rel, t in app_sources():
        for mm in re.finditer(r"""['"]@ds-scope/(ui|theme)(/[^'"]*)?['"]""", t):
            fail("ds-consumption", "%s imports @ds-scope/%s, which is React DOM or CSS: a native app reads tokens, not stylesheets or web components" % (rel, mm.group(1)))
    if "REM = 16" not in tm:
        fail("ds-consumption", "tokens.ts must state the rem base it converts at (REM = 16)")


RAW_COLOUR = re.compile(r"#[0-9a-fA-F]{3,8}\b|\b(?:rgba?|hsla?|hwb|oklch|oklab|PlatformColor|DynamicColorIOS|processColor)\s*\(|\b[A-Za-z]*[cC]olor[A-Za-z]*\s*[:=]\s*\{?\s*(?:['\"`]|-?\d|0[xX])")
STYLE_PROPS = ("width|height|minWidth|maxWidth|minHeight|maxHeight|margin|marginTop|marginBottom|marginLeft|marginRight|marginHorizontal|marginVertical|padding|paddingTop|paddingBottom|"
               "paddingLeft|paddingRight|paddingHorizontal|paddingVertical|gap|rowGap|columnGap|top|bottom|left|right|fontSize|lineHeight|letterSpacing|borderWidth|borderRadius|elevation|shadowRadius|zIndex")
RAW_NUMBER = re.compile(r"\b(?:%s)\s*:\s*-?(?:0*[1-9]\d*|0?\.\d*[1-9]\d*)" % STYLE_PROPS)


def design_tokens():
    for rel, t in app_sources():
        if rel == APP + "/src/ui/tokens.ts":
            continue
        if RAW_COLOUR.search(strip_comments(t)):
            fail("design-tokens", "%s holds a raw colour: every colour is a theme token (only src/ui/tokens.ts converts one)" % rel)
        if RAW_NUMBER.search(blank_strings(t)):
            fail("design-tokens", "%s holds a raw number in a style property: take it from the theme" % rel)


def button_contract():
    b = m(APP + "/src/ui/Button.tsx") or ""
    own = ("accessibilityState", "aria-busy", "aria-disabled", "disabled", "accessibilityRole", "hitSlop")
    m1 = re.search(r"OWNED_KEYS = \[([^\]]*)\]", b)
    have = re.findall(r"'([^']+)'", m1.group(1)) if m1 else []
    if sorted(have) != sorted(own):
        fail("button-contract", "Button.tsx must remove accessibilityState, aria-busy, aria-disabled, disabled, accessibilityRole and hitSlop from the caller's props at run time (OWNED_KEYS)")
    i, j = b.find("{...withoutOwned(rest)}"), b.find("accessibilityState={{ busy: loading, disabled: inert }}")
    if i == -1 or j == -1 or i > j:
        fail("button-contract", "Button.tsx: the component's accessibilityState must be bound AFTER the caller's props, which pass through withoutOwned, so a loading button never announces itself as idle or enabled")
    if "disabled={disabled ? true : undefined}" not in b:
        fail("button-contract", "Button.tsx: `disabled={false}` overrides accessibilityState.disabled inside Pressable; pass the prop only when true")
    if 'accessibilityRole="button"' not in b or "onPress={() => {" not in b or "if (!inert) onPress?.();" not in b:
        fail("button-contract", "Button.tsx must set role button and swallow a press while loading or disabled")
    if not re.search(r"BUTTON_VARIANTS = \['primary', 'secondary', 'destructive'\]", b) or not re.search(r"BUTTON_SIZES = \['sm', 'md', 'lg', 'xl'\]", b):
        fail("button-contract", "Button.tsx must keep the design system Button's variants and sizes")
    if "touchSlop(theme, size)" not in b:
        fail("button-contract", "Button.tsx must fill the touch target up to the large control height (touchSlop)")


def expo_config():
    try:
        d = json.loads(m(APP + "/app.json") or "")
    except ValueError:
        return fail("expo-config", "app.json is not JSON")
    e = d.get("expo") if isinstance(d, dict) and set(d) == {"expo"} else None
    if not isinstance(e, dict):
        return fail("expo-config", "app.json must be exactly {\"expo\": {...}}")
    if e.get("updates") != {"enabled": False}:
        fail("expo-config", "updates must be exactly {enabled: false}: over-the-air updates are off (README, Over-the-air updates)")
    for k in ("scheme", "runtimeVersion", "extra", "newArchEnabled", "owner", "assetBundlePatterns", "web", "jsEngine", "splash"):
        if k in e:
            fail("expo-config", "app.json sets %s: %s" % (k, {"scheme": "a deep-link scheme is a decision with an allowlist", "runtimeVersion": "an update policy; updates are off", "extra": "extra is bundled into the app and is public",
                                                               "newArchEnabled": "the New Architecture is the only one in SDK 58, the key does not exist", "web": "this template has no web target"}.get(k, "not part of the template")))
    ios, an = e.get("ios") or {}, e.get("android") or {}
    if (ios.get("infoPlist") or {}).get("NSAppTransportSecurity") != {"NSAllowsArbitraryLoads": False}:
        fail("expo-config", "ios.infoPlist.NSAppTransportSecurity must be exactly {NSAllowsArbitraryLoads: false} (App Transport Security on, no exception domain)")
    if an.get("allowBackup") is not False:
        fail("expo-config", "android.allowBackup must be false (the backup would copy app data off the device)")
    if "intentFilters" in an or "associatedDomains" in ios or "usesCleartextTraffic" in an:
        fail("expo-config", "no intent filter, no associated domains (no deep link is configured), and cleartext is set by the build-properties plugin only")
    if e.get("plugins") != [["expo-build-properties", {"android": {"usesCleartextTraffic": False}}]]:
        fail("expo-config", "plugins must be exactly [[expo-build-properties, {android: {usesCleartextTraffic: false}}]]: cleartext HTTP refused in a release build")
    if not ios.get("bundleIdentifier") or ios.get("bundleIdentifier") != an.get("package"):
        fail("expo-config", "ios.bundleIdentifier and android.package must be set and equal (the Maestro flows name one appId)")
    if e.get("userInterfaceStyle") != "automatic":
        fail("expo-config", "userInterfaceStyle must be automatic (the app has a light and a dark theme)")


def bundle_exposure():
    env = m(APP + "/.env.example") or ""
    if re.findall(r"^([A-Za-z_]+)=", env, re.M) != ["EXPO_PUBLIC_API_BASE_URL"]:
        fail("bundle-exposure", ".env.example must declare exactly EXPO_PUBLIC_API_BASE_URL")
    idx = strip_comments(m(APP + "/index.ts") or "")
    uses = re.findall(r"process\s*\.\s*env\b[^;\n,)]*", idx)
    if len(uses) != 1 or not re.match(r"process\s*\.\s*env\s*\.\s*EXPO_PUBLIC_API_BASE_URL\b", uses[0]):
        fail("bundle-exposure", "index.ts must read exactly one variable, by name: process.env.EXPO_PUBLIC_API_BASE_URL")
    for rel, t in app_sources():
        if rel != APP + "/index.ts" and re.search(r"\bprocess\s*\.\s*env\b", blank_strings(t)):
            fail("bundle-exposure", "%s reads process.env (only index.ts does)" % rel)
        if re.search(r"expo-constants|\bexpoConfig\b|Constants\.manifest", t):
            fail("bundle-exposure", "%s reads the app config at run time (extra is bundled and public)" % rel)


def no_dynamic_code():
    for rel, t in app_sources():
        c = blank_strings(t)
        if re.search(r"\beval\s*\(|\bnew\s+Function\b|\bFunction\s*\(", c) or re.search(r"\bset(?:Timeout|Interval)\s*\(\s*['\"`]", strip_comments(t)):
            fail("no-dynamic-code", "%s evaluates code from a string" % rel)
        if re.search(r"\brequire\s*\(\s*[^'\"`\s)]|\bimport\s*\(\s*[^'\"`\s)]", c):
            fail("no-dynamic-code", "%s has a dynamic require or import" % rel)
        if re.search(r"\bconsole\b", c):
            fail("no-dynamic-code", "%s refers to console, an alias included (a log line can hold personal data or a secret)" % rel)
        if rel != APP + "/src/shared/wiring.ts" and re.search(r"\bfetch\b|\bXMLHttpRequest\b|\bWebSocket\b|\bsendBeacon\b", c):
            fail("no-dynamic-code", "%s names a network API (fetch, XMLHttpRequest, WebSocket, sendBeacon) outside the wiring" % rel)
        if re.search(r"\ballowFontScaling\b|\bmaxFontSizeMultiplier\b", c):
            fail("screen-layout", "%s switches off or caps font scaling (Dynamic Type)" % rel)


SECRET = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----|\b(?:AKIA|ASIA)[0-9A-Z]{16}\b|\bgh[pousr]_[A-Za-z0-9]{30,}|\bxox[abprs]-[A-Za-z0-9-]{10,}|\b[sr]k_live_[A-Za-z0-9]{12,}|\beyJ[A-Za-z0-9_-]{10,}\.eyJ|\bBearer [A-Za-z0-9._~+/-]{20,}")


def no_secrets():
    for rel in all_files():
        if rel.endswith((".md", ".sh", ".py")) or "/test/" in rel or rel.endswith("module-files.txt"):
            continue
        t = m(rel) or ""
        if SECRET.search(t):
            fail("no-secrets", "%s holds a secret-looking literal" % rel)
    for rel, t in app_sources():
        c = strip_comments(t)
        if re.search(r"AsyncStorage|async-storage|\blocalStorage\b|react-native-mmkv|\bMMKV\b", c):
            fail("no-secrets", "%s uses plain storage: a token goes through the SecretStore port (expo-secure-store)" % rel)
        if re.search(r"\bWebView\b|react-native-webview|dom-webview|expo-web-browser", c):
            fail("no-secrets", "%s uses a WebView or an embedded browser" % rel)
        if re.search(r"\bLinking\b|expo-linking|expo-router|expo-updates|\bUpdates\.", c):
            fail("no-secrets", "%s uses links or over-the-air updates, which this template does not configure" % rel)
        if re.search(r"['\"`]http://", c) and rel != APP + "/src/shared/config.ts":
            fail("no-secrets", "%s names a plain http URL (only the config's local-origin list may)" % rel)
    st = m(APP + "/src/shared/expoSecureStore.ts") or ""
    if "keychainAccessible: WHEN_UNLOCKED_THIS_DEVICE_ONLY" not in st or "isValidKey" not in st:
        fail("no-secrets", "expoSecureStore.ts must store with WHEN_UNLOCKED_THIS_DEVICE_ONLY and refuse an invalid key")


def lint_config():
    es = m(APP + "/eslint.config.js") or ""
    need = ("noInlineConfig: true", "reportUnusedDisableDirectives: 'error'", "tseslint.configs.recommended", "reactHooks.configs.flat.recommended", "'@react-native/platform-colors': 'error'",
            "'@react-native/no-deep-imports': 'error'", "'expo/no-dynamic-env-var': 'error'", "'expo/no-env-var-destructuring': 'error'", "'no-eval': 'error'", "'no-new-func': 'error'",
            "'no-implied-eval': 'error'", "ZONES.ui", "ZONES.shared", "ZONES.features", "'@react-native-async-storage/*'", "'react-native-webview'", "'expo-updates'", "'expo-linking'",
            "'no-restricted-globals'", "const GLOBALS = ['console', 'fetch', 'XMLHttpRequest', 'WebSocket']", "NO_RAW_COLOUR", "...NO_DYNAMIC_CODE, ...NO_RAW_COLOUR]", "allowFontScaling", "[property.name='sendBeacon']",
            "ImportExpression[source.type!='Literal']", "[property.name='env']")
    for n in need:
        if n not in es:
            fail("lint-config", "eslint.config.js must keep `%s`" % n)
    if re.search(r"['\"]no-restricted-imports['\"]:\s*['\"](?:off|0)['\"]", re.sub(r"files: \['test/\*\*'[^}]*\}", "", es)):
        fail("lint-config", "eslint.config.js turns the import restrictions off outside tests and scripts")
    if re.search(r"eslint-config-expo|@react-native/eslint-config", strip_comments(es)):
        fail("lint-config", "eslint.config.js uses a preset the root's install policy cannot install (README, Decisions: Lint)")


def metro_babel():
    mc = m(APP + "/metro.config.cjs") or ""
    if "getDefaultConfig(__dirname)" not in mc or re.search(r"watchFolders|nodeModulesPaths|extraNodeModules|disableHierarchicalLookup|resolveRequest|transformer|serializer|unstable_", strip_comments(mc)):
        fail("metro-babel", "metro.config.cjs must be getDefaultConfig(__dirname) and nothing else (Expo configures Metro for a monorepo itself)")
    bc = strip_comments(m(APP + "/babel.config.cjs") or "")
    if "presets: ['babel-preset-expo']" not in bc or "plugins" in bc:
        fail("metro-babel", "babel.config.cjs must be the babel-preset-expo preset and no plugin (an environment-inlining plugin would widen what reaches the bundle)")


def budget():
    try:
        b = json.loads(m(APP + "/scripts/budget.json") or "")
    except ValueError:
        return fail("budget", "scripts/budget.json is not JSON")
    if set(b) != {"hbc", "json"} or not all(isinstance(v, int) and not isinstance(v, bool) and v > 0 for v in b.values()):
        fail("budget", "scripts/budget.json must hold a positive integer byte budget for hbc and json")
    try:
        sc = json.loads(m(APP + "/package.json") or "").get("scripts", {})
    except ValueError:
        sc = {}
    if not str(sc.get("test", "")).endswith("&& node scripts/bundle-check.ts"):
        fail("budget", "the test script (the one thing the root's CI runs for this app besides typecheck) must end with the bundle gate: && node scripts/bundle-check.ts")
    bc = m(APP + "/scripts/bundle-check.ts") or ""
    for need in ("EXPO_OFFLINE: '1'", "EXPO_NO_TELEMETRY: '1'", "const PLATFORMS = ['android', 'ios']", "process.exit(findings.length === 0 ? 0 : 1)", "findings.push(...scanCanary(", "findings.push(...overBudget(largest, budgets));"):
        if need not in bc:
            fail("budget", "scripts/bundle-check.ts must keep `%s`" % need)
    br = m(APP + "/scripts/bundle-rules.ts") or ""
    labels = ("private key block", "AWS access key id", "GitHub token", "Slack token", "Stripe live key", "JSON web token", "bearer credential", "credential in a URL", "secret-named public variable")
    if any("['%s'," % lab not in br for lab in labels) or "HERMES_MAGIC" not in br or "'react-refresh'" not in br or "has no budget" not in br:
        fail("budget", "scripts/bundle-rules.ts must keep at least 8 secret patterns, the Hermes magic number, the development markers and the no-budget finding")


def maestro():
    try:
        ap = json.loads(m(APP + "/app.json") or "")["expo"]["android"]["package"]
    except (ValueError, KeyError, TypeError):
        ap = None
    ids = set()
    for rel, t in app_sources():
        ids.update(re.findall(r"""testID(?:=|:\s*)["'`{]+([a-z0-9-]+)["'`]""", t))
    flows = [r for r in all_files() if r.startswith(APP + "/e2e/maestro/") and r.endswith(".yaml")]
    if len(flows) < 4:
        fail("maestro", "at least four flows are written in e2e/maestro (ready, retry, refresh, start-up error)")
    for rel in flows:
        t = m(rel) or ""
        if not re.search(r"^appId: %s$" % re.escape(ap or "\0"), t, re.M):
            fail("maestro", "%s: appId must be the app's package %s" % (rel, ap))
        if re.search(r"runScript|evalScript|runFlow|openLink|copyTextFrom|setLocation|addMedia|http://|https://", t):
            fail("maestro", "%s uses a script, a link or a network address: flows tap and assert only" % rel)
        used = re.findall(r"^\s*(?:- )?id:\s*[\"']?([A-Za-z0-9_-]+)[\"']?\s*$", t, re.M)
        if not used:
            fail("maestro", "%s names no testID" % rel)
        for i in used:
            if i not in ids:
                fail("maestro", "%s points at testID %s, which is not in src/ (a flow that references a missing id is red)" % (rel, i))


def tests_discipline():
    for rel in all_files():
        if rel.startswith(APP + "/test/") and rel.endswith((".test.ts", ".test.tsx")):
            t = m(rel) or ""
            if not t.startswith("// provenance: "):
                fail("provenance", "%s: line 1 must be a provenance header" % rel)
            if re.search(r"\b(it|test|describe)(\.\w+)*\.(skip|todo|only|failing|skipIf)\b|\b(xit|xtest|xdescribe|fit|fdescribe)\(", t) and rel != APP + "/test/guard.test.ts":
                fail("no-skip", "%s skips or focuses a test" % rel)
    jc = m(APP + "/jest.config.cjs") or ""
    if "preset: 'jest-expo'" not in jc or re.search(r"passWithNoTests:\s*true", jc) or "passWithNoTests: false" not in jc:
        fail("no-skip", "jest.config.cjs must use the jest-expo preset and must not pass with no tests")
    guard = m(APP + "/test/guard.test.ts") or ""
    rules = re.findall(r"^  (?:'([a-z-]+)'|([a-z]+)): \(f(?:, l)?\)", m(APP + "/test/support/rules.ts") or "", re.M)
    names = sorted(a or b for a, b in rules)
    if len(names) < 25:
        fail("guard", "test/support/rules.ts lists %d rules, the guard has at least 25" % len(names))
    for n in names:
        if "'%s': {" % n not in guard or ("'%s': (f" % n) in guard:
            fail("guard", "rule %s has no bad/good fixture in test/guard.test.ts" % n)
    for must in ("screen-root", "font-scaling", "raw-colour", "raw-number", "plain-storage", "no-webview", "no-deep-link", "no-updates", "env-by-name", "secret-literal", "cleartext-literal", "no-dynamic-code", "dynamic-require", "no-console", "bare-pressable", "no-skip"):
        if must not in names:
            fail("guard", "the guard lost the rule %s" % must)


def screen_layout():
    sc = m(APP + "/src/ui/Screen.tsx") or ""
    for need in ("<SafeAreaView", "<ScrollView", "flex: 1", "backgroundColor: theme.color.surface.page"):
        if need not in sc:
            fail("screen-layout", "src/ui/Screen.tsx must keep `%s` (safe area, page background from the theme, scrolling)" % need)
    for rel in ("src/App.tsx", "src/StartupError.tsx", "src/AppBoundary.tsx"):
        if not re.search(r"<Screen\b", blank_strings(m(APP + "/" + rel) or "")):
            fail("screen-layout", "%s must render through <Screen> (every top-level screen: safe area, page background, scrolling)" % rel)
        if re.search(r"<SafeAreaView\b", m(APP + "/" + rel) or ""):
            fail("screen-layout", "%s uses SafeAreaView directly: use <Screen>" % rel)
    st = m(APP + "/test/Screen.test.tsx") or ""
    if "['light', 'dark']" not in st or "useColorScheme" not in st or "mockScheme" not in st or "surface.page" not in st or "text.primary" not in st:
        fail("screen-layout", "test/Screen.test.tsx must render every top-level screen in the light AND the dark appearance and assert the page background and the text colour")


def sdk_compat():
    t = m(APP + "/test/sdk-compat.test.ts") or ""
    if "bundledNativeModules.json" not in t or "for (const n of ['react', 'react-native'" not in t:
        fail("sdk-compat", "test/sdk-compat.test.ts must hold every package to expo/bundledNativeModules.json (the offline stand-in for `expo install --check`)")
    readme = m("README.md") or ""
    for n in ("expo-build-properties", "react-native-safe-area-context"):
        if n not in readme:
            fail("sdk-compat", "README does not mention %s" % n)


def docs():
    r = m("README.md") or ""
    for h in ("## Use", "## Decisions", "### Pins", "### Parity table", "## Security posture", "## End to end on a device", "## What a team gives up", "## Not proven", "### Over-the-air updates", "### Deep links", "## Check on a device"):
        if h not in r:
            fail("docs", "README.md lacks the section `%s`" % h)
    if not re.search(r"\| Aspect \| React `Button` \(web\) \| React Native `Button`", r) or r.count("| Variants |") != 1:
        fail("docs", "README.md lacks the design-system parity table")
    for phrase in ("expo-system-ui", "split across strings", "without word anchors", "No run on a device or a simulator", "No native build", "No store packaging", "No real accessibility run", "eslint-config-expo", "Maestro", "docs.expo.dev"):
        if phrase not in r:
            fail("docs", "README.md must say `%s`" % phrase)
    ar = m(APP + "/README.md") or ""
    if "this app is the mobile client" not in ar:
        fail("docs", "apps/mobile/README.md must say the app is the mobile client")
    if "split across strings" not in ar or "without word anchors" not in ar:
        fail("docs", "apps/mobile/README.md must state the limits of the bundle scan (a split or run-time secret is out of reach; the unanchored patterns can match across strings)")


def default_react():
    r = m("README.md") or ""
    if "**The default frontend of a new repository is still React (`web-react`).**" not in r:
        fail("default-react", "README.md must say React stays the default frontend")
    root_readme = read(os.path.join(MODULES, "monorepo-root", "README.md")) or ""
    if "React (`web-react`) remains the default frontend" not in root_readme:
        fail("default-react", "monorepo-root README must say web-react remains the default frontend")
    if not re.search(r"React stays the default", read(os.path.join(REPO, "prod-architect", "cards", "ui-rendering-model-choice.md")) or ""):
        fail("default-react", "the ui-rendering card must say React stays the default")


def cards():
    for card in ("ui-rendering-model-choice", "local-first-client-data"):
        t = read(os.path.join(REPO, "prod-architect", "cards", card + ".md")) or ""
        if not re.search(r"^tools: .*\bmobile-react-native\b", t, re.M):
            fail("cards", "architect card %s must list mobile-react-native in tools" % card)
        if "[tools: mobile-react-native]" not in t:
            fail("cards", "architect card %s must carry an Alternatives line tagged [tools: mobile-react-native]" % card)


def no_schedule():
    for rel in all_files():
        t = m(rel) or ""
        if re.search(r"(?m)^\s*(on:|schedule:)|\bcron:", t) and not rel.endswith((".md",)) and not rel.startswith("scripts/"):
            fail("no-schedule", "%s looks like a workflow trigger: this module ships no workflow and no schedule" % rel)
        if rel.startswith(".github/"):
            fail("no-schedule", "%s: the module has no .github directory (the root's workflow runs the unit)" % rel)


def tsconfig():
    t = m(APP + "/tsconfig.json") or ""
    if '"extends": "../../tsconfig.base.json"' not in t:
        fail("tsconfig", "tsconfig.json must extend the root's strict base")
    if re.search(r'"strict"\s*:\s*false|"noImplicitAny"\s*:\s*false|"allowJs"\s*:\s*true|"checkJs"\s*:\s*false', t):
        fail("tsconfig", "tsconfig.json weakens the strict base")
    for need in ('"jsx": "react-jsx"', '"moduleResolution": "bundler"', '"src"', '"test"', '"scripts"', '"e2e"', '"index.ts"'):
        if need not in t:
            fail("tsconfig", "tsconfig.json lost `%s`" % need)


def main():
    if not os.path.isfile(os.path.join(MOD, "module.json")):
        print("mobile-react-native-check: no module.json at %s" % MOD, file=sys.stderr)
        return 2
    closed_world()
    module_json()
    d = manifest()
    if isinstance(d, dict):
        pins(d)
    copies()
    ds_consumption()
    design_tokens()
    button_contract()
    expo_config()
    bundle_exposure()
    no_dynamic_code()
    no_secrets()
    lint_config()
    metro_babel()
    budget()
    maestro()
    tests_discipline()
    sdk_compat()
    screen_layout()
    docs()
    default_react()
    cards()
    no_schedule()
    tsconfig()
    for f in findings:
        print(f)
    print("mobile-react-native-check: %d rules, %d findings" % (len(RULE_NAMES), len(findings)))
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
