# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/tests/proof-gate-not-run-cases.sh - sourced by test-proof-gate.sh.
# Covers honest `not_run (<reason>)` rows in a PR body's ## Proof section:
# accepted with a reason, rejected without one, and never covering another
# requirement.
# shellcheck shell=bash

cat >"${WORK}/pr-not-run.md" <<EOF
Refs #180.

**Updates reducer step logic for deterministic batching.**

| At a glance | |
|---|---|
| Scope | Reducer step logic and unit test |
| Proof | Verified at \`${HEAD_SHA}\` |

## Proof

- focused-tests: \`go test ./go/internal/reducer/...\` PASS at \`${HEAD_SHA}\`
- race: not_run (needs the full race lane; CI go-race runs it)
- scaled-perf: not_run (no QA corpus until this is deployed; owed after deploy)
- contention: not_run (needs a live Postgres, not available locally)
- producer-consumer: not_run (replay needs the deployed pipeline)
- flow-diagram: topology unchanged (work stays inside reducer stage)

**NOT_CHECKED:** live cluster run.
EOF
expect_allow "gh pr create GREEN: honest not_run rows with a reason are accepted" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-not-run.md"

cat >"${WORK}/pr-not-run-bare.md" <<EOF
Refs #180.

**Updates reducer step logic for deterministic batching.**

| At a glance | |
|---|---|
| Scope | Reducer step logic and unit test |

## Proof

- focused-tests: \`go test ./go/internal/reducer/...\` PASS at \`${HEAD_SHA}\`
- race: not_run
- scaled-perf: not_run
- contention: not_run
- producer-consumer: not_run
- flow-diagram: topology unchanged

**NOT_CHECKED:** live cluster run.
EOF
expect_block "gh pr create RED: not_run without a reason is not accepted" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-not-run-bare.md" "needs a reason"

cat >"${WORK}/pr-not-run-one.md" <<EOF
Refs #180.

**Updates reducer step logic for deterministic batching.**

| At a glance | |
|---|---|
| Scope | Reducer step logic and unit test |

## Proof

- focused-tests: \`go test ./go/internal/reducer/...\` PASS at \`${HEAD_SHA}\`
- race: not_run (needs the full race lane; CI go-race runs it)

**NOT_CHECKED:** live cluster run.
EOF
expect_block "gh pr create RED: a not_run row for race does not cover scaled-perf" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-not-run-one.md" "scaled-perf"

# Every failure hint offers the not_run option, so a blocked author learns it.
expect_block "gh pr create RED: race hint offers not_run" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-missing-race-perf.md" "race: not_run ("
expect_block "gh pr create RED: scaled-perf hint offers not_run" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-missing-race-perf.md" "scaled-perf: not_run ("
expect_block "gh pr create RED: generic remediation offers not_run" "${R_PR}" "gh pr create --title 't' --body-file ${WORK}/pr-ui-missing.md" "not_run ("
