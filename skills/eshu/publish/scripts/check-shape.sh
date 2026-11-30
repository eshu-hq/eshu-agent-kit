#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# check-shape.sh - advisory shape check for a PR body or issue draft.
#
# Usage: check-shape.sh [--pr|--issue|--issue-checklist] <file>
#
# Run it on the draft before you capture a review receipt. It checks the shape
# rules of the eshu-publish skill. Review wording with its repository guide.
#
#   FAIL: the text breaks a rule that makes it hard to read. Fix it.
#   WARN: advice. Judge it.
#
# Exit 0: no FAIL. Exit 1: at least one FAIL. Exit 2: bad usage.
#
# Prose is any block of lines that is not a list, a table, a heading, a quote,
# a fenced block, or inside <details>. Data in a fence or in <details> never
# trips the paragraph rule: that is where long data belongs. Lengths are counted
# in bytes, so a paragraph with many non-ASCII characters counts a little high.
# That is why a paragraph warns at 600 and fails only above 800.
#
# One rule reads every line, fenced or not: a line that carries an environment
# or organization identifier FAILs (scripts/lib/private-identifier-pattern.sh,
# the definition shared with the no-private-identifiers gate). Evidence belongs
# in <details>, but an identifier does not.
set -euo pipefail

mode="pr"
file=""
for arg in "$@"; do
	case "${arg}" in
	--pr) mode="pr" ;;
	--issue) mode="issue" ;;
	--issue-checklist) mode="issue-checklist" ;;
	-h | --help)
		sed -n '5,21p' "$0" | sed 's/^# \{0,1\}//'
		exit 0
		;;
	*) file="${arg}" ;;
	esac
done
if [ -z "${file}" ] || [ ! -f "${file}" ]; then
	echo "usage: check-shape.sh [--pr|--issue|--issue-checklist] <file>" >&2
	exit 2
fi

# The private-identifier pattern lives beside this script under lib/ (kit
# layout). When absent there, fall back to the repository's scripts/lib four
# levels above (eshu checkout layout, also through the .claude/.codex skill
# links). A missing lib fails the check: a silent skip would read as a clean
# body. The vendored copy must stay byte-identical to the eshu source until
# the eshu checkout consumes this skill from the kit.
extra_fails=0
script_dir="$(cd "$(dirname "$0")" && pwd)"
pattern_lib="${script_dir}/lib/private-identifier-pattern.sh"
if [ ! -f "${pattern_lib}" ]; then
	pattern_lib="$(cd "${script_dir}/../../../.." && pwd)/scripts/lib/private-identifier-pattern.sh"
fi
if [ -f "${pattern_lib}" ]; then
	# shellcheck source=lib/private-identifier-pattern.sh
	source "${pattern_lib}"
	id_rc=0
	id_hits="$(rg -n -e "${PRIVATE_IDENTIFIER_PATTERN}" "${file}" | cut -d: -f1)" || id_rc=$?
	if [ "${id_rc}" -gt 1 ]; then
		echo "FAIL private-identifier: the scan failed (exit ${id_rc}); the text was not verified"
		extra_fails=1
	elif [ -n "${id_hits}" ]; then
		while IFS= read -r id_line; do
			echo "FAIL private-identifier: line ${id_line} carries an environment or organization identifier; rephrase it (QA environment, production environment, repo-X)"
			extra_fails=$((extra_fails + 1))
		done <<<"${id_hits}"
	fi
else
	echo "FAIL private-identifier: pattern lib not found at ${pattern_lib}; the text was not verified"
	extra_fails=1
fi

LC_ALL=C awk -v mode="${mode}" -v extra_fails="${extra_fails}" '
function fail(rule, msg) { print "FAIL " rule ": " msg; fails++ }
function warn(rule, msg) { print "WARN " rule ": " msg }
# fencemark sets mk_c, mk_n, mk_rest when s starts with 3 or more of ` or ~.
function fencemark(s,   c, n) {
  mk_c = ""; mk_n = 0; mk_rest = ""
  c = substr(s, 1, 1)
  if (c != "`" && c != "~") return 0
  n = 0
  while (substr(s, n + 1, 1) == c) n++
  if (n < 3) return 0
  mk_c = c; mk_n = n; mk_rest = substr(s, n + 1)
  return 1
}
function flush(   first, w, len) {
  if (n > 0) {
    first = firstline
    if (first ~ /^(\||- |\* |\+ |[0-9]+[.)] |#|<|>)/) {
      if (nlist > 10) warn("block", "a list or table of " nlist " lines sits outside <details>; collapse it")
    } else {
      len = length(buf)
      if (len > 800) fail("paragraph", len " bytes in one paragraph, over 800; it starts: " substr(buf, 1, 50))
      else if (len > 600) warn("paragraph", len " bytes in one paragraph, over 600; split it or use a list")
      if (!leadseen && !seenh2 && first ~ /^\*\*/ && buf ~ /\*\*$/) {
        leadseen = 1
        leadwords = split(buf, w, " ")
      }
    }
  }
  n = 0; nlist = 0; buf = ""; firstline = ""
}
{
  line = $0
  sub(/\r$/, "", line)
  sub(/[ \t]+$/, "", line)
  if (!started && line !~ /^[ \t]*$/) { started = 1; firstreal = line }
  t = line
  gsub(/`[^`]*`/, "", t)
  if (t ~ /REPLACE:/) replace++
  full_low = tolower(line)
  if (full_low ~ /(clean preliminary review|0 p0[^a-z0-9]*0 p1|p0=0[^a-z0-9]*p1=0)/) {
    if (full_low !~ /(review-attest|(verdict|receipt|head|sha)[[:space:]:=`#-]+[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]+)/) unbacked_rev_claim = 1
  }
  if (full_low ~ /(full([[:space:]]+[a-z0-9_.\/-]+)?[[:space:]]+suite[[:space:]]+(green|pass)|all[[:space:]]+tests[[:space:]]+pass)/) {
    if (full_low !~ /(live[- ]?(db|postgres|neo4j|backend|test)|dsn|hermetic|t\.skip|skipped[[:space:]]+(live|db|postgres|integration)|[0-9]+[[:space:]]+skip)/) unscoped_full_suite = 1
  }
  t = line
  sub(/^[ \t]+/, "", t)
  if (infence) {
    if (fencemark(t) && mk_c == fch && mk_n >= fn && mk_rest == "") {
      infence = 0
      if (!indet && !diagram && fencelines > 10) warn("block", "a fenced block of " fencelines " lines sits outside <details>; collapse it")
    } else fencelines++
    next
  }
  if (fencemark(t)) {
    flush(); infence = 1; fch = mk_c; fn = mk_n; fencelines = 0
    diagram = (mk_rest ~ /^[ \t]*mermaid/)
    next
  }
  if (line ~ /^[ \t]*<details/) {
    flush()
    if (line !~ /<\/details>/) indet = 1
    next
  }
  if (line ~ /^[ \t]*<\/details>[ \t]*$/) { flush(); indet = 0; next }
  if (indet) next
  clean = line
  gsub(/``[^`]*``/, "", clean)
  gsub(/`[^`]*`/, "", clean)
  gsub(/https?:\/\/[^[:space:])>]+/, "", clean)
  low = tolower(clean)
  if (low ~ /(i hope this helps|let me know if|great question|happy to help)/) slop_chat++
  if (low ~ /(^|[^a-z])(delve|tapestry|testament|pivotal|vibrant|flywheel|north star)([^a-z]|$)/) slop_vocab++
  if (low ~ /not just .* but /) slop_contrast++
  if (clean ~ /(^|[^A-Za-z0-9_.-])S[0-9]+-[A-Z][A-Z0-9_-]*([^A-Za-z0-9_-]|$)/ ||
      clean ~ /(^|[^A-Za-z0-9_.-])[Gg]ate[[:space:]]+[A-Z]([^A-Za-z0-9_-]|$)/ ||
      clean ~ /(^|[^A-Za-z0-9_.-])[Bb]ar[[:space:]]*\([a-z0-9]\)([^A-Za-z0-9_-]|$)/ ||
      low ~ /(^|[^A-Za-z0-9_.-])(t[0-9]+[[:space:]]+census|arbiter[[:space:]]+delta)([^A-Za-z0-9_-]|$)/ ||
      clean ~ /(^|[^A-Za-z0-9_.-])[Ll]ane[-_[:space:]]+[0-9]+[A-Za-z]?([^A-Za-z0-9_-]|$)/ ||
      clean ~ /(^|[^A-Za-z0-9_.-])M[0-9][0-9]+([^A-Za-z0-9_-]|$)/ ||
      clean ~ /(^|[^A-Za-z0-9_.-])[Ww]ave[-_[:space:]]+[0-9]+([^A-Za-z0-9_-]|$)/) {
    fail("shorthand", "line " NR " contains unexplained session shorthand outside <details>; write plain English or move session IDs into <details>")
  }
  if (line ~ /^#+[ \t]/) {
    flush()
    if (line ~ /^## /) {
      h2++; seenh2 = 1
      if (line ~ /^## Problem/) problem = 1
      if (line ~ /^## Acceptance criteria/) accept = 1
    }
    next
  }
  if (line ~ /^\|[ \t]*At a glance[ \t]*\|/) glance = 1
  if (line ~ /NOT_CHECKED/) notchecked = 1
  total += length(line) + 1
  if (line ~ /^[ \t]*$/) { flush(); next }
  # A list may follow its intro line with no blank line, so a list item that
  # starts while a prose block is open closes that block first.
  if (n > 0 && line ~ /^(- |\+ |\* |[0-9]+[.)] )/ && firstline !~ /^(\||- |\* |\+ |[0-9]+[.)] |#|<|>)/) flush()
  if (n == 0) firstline = line
  buf = (n == 0) ? line : buf " " line
  n++
  if (line ~ /^(\||- |\+ |\* |[0-9]+[.)] )/) nlist++
}
END {
  flush()
  fails += extra_fails
  if (infence) warn("fence", "a code fence was never closed; the text after it was not checked")
  if (indet) warn("details", "a <details> block was never closed; the text after it was not checked")
  if (mode == "pr" &&
      firstreal !~ /^(Refs|Fixes) #[0-9]+/ &&
      firstreal !~ /^Refs [A-Za-z0-9][A-Za-z0-9-]*\/[A-Za-z0-9_.-]+#[0-9]+\./)
    fail("ref", "the first line must start with Refs #N., Fixes #N., or Refs owner/repo#N.")
  if (!started) fail("empty", "the draft is empty")
  if (!leadseen && mode != "issue-checklist") fail("lead", "no lead: the first paragraph after the Refs line must be bold from start to end")
  else if (leadwords > 45) warn("lead", "the lead has " leadwords " words; aim for 45 or fewer")
  if (mode == "pr") {
    if (!glance) {
      if (total < 600 && h2 == 0) warn("glance", "no At a glance table; it is optional for a body under 600 characters with no ## heading")
      else fail("glance", "no table whose header starts with | At a glance |")
    }
    if (total > 1200 && h2 < 2) warn("headings", "a body over 1200 characters should have at least 2 ## headings")
    if (!notchecked) warn("notchecked", "no NOT_CHECKED line; say what you did not run")
    if (unbacked_rev_claim) fail("unbacked-review-claim", "PR body claims a clean review (0 P0/0 P1) without naming review-attest or a verdict/receipt/HEAD SHA on the same line")
    if (unscoped_full_suite) fail("unscoped-full-suite", "PR body claims full suite green without qualifying live/DSN/SKIP/hermetic scope on the same line")
  } else if (mode == "issue") {
    if (!problem) fail("problem", "no ## Problem heading")
    if (!accept) fail("acceptance", "no ## Acceptance criteria heading")
  }
  if (replace > 0) warn("placeholder", replace " line(s) still contain REPLACE:; fill or delete them")
  if (slop_chat > 0) warn("slop", slop_chat " line(s) contain chatbot filler (I hope this helps / Let me know if); cut it")
  if (slop_vocab > 0) warn("slop", slop_vocab " line(s) contain AI buzzwords (delve/pivotal/testament/flywheel/north star); use concrete words")
  if (slop_contrast > 0) warn("slop", slop_contrast " line(s) use not-just-X-but-Y framing; state the point directly")
  if (fails == 0) print "OK shape check passed (" mode ")"
  exit (fails > 0)
}
' "${file}"
