#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/owner-order-mint.sh - UserPromptSubmit hook. Mints a one-push owner
# order token when the owner types a line that begins with `push it`.
#
# eshu's pre-push hook (`ci-gates review-attest pre-push`) refuses an agent
# push that has no review receipt. An owner's push order cannot be proven from
# git, so it travels as a token written HERE, outside the agent's tool calls,
# from a prompt only the owner types. The token binds to the nearest harness
# process (pid + start time) and expires after 60 minutes. Grammar, binding and
# file format: docs/eshu/owner-order-tokens.md. Logic: lib/owner-order-mint.py.
#
# Stdin: {session_id, cwd, prompt, ...}. Stdout: UserPromptSubmit
# `additionalContext` JSON on a mint, else nothing.
#
# Fail-open contract: exits 0 always, so it can never be the reason a prompt
# fails to send. It mints nothing outside an Eshu-family git repo, with no
# harness process in the ancestry, when `ps` fails, or when
# KIT_OWNER_ORDER_MINT_OFF=1 is set in the environment. Agents are refused any
# direct run of this file by command-deny.sh.
set -uo pipefail

[ "${KIT_OWNER_ORDER_MINT_OFF:-0}" = "1" ] && exit 0
command -v python3 >/dev/null 2>&1 || exit 0
helper="$(dirname "${BASH_SOURCE[0]}")/lib/owner-order-mint.py"
[ -f "${helper}" ] || exit 0

python3 -I "${helper}"
exit 0
