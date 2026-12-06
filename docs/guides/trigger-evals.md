# Trigger Evals

Measure whether skill frontmatter `name` + `description` (loader stops at closing `---`) causes agents to select the skill when appropriate and stay quiet otherwise. Never runs in CI. For post-load outcome impact, see [Replay evals](replay-evals.md).

## Run it

```bash
bash scripts/replay-eval.sh trigger --suite evals/triggers.json --json-out trigger.json
bash scripts/replay-eval.sh trigger --suite evals/triggers.json --harness claude --repeats 3
bash scripts/replay-eval.sh trigger --suite evals/triggers.json --decider-cmd ./my-decider
```

Flags: `--skills-dir DIR` (repeatable, later wins; defaults to `skills/`), `--aliases TSV`, `--model ID`, `--threshold F` (rubric), `--repeats N`, `--timeout SEC`, `--allow-errors`. Exit codes: `0` ok, `1` trial error (suppresses `--json-out` unless `--allow-errors`), `2` bad usage or invalid suite (including `--decider-cmd` with `--harness`).

## Suite schema

`evals/triggers.json` uses `{"version": 1, "cases": [...]}` (key `cases`, not `evals`).

| Field | Meaning |
| --- | --- |
| `id` | Unique string |
| `kind` | `positive`, `negative` (near miss), or `competing` (sibling disambiguation) |
| `prompt` | User prompt to route |
| `expect` | Skills that must trigger (required for `positive`/`competing`; empty for `negative`) |
| `reject` | Skills that must not trigger (required for `negative`/`competing`; `["*"]` = all catalog skills not in `expect`) |

Names resolve through `--aliases` and strip any `prefix:`. Unknown skills, duplicate ids, or overlap between `expect` and `reject` exit `2`.

## Deciders & scoring

All deciders receive `{"prompt": "...", "skills": [{"name": "...", "description": "..."}]}` (sorted by name) and return `{"skills": [...]}`:
- **rubric** (`mode: "lexical-rubric"`): tokens `[a-z0-9]{3,}` minus stopwords; triggers when `|prompt ∩ (name + description)| / |prompt| >= --threshold` (empty prompt triggers nothing; lexical proxy only).
- **cmd** (`mode: "custom"`): external executable on stdin/stdout.
- **claude / agy / muse** (`mode: "router-prompt"`): runs a router prompt in an empty temp dir (not native harness skill loading).

Scoring over labelled `(case x repeat)` trials: TP (`expect` & selected), FN (`expect` & not selected), FP (`reject` & selected), TN (`reject` & not selected). Unlisted selections -> `unlabeled_triggers` (not FP); unknown names -> `unknown_selected` (uncounted). Errored trials are excluded from all counts and fail the run unless `--allow-errors`.
- `precision = TP/(TP+FP)`, `recall = TP/(TP+FN)`, `f1 = 2TP/(2TP+FP+FN)`, `trigger_rate = (TP+FP)/(TP+FP+FN+TN)`, `false_trigger_rate = FP/(FP+TN)`.
- Zero denominator -> `null`, except `f1` is `null` only when `2TP+FP+FN == 0` (so zero-trigger on positives scores `0.0`). Overall reports micro counts + `macro_f1` (mean of non-null per-skill F1).

## Output & `/debrief`

`--json-out` writes `kind: "trigger-eval"`, `version: 1`, `decider`, `mode`, `model`, `threshold`, `repeats`, `suite`, `recorded_at`, `cases`, `trials`, `errors`, `overall`, `per_skill` (counts, rates, `positives`, `negatives`, `unlabeled_triggers`, `description_sha` = first 12 hex of `sha256(name + "\n" + description)`), plus `false_positives`, `false_negatives`, `unknown_selected` (`{case_id, skill, repeat}`, 1-based).

[`debrief`](https://github.com/linuxdynasty/debrief) (`debrief aggregate --trigger-evals PATH`) keeps the newest `recorded_at` per skill/decider (preferring live router over rubric), adds `trigger_precision`/`trigger_recall`/`trigger_f1`/`trigger_decider` to skill rows, exits non-zero on non-`trigger-eval` files, and never mixes trigger JSON into `--evals` win rates.

## Threshold calibration & limits

Rubric default `0.25` was swept on the 39-case / 23-skill starter suite (re-sweep on mined prompts before relying on it):

| Threshold | FP | FN | Precision | Recall | F1 | Macro F1 |
| --- | --- | --- | --- | --- | --- | --- |
| 0.20 | 3 | 0 | 0.9118 | 1.0000 | 0.9538 | 0.9681 |
| 0.25 | 2 | 0 | 0.9394 | 1.0000 | 0.9688 | 0.9826 |
| 0.30 | 1 | 1 | 0.9677 | 0.9677 | 0.9677 | 0.9826 |
| 0.40 | 1 | 6 | 0.9615 | 0.8065 | 0.8772 | 0.8536 |

Limits: rubric measures word overlap only (use a live router for semantics); router-prompt may diverge from native triggering; live harnesses may still load global skills; sorted catalog order can bias selection.
