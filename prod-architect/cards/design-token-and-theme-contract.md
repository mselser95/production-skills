---
id: design-token-and-theme-contract
cite: paper:wcag22
evidence: anecdotal
thresholds: derived
decision: whether visual decisions live in one token source that emits CSS variables and a typed theme contract that components must use, or as constants repeated in each component or generated at runtime by a styling library
tools: design-system
related: ui-rendering-model-choice, maintainability-requirements-as-checks
---
## When
Preconditions: More than one screen or application shares a look, a dark or alternative theme is required or likely, and a content security policy may forbid inline styles. [own: a second consumer or a second theme is what makes a single source pay for itself]
Scale: Worth a package at more than 2 consumers or 2 themes, below that a single stylesheet is enough. [own: assuming each extra consumer repeats the same colour decisions by hand]
## Choose
- Keep every visual value in one token source with named layers (primitive scale, semantic roles, composed text styles) where roles refer to primitives by alias, and fail the build on a dangling or circular alias, so one edit changes a decision everywhere. [own: a single source means a decision is edited once and the build rejects an alias that points nowhere] [tools: design-system]
- Emit the tokens as CSS custom properties plus a typed constant file from that source, and give components a theme contract that maps each allowed key to a variable, so a component can only name tokens that exist. [own: a component using a key outside the contract is caught by the type check rather than by a reviewer] [tools: design-system]
- Add a test that every theme defines exactly the contract's keys and that theme sources hold no raw colour literals. [own: a missing key surfaces only as an unstyled element in one theme, which no type check sees] [tools: design-system]
- Declare each foreground and background pairing next to the tokens with a minimum ratio and check it by test: body text pairs at 4.5:1 (WCAG 2.2 criterion 1.4.3, Contrast Minimum, level AA) and user-interface pairs at 3:1 against adjacent colours (criterion 1.4.11, Non-text Contrast); the module's check holds 41 body pairs at 4.5 and 14 interface pairs at 3. [cite: paper:wcag22] [tools: design-system]
- Review token changes as a diff of the emitted stylesheet snapshot, accepting a change only deliberately. [own: a one-line token edit can restyle every screen, so the snapshot makes that visible] [tools: design-system]
## Avoid
- A styling library that generates rules at runtime when a content security policy forbids inline styles; it needs a policy exception for every page. [own: runtime-injected rules count as inline styles to the browser policy]
- Copying hex values into components; the next rebrand edits every file and misses some. [own: a literal cannot be found by searching for its role]
## Trade-offs
One token source gives a single place to change a decision and a type-checked boundary, and costs a build step and a contract to maintain; per-component constants cost nothing at first and drift at the second redesign. Reverse when components move to a build-time styling system that already gives the same missing-key guarantee. [own: assuming the second mechanism checks keys at compile time, the test duplicates it]

Reversal trigger: Introduce a token source when more than 3 components repeat the same visual constant or a theme change needs edits in over 10 files. [own: ten files edited per theme change is a review burden]

## Failure modes
- A theme misses a key and falls back to a browser default. Detect with the key-equality test failing in CI.
- A palette edit lowers contrast. Detect with the contrast test over declared pairs failing in CI.
- A token change restyles screens unnoticed. Detect with the stylesheet snapshot diff on every pull request.
## Alternatives
- One token source, theme contract and component package, built with design-system. [tools: design-system]
- Per-component constants or a runtime styling library: none in tree.
