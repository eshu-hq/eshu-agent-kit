---
paths:
  - "**/doc.go"
  - "**/README.md"
  - "**/AGENTS.md"
---

# Package documentation

**Load `folder-doc-keeper`.**

Each Go package carries three distinct files: `doc.go` (godoc contract),
`README.md` (human architecture and operations), and `AGENTS.md` (scoped agent
instructions). Claude reads scoped `AGENTS.md` only when a rule or prompt points
at it, while Codex resolves them automatically — do not delete a scoped
`AGENTS.md` unless its replacement has proven equivalent loading and scope.
