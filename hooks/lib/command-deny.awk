# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/lib/command-deny.awk - command-word scanner for hooks/command-deny.sh.
#
# Usage: awk -v is_subagent=0|1 -f command-deny.awk -f command-deny-lex.awk
#        -f command-deny-rules.awk -f command-deny-guards.awk
#        (shell command on stdin; the heredoc and arithmetic helpers, the git
#        and gh rules, and the owner-order guards live in the other files)
#
# Prints ONE hint line when the command runs a denied command, else nothing.
# Always exits 0; the caller turns a hint into exit 2.
#
# The scanner walks the command once, character by character, tracking single
# quotes, double quotes, backslashes, comments, heredoc bodies, $(...), (...),
# and backtick substitutions. It splits the command into segments at | & ; and
# newline, and collects each segment's dequoted words. A denied word counts
# only when it is the COMMAND word of a segment: after leading env assignments,
# reserved words (if/then/do/!/{ ...), and wrappers (sudo/xargs/command/exec...)
# with their flags. Words inside quotes, filenames, and arguments never match,
# so `rg find`, `git grep foo`, `echo grep`, and `cat find.txt` pass.
#
# `case WORD in` opens a case: its pattern lists (up to each closing `)`) are
# operand text, not commands, so `case $x in find|grep)` passes; the arm bodies
# after the `)` are scanned as usual, and `esac` closes the case.
#
# `sh -c STRING` and `eval STRING` queue STRING for a second scan. Fail-open
# everywhere: anything the scanner cannot classify is allowed.

BEGIN {
	RS = "\001" # whole stdin is one record unless the command holds \001
	n = split("if then else elif do while until time ! { }", T, " ")
	for (i = 1; i <= n; i++) RESERVED[T[i]] = 1
	n = split("sudo doas xargs command exec env nohup setsid nice timeout builtin", T, " ")
	for (i = 1; i <= n; i++) WRAP[T[i]] = 1
	# Wrapper flags that take a separate value word (`xargs -n 1 grep`).
	n = split("sudo:-u sudo:-g sudo:-h sudo:-p sudo:-C sudo:-r sudo:-t sudo:-U doas:-u doas:-C env:-u env:--unset env:-C env:-S xargs:-n xargs:-I xargs:-P xargs:-L xargs:-s xargs:-d xargs:-E xargs:-a xargs:-J nice:-n timeout:-s timeout:-k", T, " ")
	for (i = 1; i <= n; i++) WVAL[T[i]] = 1
	# git global options that take a separate value word.
	n = split("-C -c --git-dir --work-tree --namespace --super-prefix --config-env", T, " ")
	for (i = 1; i <= n; i++) GITVAL[T[i]] = 1
	n = split("-m -F -C -c -t --message --file --reuse-message --reedit-message", T, " ")
	for (i = 1; i <= n; i++) COMMITVAL[T[i]] = 1
	n = split("sh bash zsh dash ksh", T, " ")
	for (i = 1; i <= n; i++) SHELLS[T[i]] = 1
	denied = 0
	ALLOWSEG = 0
	nq = 0
	qi = 0
	PT = 0 # 1 while the `)` that ends a case pattern list is being handled
	SOFTOFF = 0 # 1 while scanning text that a CLAUDE_HOOK_ALLOW=1 segment queued
	if (in_scope == "") in_scope = 1
}

{
	LOWALL = LOWALL "\n" tolower($0)
	Q[++nq] = $0
}

END {
	while (qi < nq && !denied) {
		qi++
		SOFTOFF = QSOFT[qi]
		scan(Q[qi])
	}
	if (!denied) finalrules()
	if (denied) print HINT
}

function hit(msg)
{
	# A `CLAUDE_HOOK_ALLOW=1` assignment waives only the segment it prefixes (and
	# the text it queues). The soft rules are Eshu-family only.
	if (!denied && !ALLOWSEG && !SOFTOFF && in_scope + 0) {
		denied = 1
		HINT = msg
	}
}

# A guard that no waiver opens (rules in command-deny-guards.awk). The leading
# `!` tells command-deny.sh to leave out the one-off override sentence.
function hard(msg, scoped)
{
	if (!denied && (!scoped || in_scope + 0)) {
		denied = 1
		HINT = "!" msg
	}
}

function basename(w)
{
	if (substr(w, 1, 1) == "/") sub(/^.*\//, "", w)
	return w
}

function enqueue(str)
{
	# Queued even under a waiver: the hard guards must see inside `sh -c`. The
	# waiver follows the text through QSOFT, so soft rules stay waived there.
	if (nq < 12) {
		Q[++nq] = str
		QSOFT[nq] = ALLOWSEG
	}
}

function init_level(kind)
{
	DQ[D] = 0
	KIND[D] = kind
	BUF[D] = ""
	INW[D] = 0
	NW[D] = 0
	CD[D] = 0
	RDT[D] = 0
	GPUSH[D] = 0
	PIPEPUSH[D] = 0 # the and-or list being read holds a push (see on_amp)
	LASTPIPE[D] = 0
}

# True when the innermost open case at level d is reading pattern lists. CD is
# the case nesting depth per level; CST[level, depth] is "P" (pattern list: its
# words are operand text) or "B" (arm body: commands, scanned as usual).
function in_pat(d)
{
	return CD[d] > 0 && CST[d, CD[d]] == "P"
}

# `case WORD in` opens a case (WORD may follow a reserved word like `then`);
# `esac` straight after `in` closes an empty one.
function case_word(   n)
{
	n = NW[D]
	if (W[D, n] == "in" && n >= 3 && W[D, n - 2] == "case" && (n == 3 || (W[D, n - 3] in RESERVED))) {
		CD[D]++
		CST[D, CD[D]] = "P"
	} else if (W[D, n] == "esac" && n >= 2 && W[D, n - 1] == "in" && in_pat(D)) {
		CD[D]--
	}
}

function add(ch)
{
	BUF[D] = BUF[D] ch
	INW[D] = 1
}

function endword()
{
	if (INW[D]) {
		if (RDT[D]) note_redirect(BUF[D])
		RDT[D] = 0
		LASTPIPE[D] = 0
		NW[D]++
		W[D, NW[D]] = BUF[D]
		BUF[D] = ""
		INW[D] = 0
		case_word()
	}
}

function endseg(   bg)
{
	bg = ENDBG
	ENDBG = 0
	endword()
	if (NW[D] == 1 && isclose(W[D, 1]) && PUSHANY) PIPEPUSH[D] = 1 # `{ git push; } | cat &`, `fi | cat &`
	SEGBG = bg # 1 when a lone & ends this segment (see on_amp)
	evalseg(D)
	SEGBG = 0
	if (bg && PIPEPUSH[D]) ROUTEPUSH = 1 # a lone & backgrounds the whole and-or list
	# A redirect to a real file after a cd into owner-orders.
	if (SEGRED && CDORD) hard(FORGE, 0)
	SEGRED = 0
	NW[D] = 0
	RDT[D] = 0
}

# Enter a nested command context. A substitution leaves a marker in the outer
# word so `$(x)grep` is never read as the plain word `grep`.
function push(kind, marker)
{
	if (marker) add("\003")
	D++
	init_level(kind)
}

function pop(   gs)
{
	endseg()
	if (D > 1) {
		LASTG = GPUSH[D] # did the group that just closed hold a push?
		gs = GITSUBL[D]; GITSUBL[D] = 0
		D--
		if (LASTG) PIPEPUSH[D] = 1
		if (gs) add("\004") # `$(git rev-parse --git-dir)`: the word names the git dir
	}
}

function scan(s,   c, nx, d, held)
{
	N = split(s, C, "")
	D = 1
	init_level("top")
	npend = 0
	I = 1
	while (I <= N) {
		c = C[I]
		nx = (I < N) ? C[I + 1] : ""
		if (DQ[D]) {
			if (c == "\\") {
				if (nx == "\"" || nx == "\\" || nx == "$" || nx == "`") add(nx)
				else if (nx != "") add("\\" nx)
				I += 2
			} else if (c == "\"") {
				DQ[D] = 0
				I++
			} else if (c == "$" && nx == "(") {
				if (I + 2 <= N && C[I + 2] == "(") {
					add("\003")
					I = skip_arith(I + 1)
				} else {
					push("cmdsub", 1)
					I += 2
				}
			} else if (c == "`") {
				push("bt", 1)
				I++
			} else {
				add(c)
				I++
			}
			continue
		}
		if (c == " " || c == "\t" || c == "\r") {
			endword()
			I++
		} else if (c == "\n") {
			held = LASTPIPE[D] && NW[D] == 0 && !INW[D] # `a |` or `a &&` at a line end: one list
			endseg()
			if (!held) PIPEPUSH[D] = 0
			I++
			if (npend) skip_heredocs()
		} else if (c == "\\") {
			if (nx == "\n") {
				I += 2
			} else {
				if (nx != "") add(nx)
				I += 2
			}
		} else if (c == "'") {
			INW[D] = 1
			I++
			while (I <= N && C[I] != "'") {
				BUF[D] = BUF[D] C[I]
				I++
			}
			I++
		} else if (c == "\"") {
			DQ[D] = 1
			INW[D] = 1
			I++
		} else if (c == "#" && !INW[D]) {
			while (I <= N && C[I] != "\n") I++
		} else if (c == "$" && nx == "(") {
			if (I + 2 <= N && C[I + 2] == "(") {
				add("\003")
				I = skip_arith(I + 1)
			} else {
				push("cmdsub", 1)
				I += 2
			}
		} else if (c == "`") {
			if (KIND[D] == "bt") {
				pop()
			} else {
				push("bt", 1)
			}
			I++
		} else if (c == "(" && nx == "(" && NW[D] == 0 && !INW[D] && is_arith_cmd(I)) {
			# (( ... )) arithmetic command: opaque. A `((` that does not
			# close with `))` falls through to the nested-subshell push.
			I = skip_arith(I)
		} else if (c == "(" && nx == ")" && ((INW[D] && NW[D] == 0) || (!INW[D] && NW[D] == 1))) {
			# name() { ... } function definition: the name is not a command.
			BUF[D] = ""
			INW[D] = 0
			NW[D] = 0
			I += 2
		} else if (c == "(" && in_pat(D) && (!INW[D] || index("?*+@!", C[I - 1]))) {
			# Inside a case pattern list a leading `(` or an extglob
			# `@(a|b)` belongs to the pattern, not to a subshell.
			if (INW[D]) I = skip_arith(I)
			else I++
		} else if (c == "(") {
			endseg()
			push("sub", 0)
			I++
		} else if (c == ")") {
			if (in_pat(D)) {
				# The `)` that ends a case pattern list: arm body follows.
				PT = 1
				endseg()
				PT = 0
				CST[D, CD[D]] = "B"
			} else {
				endseg()
				if (D > 1 && KIND[D] != "bt") pop()
			}
			I++
		} else if (c == ";" && (nx == ";" || nx == "&")) {
			# `;;`, `;;&`, `;&` end a case arm: the next words are patterns.
			endseg()
			PIPEPUSH[D] = 0 # an arm ends the list
			if (CD[D] > 0 && CST[D, CD[D]] == "B") CST[D, CD[D]] = "P"
			I += 2
			if (nx == ";" && I <= N && C[I] == "&") I++
		} else if (c == "|" || c == ";") {
			endseg()
			# `|`, `||` and `|&` keep the push flag of the list; `;` ends it.
			if (c == "|") LASTPIPE[D] = 1
			else PIPEPUSH[D] = 0
			I++
		} else if (c == "&") {
			if (nx == ">" || (I > 1 && (C[I - 1] == ">" || C[I - 1] == "<"))) {
				endword()
			} else {
				if (nx != "&" && (I == 1 || (C[I - 1] != "&" && C[I - 1] != "|"))) {
					on_amp()
					endseg()
					PIPEPUSH[D] = 0 # a lone & backgrounds the whole and-or list, then ends it
				} else {
					endseg()
					LASTPIPE[D] = 1 # `&&` and `|&` keep the push flag
				}
			}
			I++
		} else if (c == "<" && nx == "<" && I + 2 <= N && C[I + 2] == "<") {
			# <<< here-string: not a heredoc; its word is an ordinary word.
			endword()
			I += 3
		} else if (c == "<" && nx == "<") {
			endword()
			I += 2
			PS[npend + 1] = (I <= N && C[I] == "-") ? 1 : 0
			if (PS[npend + 1]) I++
			PD[++npend] = read_delim()
		} else if (c == "<" || c == ">") {
			endword()
			if (c == ">") RDT[D] = 1 # the next word is a redirect target
			I++
		} else {
			add(c)
			I++
		}
	}
	while (D > 1) pop()
	endseg()
}

function evalseg(d,   k, n, w, b, f, cmd, base, j)
{
	n = NW[d]
	if (n == 0 || denied) return
	if (CD[d] > 0) {
		# Pattern-list words are operand text; `esac` closes the case.
		if (in_pat(d)) {
			if (n == 1 && W[d, 1] == "esac" && !PT) CD[d]--
			return
		}
		if (W[d, 1] == "esac") {
			CD[d]--
			return
		}
	}
	ALLOWSEG = 0
	DETACH = 0
	LASTG = 0
	k = 1
	while (k <= n) {
		w = W[d, k]
		if (w ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
			if (w == "CLAUDE_HOOK_ALLOW=1") ALLOWSEG = 1
			guard_assign(w)
			k++
			continue
		}
		if (w in RESERVED) {
			k++
			continue
		}
		b = basename(w)
		if (b in WRAP) {
			k++
			while (k <= n && substr(W[d, k], 1, 1) == "-") {
				f = W[d, k]
				k++
				# `command -v grep` only looks the name up; it runs nothing.
				if (b == "command" && f ~ /^-[a-zA-Z]*[vV]/) return
				if (b == "env") envflag(f, (k <= n) ? W[d, k] : "")
				if ((b ":" f) in WVAL) k++
			}
			if (b == "timeout") k++ # the duration word
			if (b == "nohup" || b == "setsid") DETACH = 1
			continue
		}
		break
	}
	if (k > n) return
	base = basename(W[d, k])
	guardrules(d, k, n, base)
	if (base == "grep" || base == "egrep" || base == "fgrep") {
		hit("grep is blocked here; use rg (ripgrep) for content search.")
	} else if (base == "find") {
		hit("find is blocked here; use rg --files (or the Glob tool) for file discovery.")
	} else if (base == "sleep") {
		sleeprules(d, k, n)
	} else if (base == "git") {
		gitrules(d, k, n)
	} else if (base == "gh") {
		ghrules(d, k, n)
	} else if (base == "make") {
		if (is_subagent + 0 == 1) {
			for (j = k + 1; j <= n; j++) {
				w = W[d, j]
				if (w == "pre-push" || w == "pre-pr" || w == "pre-pr-full") {
					hit("make " w " is blocked in a subagent session; the main session runs it once, on the push that opens the PR.")
					break
				}
			}
		}
	} else if (base in SHELLS) {
		for (j = k + 1; j < n; j++) {
			if (W[d, j] ~ /^-[a-zA-Z]*c[a-zA-Z]*$/) {
				enqueue(W[d, j + 1])
				break
			}
		}
	} else if (base == "eval") {
		cmd = ""
		for (j = k + 1; j <= n; j++) cmd = cmd " " W[d, j]
		enqueue(cmd)
	}
}

function sleeprules(d, k, n,   j, w, num, unit, total)
{
	total = 0
	for (j = k + 1; j <= n; j++) {
		w = W[d, j]
		if (w == "--") continue
		if (w ~ /^([0-9]+(\.[0-9]*)?|\.[0-9]+)[smhd]?$/) {
			unit = substr(w, length(w), 1)
			if (unit == "s" || unit == "m" || unit == "h" || unit == "d") {
				num = substr(w, 1, length(w) - 1) + 0
				if (unit == "m") num *= 60
				else if (unit == "h") num *= 3600
				else if (unit == "d") num *= 86400
			} else {
				num = w + 0
			}
			total += num
		}
	}
	if (total >= 60) {
		hit("sleep >=60s is blocked here; use reactive wakeup (schedule, watch_pull_request, or NotificationTimeoutSeconds) instead of shell sleep polling.")
	}
}
