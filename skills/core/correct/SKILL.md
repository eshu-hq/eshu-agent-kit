---
name: correct
tier: core
description: "Stop recurring agent mistakes structurally: mine history for mistakes that happened twice, fix each at the highest of seven enforcement layers (codebase shape first, agent judgment last), and prune dead rules."
---

# Correct

Assume every future contributor is an agent that sees only the files it opened, copies the nearest example, and takes the shortest path that compiles. Design the repository so a change that looks right from one file is right for the whole repo.

Scope: portable `core` layer across all harnesses.

## Enforcement ladder (highest to lowest)

Human review is not on this list. Always fix at the highest layer that works, and state why higher layers could not work whenever you land below L1:

1. **L1 Codebase shape:** one owner per state, one supported way per task, hide internals so wrong imports fail to compile, replace hand-synced lists with a single source of truth, and delete legacy/dead examples agents might copy.
2. **L2 Static analysis:** make illegal states unrepresentable in types. If bad code still compiles, add a lint or CI check whose **error message names the exact replacement file, type, or helper** to use instead. For widespread legacy patterns, ship a ratchet (fail only on newly added occurrences).
3. **L3 Testing:** write or tighten observable contract tests that fail when the mistake recurs and keep passing across internal refactors. Cover input spaces with property/fuzz tests and prove the suite catches real breaks with mutation testing (a test that never fails on a seeded bug proves nothing).
4. **L4 Formal methods:** model ordering- and coordination-critical paths (state machines, protocols, lease handoffs) in TLA+ or equivalent, and check traces from real runs against the model so a violating interleaving fails before it ships.
5. **L5 Runtime invariants and simulation:** assert the invariant where the mistake would fire (preconditions, postconditions, conservation checks) and exercise it under deterministic simulation of failures (restarts, clock skew, dropped messages) so the mistake is caught even when no test names it.
6. **L6 Feedback loop:** make the fast local signal unmissable — an error that names the exact fix, a one-command repro, and local/CI parity so the agent learns in seconds instead of after a review round.
7. **L7 Agent judgment (last resort, docs or prose):** nothing fails when an agent skips a prose rule. Only add prose for judgment calls that layers L1–L6 cannot encode.

Push-down rule: a papercut triaged to L1–L6 is a structural defect — fix it with `/correct` at that layer instead of expanding prose rules or eval suites (L6 means fixing the gate, script, or feedback surface in-repo so the fast local signal is unmissable, not drafting an eval). Only L7 papercuts may become eval candidates.

## Workflow

1. **Mine recurring mistake classes (2x threshold).** Inspect recent commits, reverts, review comments, papercut/bug reports, and workaround comments. Group failures into classes. A mistake class qualifies once it has happened **at least twice** (one-offs do not earn new machinery). Done when candidate classes are ranked by frequency and cost, each citing at least two concrete commits, PRs, or issues.

```bash
git log --grep='revert\|fix' --oneline -n 40
git log --stat -n 20
```

2. **Choose the highest enforcement layer for each top class.** Walk layers L1 → L7 in order, asking at each whether the mistake can be made impossible there. If you settle below L1, write a one-sentence justification of why codebase shape (or static analysis) could not prevent it. Done when each selected class has a concrete structural fix design.

3. **Implement one class per commit and prove the check catches the past mistake.** Build the shape, type, lint, test, model, invariant, or feedback fix so the exact same command runs locally and in CI. **Mutation/regression proof:** verify your new check fails against a real past mistake (or minimal scratch reproduction of it) and passes on clean code. Any inline suppression escape must carry a reason, an expiry date, and explicit approval. Done when every new check has observed RED-on-mistake and GREEN-on-fix output.

```bash
# Example: confirm a new lint/check fails on a seeded bad snippet before keeping it
git diff --stat
```

4. **Update and prune the enforcement table.** Keep a compact table in the repo's agent guide pairing each rule with what enforces it (shape, type, lint name, test name, model, invariant, hint, or `prose-only`). If a `prose-only` rule gets violated again, escalate it up the ladder in the same PR. **Delete any prose rule once a higher layer makes the mistake impossible.** Done when the report lists each fixed class with evidence, layer chosen, why a higher layer did not work, and any deleted obsolete rules.

## Error recovery

- When git history is sparse or shallow and fewer than two examples appear: check open PR review threads and issue trackers before acting; if truly a one-off, fix the bug directly and do not add speculative lints or prose rules.
- When a new lint flags dozens of pre-existing legacy lines: switch the check to diff/ratchet mode (fail only on added violations) or open a focused cleanup sweep rather than disabling the rule.
- When a proposed check cannot be shown to fail on a seeded past mistake: refine the check until it fails reliably, or discard it — a check never seen failing proves nothing.

## License

Adapted from `correct` and `principle-encode-lessons-in-structure` in `pstack` (MIT License, Copyright (c) poteto).
