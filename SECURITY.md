# Security Policy

This policy covers `eshu-hq/eshu-agent-kit` and aligns with the
[organization security policy](https://github.com/eshu-hq/.github/blob/main/SECURITY.md).

## Supported Versions

Security fixes target the latest release only.

| Version | Supported |
| --- | --- |
| Latest (`v0.3.x`) | Yes |
| Older | No |

## Reporting a Vulnerability

Do not open a public GitHub issue for security problems.

Report privately through GitHub Private Vulnerability Reporting:

- Use this repository's Security tab when private reporting is enabled at
  `https://github.com/eshu-hq/eshu-agent-kit/security/advisories/new`.
- If private reporting is not enabled on this repository, use
  [Private Vulnerability Reporting for `eshu-hq/eshu`](https://github.com/eshu-hq/eshu/security/advisories/new)
  and name `eshu-agent-kit` in the report.

Include the impact, reproduction steps, affected scripts/hooks/skills, harness
version (if relevant), and any suggested mitigation.

## Response SLAs

We track every private vulnerability report against the following target
response times:

| Milestone | Target SLA |
| --- | --- |
| Initial acknowledgement | Within 2 business days |
| Triage and initial severity assessment | Within 5 business days |
| Status updates while remediation is active | At least every 7 business days |

Remediation and coordinated disclosure timelines depend on severity and
complexity:

- **Critical and High severity:** Prioritized for an expedited patch release
  (target within 14-30 calendar days of triage confirmation).
- **Moderate and Low severity:** Scheduled for the next regular release cycle
  (target within 60-90 calendar days of triage confirmation).
- **Coordinated disclosure:** Public advisories are published once a fix is
  released, or after a default 90-calendar-day disclosure window counted from
  initial report receipt (unless the reporter and maintainers mutually agree to
  an extension).

## Scope Notes

`eshu-agent-kit` distributes markdown procedures, JSON manifests, installer
scripts, and local harness hooks. It runs no hosted service and stores no Eshu
data. Reports of particular interest include:

- Installer path-traversal, symlink-escape, or untrusted-code execution risks
  (including `install.sh` and `bin/eshu-agent-kit.mjs`).
- Hook bypasses or unintended command execution in `hooks/` (including
  `command-deny.sh`, `worktree-edit-guard.sh`, `proof-gate.sh`,
  `public-hygiene.sh`, and `owner-order-mint.sh`).
- Release tarball checksum verification bypasses or supply-chain risks in
  release packaging.

## Disclosure Guidelines

- Do not publicly disclose an issue before a fix is released or the default
  90-calendar-day disclosure window (or any mutually agreed extension) expires.
- Avoid testing in ways that could harm users, systems, or data.
- Report in good faith with enough detail to reproduce the issue.
