#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# hooks/lib/git-author-check.sh - Detect commits about to be pushed that carry
# placeholder or invalid git author/committer identities (such as `r <r@x>`,
# single-label host emails like `ubuntu@ip-10-0-0-1`, or `example.com`), which
# leak bogus `Co-authored-by:` trailers into GitHub squash merges.

# prw_bad_commit_authors <cwd> -- prints tab-separated rows:
#   <short-sha>\t<role>\t<name> <<email>>\t<reason>
# for every unpushed commit whose author or committer looks invalid/placeholder.
prw_bad_commit_authors() { # <cwd>
	local cwd="$1"
	[ -n "${cwd}" ] && [ -d "${cwd}" ] || return 0
	command -v git >/dev/null 2>&1 || return 0
	command -v python3 >/dev/null 2>&1 || return 0
	git -C "${cwd}" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0

	local range=""
	if git -C "${cwd}" rev-parse --verify --quiet '@{u}^{commit}' >/dev/null 2>&1; then
		range='@{u}..HEAD'
	elif git -C "${cwd}" rev-parse --verify --quiet 'origin/HEAD^{commit}' >/dev/null 2>&1; then
		range='origin/HEAD..HEAD'
	elif git -C "${cwd}" rev-parse --verify --quiet 'origin/main^{commit}' >/dev/null 2>&1; then
		range='origin/main..HEAD'
	else
		range='-n 20 HEAD'
	fi

	local log_out=""
	if [ "${range}" = "-n 20 HEAD" ]; then
		log_out="$(git -C "${cwd}" log -n 20 --format='%h%x09%an%x09%ae%x09%cn%x09%ce' HEAD 2>/dev/null || true)"
	else
		log_out="$(git -C "${cwd}" log --format='%h%x09%an%x09%ae%x09%cn%x09%ce' "${range}" 2>/dev/null || true)"
	fi
	[ -n "${log_out}" ] || return 0

	PRW_AUTHOR_LOG="${log_out}" python3 -c '
import os

BAD_DOMAINS = {"localhost", "example.com", "example.org", "example.net"}
BAD_SUFFIXES = (".local", ".internal", ".localdomain", ".lan", ".invalid", ".test", ".example")

def check_id(name, email):
    name = name.strip()
    email = email.strip()
    if len(name) < 2:
        return "placeholder/empty name"
    if "@" not in email:
        return "email missing @"
    local, domain = email.rsplit("@", 1)
    domain_l = domain.lower()
    if not local or "." not in domain_l or domain_l.startswith(".") or domain_l.endswith("."):
        return "email domain has no valid TLD"
    if domain_l in BAD_DOMAINS or any(domain_l.endswith(s) for s in BAD_SUFFIXES):
        return f"placeholder email domain ({domain})"
    return ""

seen = set()
for line in os.environ.get("PRW_AUTHOR_LOG", "").splitlines():
    parts = line.split("\t")
    if len(parts) < 5:
        continue
    sha, an, ae, cn, ce = parts[:5]
    for role, name, email in (("author", an, ae), ("committer", cn, ce)):
        # GitHub web merges use GitHub <noreply@github.com>, which is valid.
        reason = check_id(name, email)
        if reason:
            key = (sha, role, name, email)
            if key not in seen:
                seen.add(key)
                print(f"{sha}\t{role}\t{name} <{email}>\t{reason}")
' 2>/dev/null || true
}
