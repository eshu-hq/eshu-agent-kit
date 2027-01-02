# Replay Evals

Measure whether loading a skill changes outcomes across **Claude**, **Agy**, and **Muse** by replaying prompts in isolated workspaces (`with-skill` vs `without-skill`), grading trajectory expectations, and blind A/B judging. Runs locally only (never in CI). Starter suites: [evals/README.md](https://github.com/eshu-hq/eshu-agent-kit/blob/main/evals/README.md). For description routing, see [Trigger evals](trigger-evals.md). Run `bash scripts/replay-eval.sh --help` for full subcommand usage.

## Workflow

1. **Mine & prepare suites** (keep mined transcripts local, never commit):
   - `mine`: auto-discovers Muse/Claude/Agy roots (`--sessions-root` to override, `--query REGEX`, `--category golden|production|edge`).
   - `mix`: builds a deterministic 5/80/15 suite (`--suite`, `--mined`, `--target-size`, optional `--skill`; warns and tops up on bucket shortfalls).
   - `from-papercut`: drafts unreviewed `--mode ablation|trigger` items from a papercut snapshot — L7-only by default (L1–L6 and unclassified papercuts are skipped for structural `/correct` fixes; pass `--include-structural` to draft them too; curate before committing).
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

## Ablate (N-Condition Orphan-Commit Ablations)

`bash scripts/replay-eval.sh ablate <materialize|run|strip|decide>` runs
multi-condition (e.g. `A` full / `B` domain-only / `C` minimal root) doc
ablations over `AGENTS.md`, `docs/`, `rules/`, and `skills/`, with
cross-family blinded judging. Condition specs live in `evals/` (see
[evals/ablate-conditions.example.json](https://github.com/eshu-hq/eshu-agent-kit/blob/main/evals/ablate-conditions.example.json));
re-running `materialize` after doc edits refreshes the orphan commits.

1. `materialize --repo PATH --spec FILE --out MANIFEST` overlays each
   condition onto HEAD as a root (orphan) commit and asserts pairwise that
   only `.md` files differ (naming the offender otherwise).
2. `run --repo PATH --manifest FILE --executor CMD --prompt-file FILE
   --exec-family FAMILY --replicates N --out RUNS --audit AUDIT` executes one
   prompt per condition per replicate, each inside its own ref-scrubbed clone
   and failing on any read/write outside the clone and replicate homes.
3. `strip --repo PATH --manifest FILE [--ref NAME] [--context N]
   [--redact GLOB ...] --out PKG --seal SEAL` emits `-U0` blinded diffs (full
   SHAs stripped everywhere, abbreviated SHAs stripped in `index`/`commit`
   identifier lines, condition names scrubbed with per-name counts in the
   seal, registry/index hunks redacted with `+N/-M` counts, empty blinded
   diffs refused as identical conditions) as a shuffled blinded package
   plus a seal mapping blind ids back to directions. `--redact` globs
   extend the always-on `skills/registry.md` default redaction (deduped);
   the seal records the effective list.
4. `decide --pkg PKG --seal SEAL --exec-family FAMILY --judge-family FAMILY
   --judge-cmd CMD --ref NAME --threshold FLOAT --judge-repeats N
   [--timeout SECS] --out FILE`
   refuses same-family judging, scores each blinded diff (each `--judge-cmd`
   call is bounded by `--timeout` seconds, default 180, honored exactly as
   given — a judge that overruns it fails the run instead of scoring), and
   reports per-condition median fwd/rev deltas against the pre-registered
   threshold with a prune-safe recommendation.

### Isolation model (what is enforced, and the residuals)

- Each replicate clones exactly one condition commit (`git init` + `git fetch
  <sha>` + detached checkout): no other refs, no remotes, no reflog
  reachability to siblings or base history. `git log --all`, `git branch`,
  `git show <other-ref>:<path>`, and `git cat-file` on sibling/base SHAs all
  fail inside the clone (covered adversarially in `test-replay-ablate.sh`).
  Residual: the source repo still holds every condition branch by design.
- Each replicate gets fresh `HOME`/`CODEX_HOME`/`CLAUDE_CONFIG_DIR`/`TMPDIR`
  homes, an allowlisted env (`PATH` plus locale/`TZ`/`TERM` only — no token,
  `GIT_*`, or parent-tmpdir inheritance), real harness files (Claude
  `settings.json` with empty `hooks`, Codex `config.toml` with
  `approval_policy = "on-request"` and no `trust_level` entries so
  project-layer `.codex/` stays untrusted), and a per-replicate transcript
  leak audit separating reads from writes.
- After the executor exits, the harness scans the replicate dir for files
  the transcript never reported in `files_written` and fails the
  replicate naming them, recording the offenders in the audit's
  `unreported` list (`[]` on success; a failed `git` query fails the
  replicate instead of skipping the check). Worktree edits are caught via
  config-proof `git status --porcelain -uall` (plus a HEAD-vs-condition-sha
  comparison that catches committed edits; git-ignored droppings excluded)
  and everywhere else by file set against the harness-known files.
  Writes inside the harness-provided homes (`HOME`/`CODEX_HOME`/
  `CLAUDE_CONFIG_DIR`/`TMPDIR`/`XDG_*` under the replicate dir) are
  exempt from this scan — benign session/cache state lands there — so an
  unreported home write is not detected (accepted: homes are fresh
  per-replicate sandboxes discarded after the run; only paths the
  transcript reports are leak-audited). Executors must report everything
  else they write under the replicate dir. (The suite's
  clone-content assertions inspect the preserved worktrees and so run
  under `--keep-tmp`; the unreported-file gate itself runs inline on
  every replicate with or without `--keep-tmp`.)
- Residuals (not enforced, stated honestly): no repo-documented config key
  disables Codex memories, so none is claimed; Muse/Agy have no
  repo-documented config-file format (the runner passes CLI flags instead),
  so no file is written for them; single uppercase letters in prose matching
  a condition name are over-redacted and counted in the seal's
  `scrub_counts`; lowercase single-char condition names are left unblinded
  and listed in the seal's `unscrubbed_names`.

### Verdict

`decide` scores each direction over `--judge-repeats`, takes the median (not
the mean), and marks a condition `prune-safe` when `median_fwd -
median_rev >= --threshold`, else `regressed`. The recommendation is the
highest-ranked prune-safe condition, or null when all regressed.
