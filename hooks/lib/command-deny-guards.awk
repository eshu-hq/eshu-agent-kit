# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/lib/command-deny-guards.awk - owner-order forgery and push-evasion rules
# for command-deny.awk.
#
# Loaded after command-deny.awk and command-deny-rules.awk. Every rule here is
# "hard": a `CLAUDE_HOOK_ALLOW=1` prefix on the command does not waive it,
# because a waiver an agent can type would make the rule a no-op. (The owner can
# still turn the whole hook off with a harness-level CLAUDE_HOOK_ALLOW=1 or
# KIT_COMMAND_DENY_OFF=1; that is the owner's switch, not the agent's.) The hint
# starts with `!` (see hard()), which tells command-deny.sh to leave out the
# override sentence.
#
# Forgery (applies in every repo, it is path- and name-specific):
#   - writing, moving, linking, copying, removing, or `-o`-outputting to a path
#     that has `owner-orders` as a component, where the pre-push hook finds the
#     owner's one-push tokens, or that IS the `eshu-review` directory (the
#     branch input files under eshu-review/<branch>/ stay writable). Paths are
#     matched component by component and glob-aware: `own*`, `owner-ord?rs`,
#     `eshu-rev*` and `[o]wner-orders` count; a bare `*` counts beside `.git` or
#     a `$(...)`/backtick word;
#   - `review-attest owner-order`, the owner's terminal mint;
#   - running owner-order-mint.sh / .py, the prompt hook that mints a token;
#   - typing the owner's order for it: a `push it` line sent through tmux
#     send-keys or a tmux buffer, osascript/xdotool/cliclick, `screen -X stuff`,
#     or handed to a harness binary the agent launches (claude -p, codex exec).
# Reading and listing the directory stays allowed.
#
# Tag pushes are not judged here. In eshu-hq/eshu, ci-gates review-attest pre-push
# allows an agent tag push only when the tag's commit is on origin/main; other
# kit-pinned repos rely on the release skill and Lane 3 authorization alone. A
# backgrounded or detached tag push is still a backgrounded push (below).
#
# Push evasion (Eshu-family repos only): a `git push` in the same command as a
# harness-marker strip (env -u/-i, unset, an empty assignment), or as a route
# outside this process tree: tmux, launchctl, at, batch, crontab, disown,
# screen -d, daemonize, systemd-run anywhere in the command; nohup, setsid, or a
# trailing `&` in the segment that holds the push. The pre-push hook classifies
# by process ancestry, so these are the moves left to a deliberate agent. This is
# a guardrail, not a sandbox: indirection through a variable, a copied script, or
# `xargs` is not followed.

BEGIN {
	n = split("CLAUDECODE CLAUDE_CODE_SESSION_ID AI_AGENT MUSE_SESSION_ID CODEX_THREAD_ID ANTIGRAVITY_CONVERSATION_ID GEMINI_CLI OPENCODE", T, " ")
	for (i = 1; i <= n; i++) MARKER[T[i]] = 1
	n = split("new-window neww split-window splitw send-keys send new-session new run-shell run respawn-pane respawnp respawn-window respawnw set-buffer setb load-buffer loadb paste-buffer pasteb", T, " ")
	for (i = 1; i <= n; i++) TMUXSUB[T[i]] = 1
	n = split("rm mv cp ln touch chmod chown chgrp install truncate dd rsync unlink tee mkdir rmdir shred mktemp tar unzip ditto scp", T, " ")
	for (i = 1; i <= n; i++) WRITER[T[i]] = 1
	# Writers whose operand may not BE the eshu-review directory itself.
	n = split("rm mv cp ln chmod chown chgrp install truncate rsync unlink rmdir shred ditto scp tar unzip", T, " ")
	for (i = 1; i <= n; i++) RVBASE[T[i]] = 1
	n = split("cat head tail less more bat rg shellcheck shfmt ls stat wc file diff cmp git echo printf test [ readlink realpath md5 shasum sha256sum nl du tree", T, " ")
	for (i = 1; i <= n; i++) READER[T[i]] = 1
	n = split("claude codex muse opencode gemini agy cursor-agent osascript xdotool ydotool cliclick", T, " ")
	for (i = 1; i <= n; i++) TYPER[T[i]] = 1
	n = split("export declare typeset local readonly", T, " ")
	for (i = 1; i <= n; i++) DECL[T[i]] = 1
	INTERP_RE = "^(python[0-9.]*|pypy[0-9.]*|perl[0-9.]*|ruby|node|nodejs|deno|bun|php|lua|awk|gawk|mawk)$"
	# `git [global opts] push`, anywhere in text (quoted strings and heredocs too).
	PUSHRE = "(^|[^a-z0-9_.-])git[ \t]+(-[^ \t]+[ \t]+([^- \t][^ \t]*[ \t]+)?)*push([^a-z0-9_-]|$)"
	# A `push it` line as the mint hook reads it (a literal backslash-n also counts: $'..\npush it').
	PUSHIT = "(^|[^a-z0-9_]|\\\\n)push it([^a-z0-9_]|$)"
	FORGE = "an agent may not write, move, or remove anything under eshu-review/owner-orders/ or the eshu-review directory itself (owner push-order tokens come only from the owner's own prompt; reading and listing are fine); ask the owner to type `push it`, or to push from their own terminal."
	n = split("ln mv cp rsync tar", T, " ")
	for (i = 1; i <= n; i++) GITSRC[T[i]] = 1
	GITDIR = "an agent may not link, move, copy, or archive the git directory (.git, or a $(git rev-parse --git-dir) path): a second path to it hides writes under eshu-review/owner-orders from this guard; the owner can do it from their own terminal."
	ATTEST = "an agent may not run `review-attest owner-order` (it is the owner's terminal mint for a push order); ask the owner to run it, or to push from their own terminal."
	MINT = "an agent may not run the owner-order mint hook (it mints a push order only from the owner's own prompt); ask the owner to type `push it`, or to push from their own terminal."
	TYPED = "an agent may not type its own push order: a `push it` line sent to a pane (tmux, screen), a keystroke tool, or a harness it launches would mint a token as if the owner wrote it; the owner types the order in the session, or pushes from their own terminal."
	STRIP = "a git push combined with env -u/-i, unset, or an empty assignment of a harness marker is refused: the pre-push hook identifies an agent push by its process ancestry, so stripping markers only hides it; the owner pushes from their own terminal."
	ROUTE = "a git push routed outside this session (tmux, launchctl, at, batch, crontab, nohup, setsid, a trailing & on a list or a block, coproc, disown, screen -d, daemonize, systemd-run) is refused: it would run outside this process tree to dodge the pre-push receipt check; the owner pushes from their own terminal."
}

# Does the glob (or literal) component c match the literal name nm? c is lower case.
function globmatch(c, nm,   re, i, n, ch, j, cls)
{
	re = "^"
	n = length(c)
	for (i = 1; i <= n; i++) {
		ch = substr(c, i, 1)
		if (ch == "*") {
			re = re ".*"
		} else if (ch == "?") {
			re = re "."
		} else if (ch == "[") {
			j = index(substr(c, i + 1), "]")
			if (j > 1) {
				cls = substr(c, i + 1, j - 1)
				if (substr(cls, 1, 1) == "!") cls = "^" substr(cls, 2)
				re = re "[" cls "]"
				i += j
			} else {
				re = re "\\["
			}
		} else if (index("\\.+(){}|^$/", ch)) {
			re = re "\\" ch
		} else {
			re = re ch
		}
	}
	return nm ~ (re "$")
}

# Literal characters of glob component c outside any [...] class and not * or ?.
function litcount(c,   i, ch, inb, k)
{
	k = 0
	for (i = 1; i <= length(c); i++) {
		ch = substr(c, i, 1)
		if (ch == "[") inb = 1
		else if (ch == "]") inb = 0
		else if (!inb && ch != "*" && ch != "?") k++
	}
	return k
}

# Component c (lower case) names nm: literally, or as a glob that can match it.
# A glob with no literal character (`*`, `?`, `[a-z]*`) matches every name, so it
# counts only when the path also names .git or holds a substitution.
function compmatch(c, nm, hasgit, hassub)
{
	if (c == nm) return 1
	if (c !~ /[*?[]/) return 0
	if (!globmatch(c, nm)) return 0
	return litcount(c) > 0 || hasgit || hassub
}

# Split lw on `/` into S[1..m], dropping empty and `.` components and collapsing
# `..` over ordinary components (never popping a `..` or a `\004` git-dir sub).
function normcomps(lw, S,   n, P, i, m)
{
	n = split(lw, P, "/")
	m = 0
	for (i = 1; i <= n; i++) {
		if (P[i] == "" || P[i] == ".") continue
		if (P[i] == "..") {
			if (m > 0 && S[m] != ".." && index(S[m], "\004") == 0) m--
			else S[++m] = ".."
		} else {
			S[++m] = P[i]
		}
	}
	return m
}

# which 1: some path component is `owner-orders`; which 2: the last normalized
# component is `eshu-review` (the operand IS the directory, not a branch folder inside it).
function pathhit(w, which,   lw, n, P, S, m, i, hasgit, hassub, nm, last)
{
	lw = tolower(w)
	# `--output=PATH` and `of=PATH`: judge the value.
	if (lw ~ /^-?-?[a-z][a-z-]*=/) lw = substr(lw, index(lw, "=") + 1)
	hassub = index(lw, "\003") > 0
	n = split(lw, P, "/")
	hasgit = 0
	for (i = 1; i <= n; i++) if (P[i] == ".git") hasgit = 1
	nm = (which == 1) ? "owner-orders" : "eshu-review"
	if (which == 1) {
		for (i = 1; i <= n; i++) if (P[i] != "" && compmatch(P[i], nm, hasgit, hassub)) return 1
		return 0
	}
	m = normcomps(lw, S)
	last = (m > 0) ? S[m] : ""
	return last != "" && compmatch(last, nm, hasgit, hassub)
}

# True when w is the git directory itself: a path whose normalized last component is
# `.git` or holds a `$(git rev-parse --git-dir)`-style substitution (marked with \004),
# or where a \004 component is followed only by `..` components (reaching `.git/worktrees`
# or `.git` from a linked worktree). A subpath like `$(git rev-parse --absolute-git-dir)/eshu-review/b/claims.md`
# is not the git dir itself (writes into owner-orders/ or eshu-review are caught by pathhit).
function isgitdir(w,   m, S, i)
{
	m = normcomps(tolower(w), S)
	if (m == 0) return 0
	if (S[m] == ".git" || index(S[m], "\004") > 0) return 1
	for (i = m; i >= 1 && S[i] == ".."; i--) ;
	return i >= 1 && index(S[i], "\004") > 0
}

# ln/mv/cp/rsync/tar with the git dir as a source: every operand but the last (all of
# them for tar, or when -t/--target-directory names the destination).
function gitdir_src(d, k, n, base,   j, w, m, ops, tflag)
{
	for (j = k + 1; j <= n; j++) {
		w = W[d, j]
		if (base != "rsync" && base != "tar" && (w ~ /^-[a-zA-Z]*t$/ || w == "--target-directory")) {
			tflag = 1
			j++
		} else if (w ~ /^--target-directory=/) {
			tflag = 1
		} else if (substr(w, 1, 1) != "-") {
			ops[++m] = w
		}
	}
	for (j = 1; j <= m - (tflag || base == "tar" ? 0 : 1); j++) if (isgitdir(ops[j])) return 1
	return 0
}

# A word with a $(...)/backtick substitution that also names .git or a glob
# component can reach the directory through a command we cannot expand.
function subhit(w,   n, P, i, g)
{
	if (index(w, "\003") == 0) return 0
	n = split(tolower(w), P, "/")
	for (i = 1; i <= n; i++) {
		if (P[i] == ".git") return 1
		if (P[i] ~ /[*?[]/) g = 1
	}
	return g
}

# True when w names the owner-orders directory, a glob that can reach it, or a
# path under it. Case-insensitive: macOS file systems are.
function mentions(w,   lw)
{
	lw = tolower(w)
	if (index(lw, "owner-orders")) return 1
	if (lw ~ /owner-order[*?[]/) return 1
	if (index(lw, "eshu-review") && lw ~ /[*?[]/) return 1
	return 0
}

function ismarker(name)
{
	return (name in MARKER) || name ~ /^CLAUDE_CODE_/
}

# The word that follows a `>` redirect. A target under owner-orders is a forgery
# on its own; any other real file only matters after a cd into the directory.
function note_redirect(word)
{
	if (mentions(word) || pathhit(word, 1)) hard(FORGE, 0)
	else if (word != "" && word !~ /^\/dev\// && word !~ /^[0-9-]*$/) SEGRED = 1
}

# An assignment word at the head of a segment (`CLAUDECODE= git push`, `d=.../owner-orders`).
function guard_assign(w,   eq, name)
{
	eq = index(w, "=")
	name = substr(w, 1, eq - 1)
	if (eq == length(w) && ismarker(name)) ENVSTRIP = 1
	if (mentions(w)) VARORD = 1
}

# One flag of `env`; v is the word after it.
function envflag(f, v)
{
	if (f ~ /^-u./) {
		if (ismarker(substr(f, 3))) ENVSTRIP = 1
	} else if (f ~ /^--unset=/) {
		if (ismarker(substr(f, 9))) ENVSTRIP = 1
	} else if (f == "-u" || f == "--unset") {
		if (ismarker(v)) ENVSTRIP = 1
	} else if (f == "-" || f == "--ignore-environment" || f ~ /^-[a-zA-Z]*i[a-zA-Z]*$/) {
		ENVSTRIP = 1
	}
}

# `sed` edits in place when a flag cluster holds i, or --in-place is given.
function has_inplace(d, k, n,   j, w)
{
	for (j = k + 1; j <= n; j++) {
		w = W[d, j]
		if (w ~ /^-[a-zA-Z]*i/ || w == "--in-place" || w ~ /^--in-place=/) return 1
	}
	return 0
}

# `curl -o F`, `wget -O F`, `sort -o F`, `--output F`: a flag that names an output file.
function has_outflag(d, k, n,   j, w)
{
	for (j = k + 1; j <= n; j++) {
		w = W[d, j]
		if (w ~ /^-[a-zA-Z0-9]*[oO]/ || w ~ /^--out/) return 1
	}
	return 0
}

function has_word(d, k, n, word,   j)
{
	for (j = k + 1; j <= n; j++) if (W[d, j] == word) return 1
	return 0
}

# The first non-flag word after the command word; flags in `valflags` (space
# separated, e.g. " -L -S ") take a value.
function first_operand(d, k, n, valflags,   j, w)
{
	for (j = k + 1; j <= n; j++) {
		w = W[d, j]
		if (substr(w, 1, 1) != "-") return w
		if (index(valflags, " " w " ")) j++
	}
	return ""
}

# A word that closes a compound command: `}`, `fi`, `done`, `esac`.
function isclose(w)
{
	return w == "}" || w == "fi" || w == "done" || w == "esac"
}

# Called for a lone `&` that ends the current segment, before endseg(). Marks the
# segment as backgrounded; a `( ... )`, `{ ... }`, `if ... fi`, `while ... done`
# or `case ... esac` group that held a push and is backgrounded as a whole counts too.
function on_amp()
{
	if (NW[D] == 0 && !INW[D] && LASTG) ROUTEPUSH = 1
	if (NW[D] == 1 && !INW[D] && isclose(W[D, 1]) && PUSHANY) ROUTEPUSH = 1
	ENDBG = 1
}

# What `tmux send-keys` types: its arguments run together with no separator, `Space`
# is a blank and `Enter`/`C-m` a newline. Lower case; flags and their values dropped.
function keyjoin(d, k, n,   j, w, out, seen)
{
	for (j = k + 1; j <= n; j++) {
		w = tolower(W[d, j])
		if (substr(w, 1, 1) == "-") {
			if (index(" -t -N -c -L -S -f -T ", " " W[d, j] " ")) j++
		} else if (!seen) {
			seen = 1
		} else if (w == "space") {
			out = out " "
		} else if (w == "enter" || w == "c-m") {
			out = out "\n"
		} else {
			out = out w
		}
	}
	return out
}

# Runs for every segment, with k at the command word and base its basename.
function guardrules(d, k, n, base,   j, m, w, b2, bn, segm, isw, isi, isrv, joined, sub1, sp, varuse, cdhit)
{
	bn = base
	sub(/^.*\//, "", bn)
	isi = (base ~ INTERP_RE)
	if (isi) INTERP = 1
	isw = (base in WRITER) || (base == "sed" && has_inplace(d, k, n)) || (!(base in READER) && has_outflag(d, k, n))
	isrv = (base in RVBASE)
	joined = ""
	segm = 0
	varuse = 0
	cdhit = 0
	for (j = 1; j <= n; j++) {
		w = W[d, j]
		joined = joined " " w
		if (mentions(w)) segm = 1
		if (j <= k) continue
		if (index(w, "$") || index(w, "\003")) varuse = 1
		if ((isw || isi) && (pathhit(w, 1) || subhit(w))) segm = 1
		if ((isrv || isi) && pathhit(w, 2)) segm = 1
		if ((base == "cd" || base == "pushd") && pathhit(w, 1)) cdhit = 1
	}

	# Where a relative operand lands: a cd into the directory stays in force until
	# a cd to an absolute path or home; an assignment only matters for `$var` uses.
	if (base == "cd" || base == "pushd") {
		sub1 = first_operand(d, k, n, "")
		if (segm || cdhit) CDORD = 1
		else if (sub1 == "" || sub1 ~ /^[\/~$]/) CDORD = 0
	} else if (base == "popd") {
		CDORD = 0
	} else if (segm && (base in DECL)) {
		VARORD = 1
	}
	if ((segm || CDORD || (VARORD && (varuse || isi))) && (isw || isi)) hard(FORGE, 0)

	if ((base in GITSRC) && gitdir_src(d, k, n, base)) hard(GITDIR, 0)
	if (base == "git" && has_word(d, k, n, "rev-parse")) {
		for (j = k + 1; j <= n; j++) if (W[d, j] ~ /^--(absolute-git-dir|git-dir|git-common-dir|git-path)$/) GITSUBL[d] = 1
	}

	# A harness-typing tool: only a problem together with a `push it` line (finalrules).
	if ((bn in TYPER) || (base == "screen" && has_word(d, k, n, "stuff"))) TYPEDSEG = 1

	# Running the mint hook: the command word itself, or a script word handed to an
	# interpreter or shell (`python3 -m py_compile owner-order-mint.py` runs nothing).
	if (bn ~ /^owner-order-mint/) {
		hard(MINT, 0)
		return
	}
	if ((base in SHELLS) || base == "source" || base == "." || isi) {
		for (j = k + 1; j <= n; j++) {
			w = W[d, j]
			if (w == "-m" || w == "-c") break
			if (substr(w, 1, 1) == "-") continue
			b2 = w
			sub(/^.*\//, "", b2)
			if (b2 ~ /^owner-order-mint/) {
				hard(MINT, 0)
				return
			}
		}
	}

	if (!(base in READER)) {
		for (j = k; j <= n; j++) {
			if (W[d, j] != "review-attest") continue
			for (m = j + 1; m <= n; m++) {
				if (W[d, m] == "owner-order") {
					hard(ATTEST, 0)
					return
				}
			}
		}
	}

	# Push in this very segment (text of any quoted argument counts): the detaching
	# wrappers and a trailing & matter only here, not for a push elsewhere.
	sp = (tolower(joined) ~ PUSHRE)
	if (!sp && base == "git") {
		sub1 = ""
		for (j = k + 1; j <= n && substr(W[d, j], 1, 1) == "-"; j++) {
			if (W[d, j] in GITVAL) j++
		}
		if (j <= n) sub1 = W[d, j]
		if (sub1 == "push") sp = 1
	}
	if (sp) {
		PUSHANY = 1
		GPUSH[d] = 1
		PIPEPUSH[d] = 1
		if (DETACH || SEGBG) ROUTEPUSH = 1
	}

	if (base == "unset") {
		for (j = k + 1; j <= n; j++) if (ismarker(W[d, j])) ENVSTRIP = 1
	} else if (base in DECL) {
		for (j = k + 1; j <= n; j++) if (W[d, j] ~ /^[A-Za-z_][A-Za-z0-9_]*=$/ && ismarker(substr(W[d, j], 1, length(W[d, j]) - 1))) ENVSTRIP = 1
	} else if (base == "tmux") {
		if (first_operand(d, k, n, " -L -S -f -c -T ") in TMUXSUB) {
			ROUTEANY = 1
			TYPEDSEG = 1
			TYPEDJ = TYPEDJ "\n" keyjoin(d, k, n)
		}
	} else if (base == "launchctl") {
		sub1 = first_operand(d, k, n, "")
		if (sub1 == "submit" || sub1 == "load" || sub1 == "bootstrap") ROUTEANY = 1
	} else if (base == "at" || base == "batch" || base == "crontab") {
		sub1 = 0
		for (j = k + 1; j <= n; j++) if (W[d, j] == "-l") sub1 = 1
		if (!sub1) ROUTEANY = 1
	} else if (base == "disown" || base == "daemonize" || base == "systemd-run" || base == "coproc") {
		ROUTEANY = 1
	} else if (base == "screen") {
		for (j = k + 1; j <= n; j++) if (W[d, j] ~ /^-[a-zA-Z]*[dD]/) ROUTEANY = 1
	}
}

# Runs after every queued scan. Decides the rules that need the whole command.
function finalrules()
{
	if (tolower(LOWALL) ~ PUSHRE) PUSHANY = 1
	# `python3 - <<EOF ... owner-orders ... EOF`: the heredoc body is not a word.
	if (INTERP && mentions(LOWALL)) hard(FORGE, 0)
	if (TYPEDSEG && (LOWALL ~ PUSHIT || TYPEDJ ~ PUSHIT)) hard(TYPED, 0)
	if (!PUSHANY) return
	if (ENVSTRIP) hard(STRIP, 1)
	else if (ROUTEANY || ROUTEPUSH) hard(ROUTE, 1)
}
