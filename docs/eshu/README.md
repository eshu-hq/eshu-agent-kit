# docs/eshu

Process docs referenced by Eshu skills and
[templates/repo-overlay/eshu-adapter.md](../../templates/repo-overlay/eshu-adapter.md)
so links resolve inside the kit. Rows marked **kit-owned** have no upstream
source in `eshu-hq/eshu` and are edited directly here; mirrored rows sync from
`eshu-hq/eshu`.

| File | Eshu source | Status |
| --- | --- | --- |
| `agent-git-hygiene.md` | `docs/internal/agent-git-hygiene.md` (deleted upstream) | kit-owned |
| `agent-guide.md` | `docs/internal/agent-guide.md` (deleted upstream) | kit-owned |
| `agent-hooks-issues.md` | `docs/internal/agent-hooks-issues.md` (deleted upstream) | kit-owned |
| `agent-orchestration.md` | `docs/internal/agent-orchestration.md` (deleted upstream) | kit-owned |
| `agent-verification-details.md` | `docs/internal/agent-verification-details.md` (deleted upstream) | kit-owned |
| `owner-order-tokens.md` | none (kit-authored) | kit-authored contract doc for owner push-order tokens |
| `writing-for-agents.md` | `docs/internal/writing-for-agents.md` (deleted upstream) | kit-owned |
| `design/reducer-target-tree.md` | `docs/internal/design/reducer-target-tree.md` (deleted upstream) | kit-owned (dirgate restack rule) |
| `orchestration-pr-ci-discipline.md` | `AGENTS.md` § Orchestration, PR, And CI Discipline | kit extract (skill names updated) |
| `telemetry-discipline-precedent.md` | `docs/internal/telemetry-discipline-precedent.md` | kit-adjusted mirror (links kit `agent-guide.md`, fixed PR-body marker rule) |
| `contract-system-contributor-summary.md` | `docs/internal/contract-system-contributor-summary.md` | kit-adjusted mirror (pruned to concise contract rules) |
| `design/contract-system-v1.md` | `docs/internal/design/contract-system-v1.md` | kit-adjusted mirror (pruned to concise contract rules) |
| `naming.md` | `docs/internal/naming.md` | kit-adjusted mirror (pruned to concise contract rules) |
| `query-engineering.md` | `docs/internal/query-engineering.md` | kit-adjusted mirror (pruned to concise contract rules) |
| `timing-proof-rules.md` | `docs/internal/timing-proof-rules.md` | kit-adjusted mirror (pruned to concise contract rules) |
| `RELEASING.md` | `RELEASING.md` (repo root) | kit-adjusted mirror (pruned to concise contract rules) |

## Sync rule

- **Kit-owned / kit-authored:** edit directly in this repo (their former
  upstream copies in `eshu-hq/eshu` were removed). Keep any external URLs to
  removed upstream pages pinned to commit `98decc0`.
- **Mirrored from Eshu:** copy upstream changes over in a follow-up PR,
  preserving any kit-local adjustments noted in the Status column.

## Deliberately excluded

- `docs/public/reference/local-testing.md` and `local-testing/*`: Eshu's
  verification-gate corpus lives in `eshu-hq/eshu` and is linked by upstream URL
  rather than vendored here.
