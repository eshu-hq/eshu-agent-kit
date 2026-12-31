# Pull request

The title and body must describe the final diff; rewrite both whenever review changes the work. Start from the matching skeleton in [pr-templates.md](pr-templates.md), fill in the blanks, and run `scripts/check-shape.sh --pr --title "<pr title>" <file>` (skip for reverts).

## Title

Use `type(scope): summary` naming the concrete outcome in plain words that make
sense in `git log` without opening the diff.

- Aim for 72 characters or fewer (80 max).
- Never use a bare ticket number (`fix #123` or `fix(poller): #123`).
- Aim for at most one code identifier in the title (`check-shape.sh` warns on >1 backticked identifier or >=2 long internal symbols); lead with what changed for a
  user or operator, not internal test or helper names
  (`fix(relationship): activate retracted generations so stale edges delete`,
  not `fix(relationship): call ActivateResolutionGeneration after RetractOrphanedSupersededCrossRepoDependencies`).
- Avoid sprawling `"X, Y, and Z"` compound titles unless they are one outcome.

## Order

1. `Fixes #N.`, `Refs #N.`, or `Refs owner/repo#N.` as the first line (`scripts/dev/pre-enqueue-check.sh` requires a `#N` reference; use a closing keyword only when merge must close the issue).
2. **Lead.** One or two bold sentences (<=45 words): what broke or changed, what this PR does, and why it matters in plain words.
3. **At a glance.** Table headed `| At a glance | |` with 4 one-sentence rows (aim for <=160 chars and at most 2 identifiers per cell; `check-shape.sh` warns above 180 bytes) per [pr-templates.md](pr-templates.md).
4. Decision or blocker for the reviewer, if any.
5. `## Problem` or `## Why`. Explain what broke or what was missing in plain words before naming internal symbols; use a table for test-and-failure pairs.
6. Mermaid diagram (or file tree / `diff` block for layout changes) when the Pictures rule in `SKILL.md` applies.
7. `## What changed`. One bullet per change: verb, object, why; never open with a wall of raw CLI flags or chained method signatures. Name rejected alternatives only when explaining a live tradeoff.
8. `## Proof`. Short summary table when helpful; collapse raw `EXPLAIN` output, command logs, mutation lists, and full gate output in `<details>`. Do not add robotic trailing-colon evidence headings (`## Performance Evidence:`, `## No-Regression Evidence:`). For runtime changes, include performance impact and operator telemetry (or `none` + reason) and list updated contract docs.
9. `## Review`. One line per finding: severity, change, SHA; collapse quoted reviewer/arbiter text in `<details>`.
10. `**NOT_CHECKED:**` One line naming what did not run and why.

## Rules

- State what evidence proves alongside its limits; label theories as theories.
- Compare performance only on identical events, corpus, profile, and topology; render exact seconds plus a human duration.
- Collapse verbatim review verdicts, arbiter rulings, package counts, file lists, raw `EXPLAIN` plans, and hashes in `<details>`.
- Keep at most 3 backticked identifiers in one prose sentence outside `<details>`.
- Run `scripts/check-shape.sh --pr --title "<pr title>" <body-file>` to check both title and body.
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
