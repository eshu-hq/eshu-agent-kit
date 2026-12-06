# AGENTS.md — eshu-agent-kit

This repo owns shared agent material; product repos own their overlay.

- Write for capable colleagues ([communication standard](docs/eshu/writing-for-agents.md)) — link, do not restate.
- Write procedures as steps in order, each step ending on a checkable done condition; branch-only reference goes behind a pointer.
- Never copy kit material into a product repo: pin a version and run `install.sh`.
- Never push to `main` on an active repo.
- Verify with `bash scripts/run-tests.sh`, `skill-lint.sh`, `layer-lint.sh`, `rules-lint.sh`, `check-md-links.sh`.
