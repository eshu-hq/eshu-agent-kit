# Replay Evals

Measure whether loading a skill changes outcomes across **Claude**, **Agy**, and **Muse** by replaying prompts in isolated workspaces (`with-skill` vs `without-skill`), grading trajectory expectations, and blind A/B judging. Runs locally only (never in CI). Starter suites: [evals/README.md](../../evals/README.md). For description routing, see [Trigger evals](trigger-evals.md). Run `bash scripts/replay-eval.sh --help` for full subcommand usage.

## Workflow

1. **Mine & prepare suites** (keep mined transcripts local, never commit):
   - `mine`: auto-discovers Muse/Claude/Agy roots (`--sessions-root` to override, `--query REGEX`, `--category golden|production|edge`).
   - `mix`: builds a deterministic 5/80/15 suite (`--suite`, `--mined`, `--target-size`, optional `--skill`; warns and tops up on bucket shortfalls).
   - `from-papercut`: drafts unreviewed `--mode ablation|trigger` items from a papercut snapshot (curate before committing).
   - `calibrate`: reports judge agreement, decisive accuracy, and verbosity bias (`--verdict`, `--runs`, optional `--truth`, `--json-out`).

2. **Replay in isolated workspaces** (`replay --evals ... --skill ... --harness claude|agy|muse --workspace ... --repeats N --out /tmp/pairs.json --seal /tmp/seal.json`):
   Default `--runner` (`scripts/replay-runner.sh`, inspect with `--dry-run-cmd`) creates and cleans up a detached temporary git worktree (or temp dir) per arm:
   - `claude`: `--output-format stream-json --verbose --no-session-persistence --disable-slash-commands`, plus `--append-system-prompt-file <SKILL.md>` on `with-skill`.
   - `agy`: `--output-format json --disable-slash-commands -p=<prompt>`, prepending `SKILL.md` on `with-skill`.
   - `muse`: `muse exec --json --no-session-log --disable-web-tools --disable-reminders --disable-request-user-input --no-foreign-personal-context --approval-mode never --trust-workspace --workspace <iso_dir> --prompt-file <file>` (prompt file outside `<iso_dir>`). Prepends `SKILL.md` on `with-skill`; strips `<iso_dir>/.agents/skills` on `without-skill`.

3. **Blind-judge & grade trajectories** (`judge --runs /tmp/pairs.json [--judge-harness claude|agy|muse | --judge-cmd PATH] --out /tmp/verdict.json`):
   - Without `--judge-harness` or `--judge-cmd`, uses offline rubric `0.55 * goal_coverage + 0.20 * tool_use + 0.25 * error_free`.
   - `--judge-cmd` receives each pair JSON on stdin and prints `A`, `B`, or `TIE`.
   - Items with `expectations` (`must_call_tools`, `must_mention`, `must_not_mention`, `max_errors`) are graded deterministically on both anonymous arms.

4. **Report & export JSON for `/debrief`** (`report --verdict ... --seal ... [--aa-verdict FILE] [--json-out FILE] [--history FILE | --default-history]`):
   - Prints win rate, A/A noise band (`kind == "aa"` or `--aa-verdict`), trajectory pass rates (sweet-spot warning if `with-skill` hits 100% over 3+ pairs), token/latency deltas, and tool-call/error deltas (`with-skill` minus stripped).
   - `--json-out` contract for `/debrief --evals`: adds `tool_calls_delta`, `tool_errors_delta`, `tool_pairs`, `skill_sha`, and `kind: "ablation"`.
   - **Null semantics:** tool/error deltas are `null` (never `0`) without `--seal`, on legacy verdicts, or when the runner omits `tools`. `skill_sha` is sha256 of injected `SKILL.md` bytes captured at `replay` time in `seal.json` (`null` on flat legacy seal, missing skill, or mid-replay edit). `agy` reports `errors` as a 0/1 status flag, not a tool-error count.
   - **History ledger:** `--history PATH` or `--default-history` (`$DEBRIEF_DATA_DIR/replay-eval-history.jsonl`, default `$XDG_DATA_HOME/eshu-agent-kit/`) requires `--seal` (exits 2 otherwise) and appends compact sorted-key JSON via atomic `O_APPEND` (no lock/prune). `/debrief aggregate --eval-history [PATH]` keeps the newest 20 `(skill, harness, skill_sha)` versions (shows 5, never averages, flags changes inside the noise band as `within noise`, ignores non-`ablation` records).

### Tool-call counting

`tool_calls` is pre-truncation length of the runner's `tools` list (before the 50-entry pair cap): `tool_use` blocks on Claude, `tool_batch.effect.terminal` events on Muse, and the CLI `tools` list on Agy (compare Agy deltas against Agy only).

## Blindness And Strip-Proof Gate

`blind_traj` strips `skill_count`, `skills`/`mode`/`arm` fields, and arm tokens (`with-skill`, `without-skill`, underscore forms) before pairing. `judge` runs a strip-proof taint scan over the full pair package and refuses tainted input. Arm labels live only in `seal.json`.
