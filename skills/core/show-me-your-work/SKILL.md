---
name: show-me-your-work
tier: core
description: "Keep an append-only, formula-safe TSV decision trail with session DERIVED constraints for long or unattended runs, self-audit rows, and finish with an independent Attention review."
---

# Show me your work

Leave a concise, reviewable decision trail for multi-step or unattended runs so a human can audit *what was decided, why, and what proved it* in under two minutes instead of reading a long transcript.

Scope: portable `core` layer across all harnesses. Resolve `$LOG_SH` from this skill's `scripts/log.sh` (template schema: [decision-log-template.tsv](references/decision-log-template.tsv)).

## Schema

Six tab-separated columns: `ts`, `phase`, `decision`, `why`, `evidence`, `result`. Never edit or delete prior rows; append a superseding row when a decision, measurement, or learned constraint changes. `scripts/log.sh` appends with `>>`, flattens embedded tabs/newlines, and neutralizes spreadsheet formula injection (`=`, `+`, `-`, `@` prefixed with `'`).

## Workflow

1. **Open the trail with a `start` marker.** Pick a scratch or branch-scoped path (for example `decisions.tsv` inside your run directory or PR artifact dir) and log a `start` row naming the goal and, when resuming, the prior run's timestamp range. Done when the header and `start` row exist on disk.

```bash
bash scripts/log.sh decisions.tsv start "goal: <short goal>" "kickoff" "<branch-or-sha>" "started"
```

2. **Log one row per meaningful decision, test, or pivot.** Record architectural choices, hypothesis results, skipped checks, reverts, and gate outcomes right as they happen. Keep cells concrete: cite the exact command, file, or metric in `evidence`, and use clear outcomes (`ok`, `reverted`, `blocked`, `inconclusive`) in `result`. Done when every major branch point in the run has an appended row.

```bash
bash scripts/log.sh decisions.tsv verify "keep change X" "p95 dropped 22% across 5 A/B runs" "bench.txt" "ok"
```

3. **Record and propagate learned constraints (`DERIVED:`).** When a wave or leaf uncovers a session-scoped invariant, lint trap, or environmental constraint that later lanes must obey, record it in the same 6-column TSV without bloating permanent repo docs:
   - `phase`: `constraint`
   - `decision`: `DERIVED: <imperative rule or discovered trap>`
   - `why`: failure mode avoided
   - `evidence`: exact command, `file:line`, or observed error
   - `result`: `active` (or `superseded` to retire an earlier row with the exact same `DERIVED: ...` decision text)

   Before dispatching the next parallel or sequential wave, run read-only `--constraints` mode and paste its output into downstream leaf briefs. Retire invalidated constraints append-only by logging a new `constraint` row with the same `DERIVED: ...` text and `result=superseded` — never edit prior rows. Done when every discovered session invariant is logged and every downstream wave brief includes the active `--constraints` output.

```bash
# Record a newly discovered constraint
bash scripts/log.sh decisions.tsv constraint "DERIVED: pin UTC timestamps in fixture generators" \
	"local timezone drift breaks golden comparisons" "tests/fixture_test.go:42" "active"

# Retrieve active DERIVED constraints (<decision>\t<evidence>) for downstream briefs
bash scripts/log.sh --constraints decisions.tsv

# Retire an invalidated constraint append-only (exact same DERIVED: decision text)
bash scripts/log.sh decisions.tsv constraint "DERIVED: pin UTC timestamps in fixture generators" \
	"generator now hardcodes UTC internally" "commit 9f3a1c2" "superseded"
```

4. **Self-audit the trail against the session transcript.** Before final handoff, compare every row against the actual commands and tool outputs from this session. If any claim, count, or result drifted from what actually ran, append a `correction` row citing the original timestamp — never rewrite history. Done when every row's `evidence` and `result` match observed run outputs.

```bash
wc -l decisions.tsv && tail -n 10 decisions.tsv
```

5. **Run an independent Attention review.** Dispatch a read-only reviewer (preferably from another model family when your harness supports it; otherwise a fresh independent session) to read the decision log alongside the diff/transcript and emit a short `Attention` section (`reviewed by <model-or-role>`) flagging weak evidence, skipped verification, or risky calls. Include that `Attention` section verbatim in your final handoff. Done when the `Attention` section is attached (or `none` is confirmed by the reviewer).

## Error recovery

- **Failure on wrong argument count (`scripts/log.sh` exits 1):** pass either six positional arguments (`<logfile> <phase> <decision> <why> <evidence> <result>`) or two read-only arguments (`--constraints <logfile>`), quoting multi-word values.
- **Failure on `--constraints` missing or unreadable logfile (`scripts/log.sh` exits 1):** verify the path exists and is readable; a valid log with zero matching active `DERIVED:` rows exits `0` with empty stdout.
- **Gotcha when superseding a `DERIVED:` constraint fails to hide it:** the `decision` text in the `superseded` row MUST match the original `DERIVED: ...` string verbatim (exact case and spacing); copy it from `--constraints` output before appending.
- **Gotcha with leading `=`, `+`, `-`, or `@` in evidence (for example a CLI flag or PR title):** let `scripts/log.sh` prefix it with `'` so spreadsheet viewers cannot execute it as a formula; do not hand-append with `echo`.
- **Fallback when an independent reviewer cannot be spawned (offline or single-session mode):** perform the step-4 transcript self-audit, note `Attention: self-audited only (no independent reviewer available)`, and list the top two calls most worth human scrutiny.

## License

Adapted from `show-me-your-work` in `pstack` (MIT License, Copyright (c) poteto).
