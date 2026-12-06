# Documentation Guidelines

Repository contracts and `folder-doc-keeper` take precedence over generic defaults.

## Eshu package and comment rules

- **Package baseline:** Every changed package under `go/internal` or `go/cmd` needs `doc.go`, `README.md`, and scoped `AGENTS.md` (see `folder-doc-keeper` and `scripts/verify-package-docs.sh`).
- **Exported doc comments:** Document new or touched exported identifiers with their contract, invariants, or failure modes — not a restatement of the signature.
- **Inline comments:** Keep signal comments (SPDX headers, `#nosec` justifications, external-quirk links, non-obvious invariants). Delete narration of obvious control flow; encode ordering/matching constraints in types, tests, or lint instead of prose comments.
- **Co-update docs with code:** Update nearby docs in the same PR when exported APIs, CLI flags, env vars, setup steps, or user-visible error handling change. Delete outdated claims rather than layering new prose on top.
