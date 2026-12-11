---
type: architecture
description: Agent orientation for excerpt — state, layout, conventions, branch and release model.
---

# excerpt — agent notes

A macOS menu-bar screenshot tool in Swift (SwiftPM, macOS 15+). The architecture of record is
[docs/design.md](docs/design.md); what's next, and each phase's status in its Lane column, is
[docs/roadmap.md](docs/roadmap.md) — start there before planning work.

`just gate` per change; `just run` builds the signed app and starts it in the background.

## Conventions

- **Core is pure.** Anything testable without a screen or a permission — rendering, cut
  geometry, stitching, tiling, gap detection — lives in `ExcerptCore` as functions over values.
  Capture, the editor and the app stay thin.
- **One renderer.** The editor draws through Core's renderer; never add a second drawing path
  for on-screen preview.
- **The primary file is clean.** Nothing the user removed — cut bands, blurred pixels, the
  original — may be embedded in the dated primary PNG. The original and the edits live only in
  `… original.png`.
- **Nothing fails silently.** A failure the app recovers from without telling the user is
  logged through Core's `Log`, and a capture logs each stage's timing there.
- **Golden images** pin the renderer; a deliberate visual change regenerates them in the same
  commit. `EXCERPT_RECORD_GOLDENS=1 swift test` re-records goldens; inspect every recorded PNG
  before committing it.

## Branch and release model

Every release reads `docs/release-queue.md` first and runs each entry it makes due.

`main` + `dev`. Work lands on `dev`. `main` advances two ways only: at a release, by a
non-force `git push origin HEAD:main` to the release commit (fast-forward only, and the shared
checkout never switches branch); or by a docs-only commit forward-merged into `dev` straight
after. The version's one source is the tracked root `VERSION` file; a release tags
`v<version>` and publishes `Excerpt.zip` and the Sparkle `appcast.xml` in a GitHub release with notes. The maintainer's
release tooling, outside this repo, cuts it from a clean, pushed `dev`. The interface it relies on
is `just gate`, and `just bundle` signing the justfile's `app` with the Developer ID named by
`APPLE_SIGNING_IDENTITY` and the hardened runtime. No CI: excerpt ships on macOS only, so the
local `just gate` is the check.
