---
id: ui-rendering-model-choice
cite: ddia2:ch02
edition: 2e
evidence: anecdotal
thresholds: derived
decision: whether a web UI is rendered on the server per request or built as a client-rendered application over a typed API, and where the shared design system and the response validation sit in that choice
tools: web-react, web-vue, design-system, mobile-react-native, mobile-swift, mobile-flutter
related: local-first-client-data, design-token-and-theme-contract
---
## When
Preconditions: A user-facing web interface is being added, you know whether the pages must be indexable or readable without scripts, the p95 time to first useful content you promise, and whether the same API already serves another client. [own: indexing needs and a second API client decide the placement more than taste]
Scale: Client rendering suits an authenticated application used for sessions of more than 5 minutes, where the script download is paid once; a page visited once a month by a new reader pays it every time. [own: assuming one script bundle is fetched per cold visit, its cost divides over the pages seen in the session]
## Choose
- Set the budget as a percentile of what the user sees (p95 time to first useful content), and measure it in the browser, since averages hide the slow devices. [cite: ddia2:ch02]
- Build a client-rendered application when the screen is behind a login, state changes often, and the API is already the contract for other clients; one typed client then serves the screens. [own: a second consumer of the API makes it the single source of behaviour] [tools: web-react]
- Validate every API response against a schema at the client boundary, and treat a mismatch as an error shown to the user, not as a value the screen renders. [own: the server and the client deploy separately, so a field can change under a running client] [tools: web-react]
- Take colours, spacing and components from one shared design package that the application imports, never copied per screen. [own: a copy drifts at the first redesign and cannot be fixed in one place] [tools: design-system, web-react]
- Render on the server for pages that must be indexed or read without scripts, and keep the interactive parts small; the templates still import the same design tokens. [own: a client-rendered page is an empty shell until its script runs, which crawlers and slow devices may not wait for] [tools: design-system]
## Avoid
- A client-rendered application for a public content page with no login; the reader waits for the script before seeing text. [own: assuming a first-time visitor has no cached bundle, the script download is on the critical path]
- Trusting the server response shape without a schema check because both sides are ours; independent releases break that assumption. [own: rolling deploys leave old clients talking to new servers for minutes]
## Trade-offs
Server rendering gives fast first content and simple indexing but more server load per view and a round trip per interaction; client rendering gives fluid interaction and a reusable API but a script cost on every cold visit and a blank shell without it. Reverse when the measured p95 first content exceeds the promise on the slowest 10 percent of devices. [own: the slow decile is where a script-first design fails first]

Reversal trigger: Move to a client-rendered application when over 30% of pages need interactions without a reload; stay on server rendering for content pages with under 3 such interactions. [own: a third of pages interactive favours a client application]

## Failure modes
- A schema mismatch reaches users as a blank screen. Detect with a client error counter per endpoint and an alert on its rate above 1 percent of requests.
- The script bundle grows until first content slows. Detect with the bundle size in bytes checked in CI against a fixed budget, and the p95 first content in real-user monitoring.
- The shared design package forks into per-screen overrides. Detect with a count of style declarations outside the package in a scheduled scan.
## Alternatives
- Client-rendered application over a typed client, built with web-react. [tools: web-react]
- The same client-rendered application on Vue 3 when the team already works in Vue, built with web-vue over the same typed client and design-system stylesheets; React stays the default. [tools: web-vue]
- A store-distributed native client (React Native with Expo) over the same typed client and the same design tokens, when the product needs a mobile app and not only a web page; built with mobile-react-native, which has no server rendering and no web view; the default frontend of a new repository is still web-react. [tools: mobile-react-native]
- A native iOS client (Swift 6 and SwiftUI) over the same typed API contract and the same design tokens, when the product is an iPhone or iPad app and a cross-platform runtime is not wanted; built with mobile-swift; the SwiftUI views are the one part not proven on Linux, so the logic sits in targets that are. [tools: mobile-swift]
- A mobile client that draws its own widgets (Flutter and Dart) instead of using the platform's toolkit, when one codebase must look the same on iOS and Android; built with mobile-flutter (see its parity table and UI toolkit notes). [tools: mobile-flutter]
- Shared tokens, theme contract and components consumed by either rendering model, built with design-system. [tools: design-system]
- Server-rendered templates or a full-stack framework: none in tree; the repository ships no server-side rendering module.
