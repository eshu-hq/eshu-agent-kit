# Issue

Three readers use an issue: the owner skims it, an executor agent acts on it, and a reviewer reads it a year later with no context. Write for all three.

## Choose the artifact

Use the order below for a bug or feature issue. Preserve required issue-form fields and an explicit request to retain an existing format. For a release or operational checklist, preserve its prerequisite, approval, and monitoring sections and run `check-shape.sh --issue-checklist checklist.md` (still checks paragraph length and private identifiers; does not require a bold lead or bug-report headings).

## Worth-Filing Gate

Before drafting a GitHub issue, verify it passes the Worth-Filing Gate in [code-review/references/merge-bar.md](../../code-review/references/merge-bar.md#the-bar) (plain-English real-world impact + observed evidence; fold dependent follow-ups of an unbuilt feature into the parent issue's `## Acceptance criteria`).

## Order

1. **Lead.** One bold sentence: what is wrong, and for whom or what.
2. **Blocker or decision.** If the work cannot start until someone decides, say so here, with your recommendation.
3. `## Problem`. What happens, where, and how we know. Give counts with their source. Add a Mermaid diagram when the Pictures rule in `SKILL.md` applies.
4. `## Theory (not yet proven)`. Use it only when the cause is a guess. Say what would prove or disprove it.
5. `## Expected`. The behavior after the fix.
6. `## Acceptance criteria`. A task list. Each item is one imperative sentence that a test, command, or query can check.
7. `## Decisions for the arbiter`. Numbered questions naming the options. Omit when none.
8. `<details>` named `Evidence and code pointers`. File paths, logs, queries, and repro go here verbatim.
9. A last line `Refs #N.` when the issue relates to another.

## Rules

- Do not put the mechanism in the lead; state the user/operator impact first.
- Keep at most 3 identifiers in one sentence; move the rest into `<details>`.
- Write acceptance criteria as checks, not goals ("Flip the G == C row", not "Improve coverage").
- Do not paste a log over 10 lines into `Problem`; quote the failing line and collapse the rest.
- Keep `competitive-audit` issue-form headings verbatim (`audit-preflight` parses them).
- Keep session shorthand (`S1-STOP`, `Gate B`, `bar (b)`, `T0 census`, `Lane-1b`, `M22`, `Wave 3`) out of issue prose outside `<details>`, code fences, and inline backticks; wrap literal `M<digits>` hardware/part codes (e.g. `` `M10` ``) in backticks so `check-shape.sh --issue` does not reject them.

## Example

See [scripts/testdata/issue-good.md](../scripts/testdata/issue-good.md) for a longer fixture.

````markdown
**Heuristic drift findings are stamped exact, hiding ambiguous links from operators during triage.**

## Problem

In `internal/drift/match.go`, fallback hostname matches return the `exact` confidence level, so 12 of 40 sampled alerts look verified when they are guesses.

## Expected

Direct key matches stay `exact`; fallback hostname matches carry `inferred`.

## Acceptance criteria

- [ ] Fallback hostname matches emit `inferred` instead of `exact`.
- [ ] Unit tests in `internal/drift/match_test.go` cover both direct and fallback paths.

Refs #42.
````
