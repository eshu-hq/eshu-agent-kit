#!/usr/bin/env bash
# scripts/replay-eval.sh — Multi-harness replay evals (issue #103).
#
# Mine first prompts from Muse, Claude, or Agy transcripts, replay each prompt
# with a target skill loaded vs stripped (via built-in isolated runner or custom
# --runner), blind-judge A/B pairs with trajectory grading, and report win rate,
# noise band, pass rates, cost delta, and latency delta.
#
# Subcommands: mine | replay | judge | report | trigger | ablate | exec (see --help on each).
# `trigger` scores description trigger precision/recall (docs/guides/trigger-evals.md).
# `ablate` runs N-condition orphan-commit doc ablations with cross-family judging.
# `exec` runs hermetic execution-graded fixture cases (evals/exec/, issue #196).
# Credential-dependent harnesses (mine/replay/judge) run outside CI by design;
# the exec self-test (scripts/tests/test-replay-exec-eval.sh) runs in CI via
# scripts/run-tests.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="${SCRIPT_DIR}/lib"

usage() {
	cat >&2 <<'EOF'
Usage: bash scripts/replay-eval.sh <mine|replay|judge|report|trigger|mix|from-papercut|calibrate|ablate|exec> [options...]

Examples:
  bash scripts/replay-eval.sh mine --harness all --skill code-review --top-steered --out evals.json
  bash scripts/replay-eval.sh mix --suite evals/code-review.json --mined /tmp/mined.json --out /tmp/mixed.json
  bash scripts/replay-eval.sh replay --evals evals/code-review.json --skill code-review --harness claude --out pairs.json --seal seal.json --repeats 3
  bash scripts/replay-eval.sh judge --runs pairs.json --judge-harness claude --out verdict.json
  bash scripts/replay-eval.sh calibrate --verdict verdict.json --runs pairs.json --json-out cal.json
  bash scripts/replay-eval.sh report --verdict verdict.json --seal seal.json --json-out summary.json
  bash scripts/replay-eval.sh from-papercut --papercuts /tmp/papercuts.json --mode ablation --out /tmp/draft.json
  bash scripts/replay-eval.sh trigger --suite evals/triggers.json --harness rubric --json-out trigger.json
EOF
}

if ! command -v python3 >/dev/null 2>&1; then
	echo "replay-eval: python3 is required" >&2
	exit 1
fi

cmd="${1:-}"
[ -n "${cmd}" ] || {
	usage
	exit 2
}
shift

case "${cmd}" in
mine | replay)
	exec python3 -B "${LIB}/replay_eval.py" "${cmd}" "$@"
	;;
judge | report)
	exec python3 -B "${LIB}/replay_judge.py" "${cmd}" "$@"
	;;
trigger)
	exec python3 -B "${LIB}/replay_trigger.py" "$@"
	;;
mix | from-papercut | calibrate)
	exec python3 -B "${LIB}/replay_calibrate.py" "${cmd}" "$@"
	;;
ablate)
	exec python3 -B "${LIB}/replay_ablate.py" "$@"
	;;
exec)
	exec python3 -B "${LIB}/replay_exec_eval.py" "${cmd}" "$@"
	;;
-h | --help)
	usage
	exit 0
	;;
*)
	echo "replay-eval: unknown subcommand: ${cmd}" >&2
	usage
	exit 2
	;;
esac
