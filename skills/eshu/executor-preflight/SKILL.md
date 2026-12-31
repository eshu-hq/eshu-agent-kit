---
name: executor-preflight
description: "Use as the last step before an executor hands a branch to a reviewer: shape-checks the PR body, re-measures its decision-bearing claims at HEAD, and clears the registry traps that static gates catch late."
---

# Executor Preflight

Scope: this is the `eshu` layer of the kit. Relative `docs/` paths and eshu repo tooling (`scripts/`, `specs/`, `make`, `ci-gates`) resolve in the consuming repo checkout (see `skills/registry.md`).

Run this on the final committed `HEAD` before handing a branch to a reviewer. As a leaf executor, do not dispatch agents and do not run `make pre-push` or `make pre-pr` (the coordinator owns promotion).

## Steps

1. **Run deterministic preflight on committed `HEAD`.** Run [preflight.sh](scripts/preflight.sh) (`--issue` for an issue draft, `--base <ref>` to override base, omit `--body`/`--title` if no draft exists):

   ```bash
   bash .agents/skills/executor-preflight/scripts/preflight.sh --repo . --title "<pr title>" --body <pr-body.md>
   ```

   `preflight.sh` binds `HEAD` and `BODY_SHA256` and runs `check-shape.sh` plus the registry, ledger, license-header, TODO, live-test, cited-SHA, and removed-SQL checks (`specs/ci-gates.v1.yaml` defers several of these from `make pre-push`, so this is their first local run). On exit 1, fix the failing row (e.g., `scripts/add-license-header.sh` or `scripts/generate-env-registry-doc.sh`), commit, and re-run from step 1.

2. **Re-measure decision-bearing claims at `HEAD`.** List each contract claim, measured result, and statement of what a test or gate proves in the PR body and changed docs (at most ~10 rows; group the rest by gate) as `claim | command | measured | match`. Fix any mismatch in text or code.
   - Do not hand-write derivable figures ([Derivable figures](../code-review/references/merge-bar.md#derivable-figures)); link them, name their command, or record any remaining mismatch for the verdict's P3 list.
   - Leave baseline-bound timings untouched so provenance stays intact; verify they cite run ID or baseline SHA (`docs/internal/timing-proof-rules.md`, kit mirror: `docs/eshu/timing-proof-rules.md`).

3. **Run judgment checks static scripts cannot prove.**
   - **Unwired contracts:** for any newly set/provisioned env var, client dial, or listener port, name the live reader, live server/listener, and end-to-end test proving it. An unwired setting, dial, or port blocks handoff.
   - **Production-caller SQL trace:** for any performance, `EXPLAIN`, buffer, or latency claim, trace the production caller to the exact SQL statement or function measured. Measuring a test-only twin or whole-chunk helper blocks handoff (`evidence-overclaim`).
   - **Sibling live tests:** when changing `.go` code in a package with untouched `*_live_test.go` siblings, inspect their assertions and never claim "full suite green" from a DSN-less `go test` that silently skipped them.
   - **Role gates:** rerun any registry-selected static gates your role names if you committed after their last run.

4. **Check test sensitivity.** Skip for a test whose red-first run already proved failure. Otherwise mutate the production assertion, confirm the test fails, restore with `git restore <file>`, and confirm `git status --short <file>` is empty ([golang-engineering](../golang-engineering/SKILL.md)).

5. **Converge in at most 3 passes.** Any fix is a new commit and restarts at step 1. After three passes without converging, stop patching and return `VERDICT: ESCALATE` with raw observations from all three passes (`docs/eshu/agent-orchestration.md`).

## Handoff

Include the head line from [Messages name their head](../session-lifecycle/SKILL.md#messages-name-their-head), the claim table (or path), gate statuses with reasons for every `NOT_CHECKED`, and the Return Packet:

```text
UNIT: <issue/wave/lane id>
VERDICT: PASS | FAIL | BLOCKED | ESCALATE
REASON: <one-line outcome or blocker; required on FAIL/BLOCKED/ESCALATE>
EVIDENCE: HEAD=<sha>, BODY_SHA256=<sha256 or none>, passes=<1-3>, <exact command(s) and exit code(s)>
SCOPE: <exact comma-separated touched files — narrow, never a wildcard>
DERIVED: <optional newly discovered session constraint, or "none">
```

## Mistakes and recovery

- **Committing after preflight:** invalidates `HEAD` binding — re-run from step 1 on the final commit.
- **Re-running a baseline-bound timing at `HEAD`:** breaks baseline provenance; keep the cited baseline run.
- **Running `make pre-push` as a leaf executor:** wastes a full floor run; leave promotion to the coordinator.
- **Failure to converge after 3 passes:** stop looping and emit `VERDICT: ESCALATE` with raw failure output.
