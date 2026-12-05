# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/lib/command-deny-lex.awk - lexer helpers for command-deny.awk: heredoc
# bodies, heredoc delimiters, and $(( )) arithmetic.
#
# Loaded with command-deny.awk (`awk -f command-deny.awk -f command-deny-lex.awk
# ...`); it holds functions only. It reads and moves the scanner's character
# array C, its length N, and its cursor I, and the pending-heredoc tables
# PD/PS/npend.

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
