# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/lib/command-deny-rules.awk - git and gh rules for command-deny.awk.
#
# Loaded together with command-deny.awk (`awk -f command-deny.awk -f
# command-deny-rules.awk`); it holds functions only. It reads the scanner's
# W/NW word arrays, the GITVAL/COMMITVAL tables built in its BEGIN block, the
# LOWALL text, and calls hit() to deny.

function gitrules(d, k, n,   j, sc, m, w, skip, len, q, ch)
{
	j = k + 1
	while (j <= n && substr(W[d, j], 1, 1) == "-") {
		w = W[d, j]
		j++
		if (w in GITVAL) j++
	}
	sc = (j <= n) ? W[d, j] : ""
	if (sc == "stash") {
		hit("git stash is blocked here; use git diff or a throwaway worktree (all worktrees share one stash stack).")
		return
	}
	skip = 0
	for (m = j + 1; m <= n; m++) {
		w = W[d, m]
		if (skip) {
			skip = 0 # the value of -m/-F/...: never a flag
			continue
		}
		if (w == "--no-verify") {
			hit("--no-verify is blocked here; fix the failing hook instead of skipping it.")
			return
		}
		if (sc != "commit") continue
		if (w in COMMITVAL) {
			skip = 1
			continue
		}
		# Short cluster: `n` before the first value-taking letter is -n
		# (--no-verify); after it the rest of the word is that flag's value
		# (-mdone, -uno, -unormal).
		if (w ~ /^-[a-zA-Z]+$/) {
			len = length(w)
			for (q = 2; q <= len; q++) {
				ch = substr(w, q, 1)
				if (ch == "n") {
					hit("--no-verify is blocked here; fix the failing hook instead of skipping it.")
					return
				}
				if (index("mFCctuS", ch)) {
					if (q == len && ch != "u" && ch != "S") skip = 1
					break
				}
			}
		}
	}
}

function ghrules(d, k, n,   j, w, lw, p1, p2, val, rr, method, write, input, cop)
{
	p1 = ""
	p2 = ""
	for (j = k + 1; j <= n; j++) {
		w = W[d, j]
		if (substr(w, 1, 1) == "-") {
			if (w == "-R" || w == "--repo" || w == "--hostname") j++
			continue
		}
		if (p1 == "") p1 = w
		else {
			p2 = w
			break
		}
	}
	if (p1 == "pr" && (p2 == "edit" || p2 == "create")) {
		for (j = k + 1; j <= n; j++) {
			lw = tolower(W[d, j])
			val = ""
			if (lw == "--add-reviewer" || lw == "--reviewer" || lw == "-r") {
				if (j < n) val = tolower(W[d, j + 1])
			} else if (lw ~ /^--(add-)?reviewer=/ || lw ~ /^-r=/) {
				val = lw
			}
			if (index(val, "copilot")) {
				hit("Copilot review requests are blocked here; request human or named reviewers only.")
				return
			}
		}
	} else if (p1 == "api") {
		rr = 0
		method = ""
		write = 0
		input = 0
		cop = 0
		for (j = k + 1; j <= n; j++) {
			lw = tolower(W[d, j])
			if (index(lw, "requested_reviewers")) rr = 1
			if (index(lw, "copilot")) cop = 1
			if ((lw == "-x" || lw == "--method") && j < n) method = toupper(W[d, j + 1])
			else if (lw ~ /^--method=/) method = toupper(substr(lw, 10))
			else if (lw ~ /^-x[a-z]+$/) method = toupper(substr(lw, 3))
			if (lw == "-f" || lw == "--field" || lw == "--raw-field" || lw ~ /^--(raw-)?field=/ || lw ~ /^-f./) write = 1
			if (lw == "--input" || lw ~ /^--input=/) {
				write = 1
				input = 1
			}
		}
		# gh sends GET unless a body flag is present; an explicit -X wins.
		if (method == "") method = write ? "POST" : "GET"
		# Copilot must appear in this gh command's own words; the payload of
		# `--input` is invisible here, so only then is the whole command read.
		if (input && index(LOWALL, "copilot")) cop = 1
		if (rr && cop && method != "GET" && method != "DELETE") {
			hit("Copilot review requests are blocked here (requested_reviewers API); request human or named reviewers only.")
		}
	}
}
