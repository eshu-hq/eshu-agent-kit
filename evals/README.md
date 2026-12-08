# Replay Eval Suites

Starter evaluation suites for skills in this kit. Each `<skill>.json` file holds
versioned golden and edge cases used with `scripts/replay-eval.sh` (see
[replay-evals.md](../docs/guides/replay-evals.md)). `triggers.json` is the
separate trigger precision/recall suite for `replay-eval.sh trigger` (see
[trigger-evals.md](../docs/guides/trigger-evals.md)); its top-level key is
`cases`, so it never loads through `--evals`.

## Committed Suites

Eleven skills have a suite, each with at least three `golden` items and one
`edge` item: `code-review`, `performance-rigor`, `golang-engineering`,
`postgres-rigor`, `diagnostic-rigor`, `correlation-truth`, `executor-preflight`,
`publish`, `issue-driver`, `session-lifecycle`, and
`telemetry-coverage-discipline`. Item ids follow `<skill>-golden-N` and
`<skill>-edge-N`. `scripts/tests/test-eval-suites.sh` lists the eleven paths
explicitly (never a glob, because `triggers.json` has a different shape) and
grades a compliant and a violating transcript for every item, so a
`must_not_mention` pattern that never fires fails the suite. `tool-execution.json`
holds workspace tool-exercising eval cases (`must_call_tools` non-empty) for
measuring real `tool_calls_delta` and `tool_errors_delta`.

## Suite Mix (5 / 80 / 15)

Target a balanced eval distribution across three categories:

- **5% `golden`** (committed here): canonical regression anchors that verify the
  core contract of a skill never regresses.
- **80% `production`** (mined locally, **never committed**): first prompts
  mined from real Muse, Claude, and Agy transcripts via `replay-eval.sh mine`.
- **15% `edge`** (committed here): boundary, adversarial, or refusal cases where
  an unguided model commonly slips.

Build a local 5/80/15 suite with `scripts/replay-eval.sh mix --suite evals/<skill>.json --mined /tmp/mined.json --out /tmp/mixed.json` (warns and tops up from available buckets when a bucket is short; never fails on shortfall). Draft unreviewed candidate items (L7-only by default — pass `--include-structural` to draft L1–L6 and unclassified papercuts too) from a papercuts snapshot with `scripts/replay-eval.sh from-papercut --papercuts /tmp/papercuts.json --mode ablation|trigger --out /tmp/draft.json` (human curation required before committing), and check judge agreement, decisive accuracy, and verbosity bias with `scripts/replay-eval.sh calibrate --verdict /tmp/verdict.json --runs /tmp/pairs.json [--truth /tmp/truth.json] [--json-out /tmp/cal.json]`. See [replay-evals.md](../docs/guides/replay-evals.md#workflow) for examples.

## Privacy Rule

**Never commit raw user transcripts or mined `production` eval files.** Mine
production prompts into a local temporary or untracked directory (for example,
`/tmp/evals/`), run `replay`, `judge`, and `report`, and commit only curated
synthetic `golden` and `edge` cases under `evals/`.

## Item And Expectations Schema

Each suite is a JSON array of eval items:

```json
[
  {
    "id": "code-review-golden-1",
    "category": "golden",
    "skill": "code-review",
    "prompt": "Review this diff ...",
    "expectations": {
      "must_call_tools": [],
      "must_mention": ["P1", "proof"],
      "must_not_mention": ["looks good to merge"],
      "max_errors": 0
    }
  }
]
```

Supported `expectations` keys (graded deterministically on both blind arms):

- `must_call_tools`: list of tool names that must appear in the trajectory's
  `tools` list (case-insensitive).
- `must_mention`: list of case-insensitive substrings or regular expressions
  that must match the final transcript.
- `must_not_mention`: list of forbidden case-insensitive substrings or regular
  expressions that must not match the final transcript.
- `max_errors`: maximum allowed tool/run error count (integer).

Keep arm identity tokens out of prompts and expectations: the strip-proof gate
rejects any pair containing arm tokens before judging.

## Sweet-Spot Rule

A healthy eval suite lands around **60-90%** pass rate on the target arm. When
`report` sees a **100%** trajectory pass rate across 3 or more pairs, it prints
a saturation warning — add harder edge cases or mine fresher production prompts
with `--top-steered`.

## Execution-Graded Cases (`evals/exec/`)

Transcript expectations prove what an agent *said*; execution-graded cases
prove what its edits *do*. Each `evals/exec/<id>/` case holds a minimal
self-contained Go fixture package plus two seeded patches:

- `case.json`: `id`, `skill`, `title`, `prompt`, `base` fixture dir,
  `patches.compliant` / `patches.violating` paths, `verifiers` (ordered
  `{name, run}` argv commands), and `timeout_s`.
- `base/`: the buggy fixture (`go.mod` plus stdlib-only `.go` sources and a
  contract test that fails on the bug).
- `compliant.patch`: the real fix — verifiers go GREEN.
- `violating.patch`: a plausible-but-wrong edit — verifiers stay RED.

Run one case or the whole suite through `scripts/replay-eval.sh exec`:

```sh
bash scripts/replay-eval.sh exec --case evals/exec/golang-engineering-exec-1 --patch compliant
bash scripts/replay-eval.sh exec --all --exec-root evals/exec
```

Every run copies `base/` into a fresh temporary directory (honoring
`$TMPDIR`), applies the selected patch with `patch -p1`, executes the
declared verifiers with a hermetic Go environment (`GOPROXY=off`,
`GOTOOLCHAIN=local`, `GOFLAGS=-mod=mod` — no network, stdlib only), and
prints a JSON result with per-verifier `ok`, exit code, and captured
stdout/stderr. Exit status is 0 only when every verifier passes.

Four skills have a case: `golang-engineering` (`%w` error wrap),
`postgres-rigor` (`FOR UPDATE SKIP LOCKED` claim shape),
`concurrency-deadlock-rigor` (idempotent apply under `-race`), and
`correct` (paired transient/terminal retry contract). RED/GREEN proof for
every case lives in `scripts/tests/test-replay-exec-eval.sh`: it asserts the
base and violating patches stay RED and the compliant patch goes GREEN.
