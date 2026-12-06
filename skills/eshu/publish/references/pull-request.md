# Pull request

The title and body must describe the final diff; rewrite both whenever review changes the work. Start from the matching skeleton in [pr-templates.md](pr-templates.md), fill in the blanks, and run `scripts/check-shape.sh --pr <file>` (skip for reverts).

## Title

Use `type(scope): summary` naming what changed, never a bare ticket number (`stop stamping drift findings exact when the address came from a guess`, not `fix #5572`).

## Order

1. `Fixes #N.`, `Refs #N.`, or `Refs owner/repo#N.` as the first line (`scripts/dev/pre-enqueue-check.sh` requires a `#N` reference; use a closing keyword only when merge must close the issue).
2. **Lead.** One or two bold sentences (<=45 words): what broke, what this PR does, why it matters.
3. **At a glance.** Table headed `| At a glance | |` with 4 one-sentence rows per [pr-templates.md](pr-templates.md).
4. Decision or blocker for the reviewer, if any.
5. `## Problem`. How it broke, not only that it broke; use a table for test-and-failure pairs.
6. Mermaid diagram (or file tree / `diff` block for layout changes) when the Pictures rule in `SKILL.md` applies.
7. `## What changed`. One bullet per change: verb, object, why; name rejected alternatives only when explaining a live tradeoff.
8. `## Proof`. Table of check, before, after (command, exit code, numbers with source); full gate output in `<details>`. For runtime changes, include performance impact and operator telemetry (or `none` + reason) and list updated contract docs.
9. `## Review`. One line per finding: severity, change, SHA; collapse quoted reviewer/arbiter text in `<details>`.
10. `**NOT_CHECKED:**` One line naming what did not run and why.

## Rules

- State what evidence proves alongside its limits; label theories as theories.
- Compare performance only on identical events, corpus, profile, and topology; render exact seconds plus a human duration.
- Collapse verbatim review verdicts, arbiter rulings, package counts, file lists, and hashes in `<details>`.
- Keep at most 3 identifiers in one sentence.
- Omit empty sections (short-PR glance-table exemption lives in [pr-templates.md](pr-templates.md)).
- Do not edit the title or body after capturing the `ci-gates review-attest` claims file.

## Example

See [pr-templates.md](pr-templates.md) for per-type skeletons and [scripts/testdata/pr-good.md](../scripts/testdata/pr-good.md) for a longer fixture.

````markdown
Refs #42.

**Stop stamping drift findings exact when the target address was inferred from a heuristic.**

| At a glance | |
|---|---|
| Broken | Inferred addresses were marked exact, hiding ambiguous matches during triage. |
| Fix | Tag heuristic matches as inferred and keep exact only for direct key lookups. |
| Proof | `go test ./internal/drift/...` (14 passed, 0 failed). |
| Risk | Low; narrow classification change covered by unit tests. |

## Problem

Heuristic address matches shared the exact tag, so operators could not tell confirmed links from guesses.

## What changed

- Split heuristic matching into an `inferred` tag so triage filters exact links cleanly.

## Proof

| Check | Before | After |
|---|---|---|
| `go test ./internal/drift/...` | 1 fail | 14 pass (exit 0) |

**NOT_CHECKED:** Live staging replay (covered by CI).
````
