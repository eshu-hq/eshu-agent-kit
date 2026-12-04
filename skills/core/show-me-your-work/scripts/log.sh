#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Adapted from pstack skills/show-me-your-work/scripts/log.sh (Copyright (c) poteto).
#
# Append a well-formed row to a show-me-your-work decision log (TSV), or
# read active DERIVED constraints from an existing log.
# Usage:
#   log.sh <logfile> <phase> <decision> <why> <evidence> <result>
#   log.sh --constraints <logfile>
set -euo pipefail

usage() {
	printf 'usage: log.sh <logfile> <phase> <decision> <why> <evidence> <result>\n' >&2
	printf '       log.sh --constraints <logfile>\n' >&2
}

if [ "${1:-}" = "--constraints" ]; then
	if [ "$#" -ne 2 ]; then
		usage
		exit 1
	fi
	logfile="$2"
	if [ ! -f "$logfile" ] || [ ! -r "$logfile" ]; then
		printf 'log.sh: cannot read logfile: %s\n' "$logfile" >&2
		exit 1
	fi
	awk -F '\t' '
		NR == 1 && $1 == "ts" && $2 == "phase" { next }
		NF >= 6 && $2 == "constraint" && index($3, "DERIVED: ") == 1 {
			key = $3
			if (!(key in seen)) {
				seen[key] = 1
				order[++n] = key
			}
			status[key] = $6
			if ($6 != "superseded") {
				evidence[key] = $5
			}
		}
		END {
			for (i = 1; i <= n; i++) {
				key = order[i]
				if (status[key] != "superseded") {
					printf "%s\t%s\n", key, evidence[key]
				}
			}
		}
	' <"$logfile"
	exit 0
fi

if [ "$#" -ne 6 ]; then
	usage
	exit 1
fi

logfile="$1"
shift

logdir="$(dirname "$logfile")"
if [ -n "$logdir" ] && [ "$logdir" != "." ] && [ ! -d "$logdir" ]; then
	mkdir -p "$logdir"
fi

# Append with `>>` so concurrent/network-mount checks never clobber prior rows.
if [ ! -s "$logfile" ]; then
	printf 'ts\tphase\tdecision\twhy\tevidence\tresult\n' >>"$logfile"
fi

ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
# Flatten tabs/newlines/CR to spaces and neutralize spreadsheet formula prefixes
# (=, +, -, @) with a leading single quote so untrusted evidence cannot execute.
clean() {
	local v
	v=$(printf '%s' "$1" | tr '\t\n\r' '   ')
	case "$v" in
	=* | +* | -* | @*) printf "'%s" "$v" ;;
	*) printf '%s' "$v" ;;
	esac
}

printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
	"$ts" "$(clean "$1")" "$(clean "$2")" "$(clean "$3")" "$(clean "$4")" "$(clean "$5")" \
	>>"$logfile"
