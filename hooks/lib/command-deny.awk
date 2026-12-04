# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/lib/command-deny.awk - command-word scanner for hooks/command-deny.sh.
#
# Usage: awk -v is_subagent=0|1 -f command-deny.awk   (shell command on stdin)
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
# `sh -c STRING` and `eval STRING` queue STRING for a second scan. Fail-open
# everywhere: anything the scanner cannot classify is allowed.

BEGIN {
	RS = "\001" # whole stdin is one record unless the command holds \001
	n = split("if then else elif do while until time ! { }", T, " ")
	for (i = 1; i <= n; i++) RESERVED[T[i]] = 1
	n = split("sudo doas xargs command exec env nohup nice timeout builtin", T, " ")
	for (i = 1; i <= n; i++) WRAP[T[i]] = 1
	# Wrapper flags that take a separate value word (`xargs -n 1 grep`).
	n = split("sudo:-u sudo:-g sudo:-h sudo:-p sudo:-C sudo:-r sudo:-t sudo:-U doas:-u doas:-C env:-u env:-C env:-S xargs:-n xargs:-I xargs:-P xargs:-L xargs:-s xargs:-d xargs:-E xargs:-a xargs:-J nice:-n timeout:-s timeout:-k", T, " ")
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
}

{
	LOWALL = LOWALL "\n" tolower($0)
	Q[++nq] = $0
}

END {
	while (qi < nq && !denied) {
		qi++
		scan(Q[qi])
	}
	if (denied) print HINT
}

function hit(msg)
{
	# A `CLAUDE_HOOK_ALLOW=1` assignment waives only the segment it prefixes.
	if (!denied && !ALLOWSEG) {
		denied = 1
		HINT = msg
	}
}

function basename(w)
{
	if (substr(w, 1, 1) == "/") sub(/^.*\//, "", w)
	return w
}

function enqueue(str)
{
	if (nq < 12 && !ALLOWSEG) Q[++nq] = str
}

function init_level(kind)
{
	DQ[D] = 0
	KIND[D] = kind
	BUF[D] = ""
	INW[D] = 0
	NW[D] = 0
}

function add(ch)
{
	BUF[D] = BUF[D] ch
	INW[D] = 1
}

function endword()
{
	if (INW[D]) {
		NW[D]++
		W[D, NW[D]] = BUF[D]
		BUF[D] = ""
		INW[D] = 0
	}
}

function endseg()
{
	endword()
	evalseg(D)
	NW[D] = 0
}

# Enter a nested command context. A substitution leaves a marker in the outer
# word so `$(x)grep` is never read as the plain word `grep`.
function push(kind, marker)
{
	if (marker) add("\003")
	D++
	init_level(kind)
}

function pop()
{
	endseg()
	if (D > 1) D--
}

# Consume heredoc bodies registered on the line that just ended.
function skip_heredocs(   k, line, ch)
{
	for (k = 1; k <= npend; k++) {
		while (I <= N) {
			line = ""
			while (I <= N && C[I] != "\n") {
				line = line C[I]
				I++
			}
			I++ # the newline (or one past the end)
			if (PS[k]) sub(/^\t+/, "", line)
			if (line == PD[k]) break
		}
	}
	npend = 0
}

# Read the heredoc delimiter word at I, dropping quotes and backslashes.
function read_delim(   ch, out)
{
	while (I <= N && (C[I] == " " || C[I] == "\t")) I++
	out = ""
	while (I <= N) {
		ch = C[I]
		if (ch == " " || ch == "\t" || ch == "\n" || ch == ";" || ch == "|" || ch == "&" || ch == "(" || ch == ")" || ch == "<" || ch == ">") break
		if (ch == "'") {
			I++
			while (I <= N && C[I] != "'") out = out C[I++]
			I++
		} else if (ch == "\"") {
			I++
			while (I <= N && C[I] != "\"") out = out C[I++]
			I++
		} else if (ch == "\\") {
			I++
			if (I <= N) out = out C[I++]
		} else {
			out = out ch
			I++
		}
	}
	return out
}

# Skip a $(( ... )) arithmetic expansion; return the index after it.
function skip_arith(start,   depth, j)
{
	depth = 0
	for (j = start; j <= N; j++) {
		if (C[j] == "(") depth++
		else if (C[j] == ")") {
			depth--
			if (depth == 0) return j + 1
		}
	}
	return N + 1
}

# True when bash reads the `((` at start as an arithmetic command: the inner
# `(` must close right before the outer one. `((grep x f) | rg y)`, `((a) )`
# and `((echo a) | (grep b))` are nested subshells.
function is_arith_cmd(start,   e)
{
	e = skip_arith(start)
	return e - 2 > start && skip_arith(start + 1) == e - 1
}

function scan(s,   c, nx, d)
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
			endseg()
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
		} else if (c == "(") {
			endseg()
			push("sub", 0)
			I++
		} else if (c == ")") {
			endseg()
			if (D > 1 && KIND[D] != "bt") pop()
			I++
		} else if (c == "|" || c == ";") {
			endseg()
			I++
		} else if (c == "&") {
			if (nx == ">" || (I > 1 && (C[I - 1] == ">" || C[I - 1] == "<"))) {
				endword()
			} else {
				endseg()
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
	ALLOWSEG = 0
	k = 1
	while (k <= n) {
		w = W[d, k]
		if (w ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
			if (w == "CLAUDE_HOOK_ALLOW=1") ALLOWSEG = 1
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
				if ((b ":" f) in WVAL) k++
			}
			if (b == "timeout") k++ # the duration word
			continue
		}
		break
	}
	if (k > n) return
	base = basename(W[d, k])
	if (base == "grep" || base == "egrep" || base == "fgrep") {
		hit("grep is blocked here; use rg (ripgrep) for content search.")
	} else if (base == "find") {
		hit("find is blocked here; use rg --files (or the Glob tool) for file discovery.")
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
