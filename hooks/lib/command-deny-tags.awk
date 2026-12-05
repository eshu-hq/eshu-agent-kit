# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/lib/command-deny-tags.awk - the tag-push rule for command-deny.awk.
#
# Loaded after command-deny-guards.awk; it holds functions only. An agent may not
# push a tag (--tags, --follow-tags, --mirror, `-c push.followTags`, a refs/tags/ or
# sdk/go/ ref, a release-shaped name, a tag delete, or a name `git tag` made in the
# same command) in an Eshu-family repo: a maintainer tags a release from their own
# terminal. No CLAUDE_HOOK_ALLOW=1 waiver opens it (hard(), scoped). It cannot see
# a `push.followTags` set in a config file; eshu's own pre-push hook refuses that.

# A pushed ref that names a tag: under refs/tags/, under sdk/go/ (Go module tags
# like sdk/go/factschema/v0.3.0 are permanent in the module proxy), or a ref whose
# last path component is release-shaped. Release shape: v?MAJOR(.MINOR(.PATCH)?)?
# with a `v` or a dot (a bare `123` is an issue branch), then an optional
# `-pre-release` that holds a digit or a dot (`v2-cleanup` is a branch name, `-rc.1`
# and `-beta1` are not) and an optional `+build`. A branch like release/1.2 is refused
# too: an accepted false positive, listed in the README. Other refs/ names are not tags.
function tagref(r,   n, P, i, m, C2, last)
{
	sub(/^\+/, "", r)
	n = split(r, P, ":")
	for (i = 1; i <= n; i++) {
		if (index(P[i], "refs/tags/") == 1 || index(P[i], "sdk/go/") == 1) return 1
		if (index(P[i], "refs/") == 1) continue
		m = split(P[i], C2, "/")
		last = C2[m]
		if (last ~ /^(v[0-9]+(\.[0-9]+(\.[0-9]+)?)?|[0-9]+\.[0-9]+(\.[0-9]+)?)(-[a-z0-9.+-]*[0-9.][a-z0-9.+-]*)?(\+[a-z0-9.-]+)?$/) return 1
	}
	return 0
}

# `git tag NAME` remembers the names; `git push` with a tag flag or a tag ref is refused
# on the spot, and the other pushed refs are matched against the names in tagfinal().
function tagrules(d, k, n,   j, m, w, lw, sc, skipv, ftags)
{
	for (j = k + 1; j <= n && substr(W[d, j], 1, 1) == "-"; j++) {
		# `-c push.followTags[=true]` sends tags with every push (the name is case-insensitive).
		if (W[d, j] == "-c" && j < n && tolower(W[d, j + 1]) ~ /^push\.followtags(=(true|1|yes|on))?$/) ftags = 1
		if (W[d, j] in GITVAL) j++
	}
	sc = (j <= n) ? W[d, j] : ""
	if (ftags && sc == "push") hard(TAGMSG, 1)
	for (m = j + 1; m <= n && (sc == "tag" || sc == "push"); m++) {
		w = W[d, m]
		lw = tolower(w)
		if (skipv) {
			skipv = 0
		} else if (sc == "tag" && index(" -m -F -u --cleanup ", " " w " ")) {
			skipv = 1
		} else if (sc == "push" && index(" -o --push-option --repo --receive-pack --exec ", " " w " ")) {
			skipv = 1
		} else if (lw == "--tags" || lw == "--mirror" || lw ~ /^--follow-tags/) {
			if (sc == "push") hard(TAGMSG, 1)
		} else if (substr(w, 1, 1) == "-") {
			continue
		} else if (sc == "tag") {
			TAGNAME[lw] = 1
		} else if (lw == "tag" || tagref(lw)) {
			hard(TAGMSG, 1)
		} else {
			POPS[++NPOP] = lw
		}
	}
}

# Runs from finalrules(): a pushed name that `git tag` made in the same command.
function tagfinal(   i, n, P, q)
{
	for (i = 1; i <= NPOP; i++) {
		sub(/^\+/, "", POPS[i])
		n = split(POPS[i], P, ":")
		for (q = 1; q <= n; q++) if (P[q] in TAGNAME) hard(TAGMSG, 1)
	}
}
