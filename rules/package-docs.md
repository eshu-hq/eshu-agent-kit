---
paths:
  - "**/doc.go"
  - "**/README.md"
  - "**/AGENTS.md"
---

# Package documentation

**Load `folder-doc-keeper`.**

In `eshu` core, each Go package carries `doc.go` (godoc contract), `README.md`
(architecture and operations), and scoped `AGENTS.md`. In satellite Go repos,
every non-test Go package carries `doc.go`, and the root carries `README.md`
(linking `docs/reference/telemetry.md` for runtimes/collectors) and `AGENTS.md`,
verified by `eshu-hq/.github` reusable `docs-check`. Claude reads scoped
`AGENTS.md` only when a rule or prompt points at it, while Codex resolves them
automatically — do not delete a scoped `AGENTS.md` without equivalent coverage.
