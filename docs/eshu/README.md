# docs/eshu

Process docs the kit skills link to: session mechanics, review policy,
verification gates, telemetry, and the writing standard, so skill links resolve
inside the kit. Rows marked kit-owned have no eshu source any more and are
edited here; two are kit-authored or extracts; the rest still mirror eshu, as
the Status column says.

| File | Eshu source | Lines | Status |
|---|---|---|---:|
| agent-git-hygiene.md | `docs/internal/agent-git-hygiene.md` (deleted upstream) | 176 | kit-owned; was byte-identical |
| timing-proof-rules.md | `docs/internal/timing-proof-rules.md` | 106 | byte-identical |
| agent-hooks-issues.md | `docs/internal/agent-hooks-issues.md` (deleted upstream) | 259 | kit-owned; was byte-identical |
| agent-orchestration.md | `docs/internal/agent-orchestration.md` (deleted upstream) | 426 | kit-owned; was trimmed to link `agent-orchestration-contracts.md` |
| agent-orchestration-contracts.md | companion to `docs/internal/agent-orchestration.md` | 187 | kit-authored companion contract doc |
| writing-for-agents.md | `docs/internal/writing-for-agents.md` (deleted upstream) | 163 | kit-owned; was byte-identical |
| agent-verification-details.md | `docs/internal/agent-verification-details.md` (deleted upstream) | 126 | kit-owned; was byte-identical |
| agent-guide.md | `docs/internal/agent-guide.md` (deleted upstream) | 502 | kit-owned; was byte-identical; 2 lines over the 500-line rule, not yet split |
| agent-hooks.md | `docs/internal/agent-hooks.md` (deleted upstream) | 499 | kit-owned; was byte-identical, near the file cap |
| owner-order-tokens.md | none (kit-authored, eshu-agent-kit#179) | 120 | kit-authored contract doc for the owner push-order token that Eshu's pre-push hook reads |
| orchestration-pr-ci-discipline.md | `AGENTS.md` § Orchestration, PR, And CI Discipline | 41 | extract, skill names updated to kit renames |
| telemetry-discipline-precedent.md | `docs/internal/telemetry-discipline-precedent.md` | 261 | byte-identical except the Cross-References link to the kit mirror `agent-guide.md` |
| contract-system-contributor-summary.md | `docs/internal/contract-system-contributor-summary.md` | 113 | byte-identical, links its `design/` companion |
| design/contract-system-v1.md | `docs/internal/design/contract-system-v1.md` | 339 | byte-identical; second-order links recorded below |
| naming.md | `docs/internal/naming.md` | 82 | byte-identical |
| design/reducer-target-tree.md | `docs/internal/design/reducer-target-tree.md` (deleted upstream) | 443 | kit-owned; was byte-identical; second-order links recorded below |
| query-engineering.md | `docs/internal/query-engineering.md` | 258 | byte-identical |
| RELEASING.md | `RELEASING.md` (repo root) | 113 | byte-identical |

Sync rule: if the eshu source changes, copy it over byte-identical (plus the
skill renames in the extract) in a follow-up PR. Do not edit these files for
any other reason.

The source of every row marked kit-owned is gone upstream: `eshu-hq/eshu#12066`
deleted seven, and `eshu-hq/eshu#11688` deleted `design/reducer-target-tree.md`.
Those files have no upstream to sync from: edit them here, and keep their links
to pages #12066 deleted pinned to commit `98decc0`, the last revision that has
them. A resync of a still-mirrored row keeps any kit-local edit its Status names.

Deliberately excluded:

- `docs/public/reference/local-testing.md` and `local-testing/*` (5,718 lines):
  Eshu's verification-gate corpus, not portable process truth. Moves with the
  consumer cutover; the one skill link there still resolves in the eshu checkout.
- Links these files make into eshu-only material (measurement ledgers,
  performance maps, agent-role files, `.agents/` paths): they resolve in the
  eshu checkout and are recorded in the link baseline, not vendored here.
