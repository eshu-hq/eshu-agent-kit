# Primer: OSV and GHSA data in this collector

Full version of the short primer in SKILL.md. Citations are repo paths or vendor doc names.

Vendor docs: OSV schema https://ossf.github.io/osv-schema/, OSV batch API https://google.github.io/osv.dev/post-v1-querybatch/, GitHub advisories https://docs.github.com/en/rest/security-advisories/global-advisories, GitHub about-the-database https://docs.github.com/en/code-security/security-advisories/working-with-global-security-advisories-from-the-github-advisory-database/about-the-github-advisory-database, GitHub rate limits https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api.

**Package advisory vs CVE data.** A CVE or NVD record describes one numbered
flaw, mostly in product terms (NVD CPE strings are product evidence only,
`doc.go`). An OSV or GHSA advisory names a package in a registry plus the
version ranges it affects. That is the precise input for "is this package at
this version affected". The collector only reports it as `reported` facts; core
decides impact (`doc.go`, `AGENTS.md`).

**OSV record** (OSV schema; Go mirror in `types.go`):
- `id`, `aliases` (same flaw, other databases), `upstream` (directed: a distro
  record naming the CVEs it repackages), `related` (distinct but close),
  `withdrawn` (retraction time).
- `affected[]` each hold `package {ecosystem, name, purl}`, `ranges`, and an
  optional explicit `versions` list. An entry may omit `package` (Git-only).
- A range has a type and events: `introduced`, then `fixed` or `last_affected`
  (never both), and an optional `limit`. `introduced: "0"` means "from the
  beginning". Per the schema, `last_affected` is inclusive and `fixed` is
  exclusive, and `fixed` is preferred because `last_affected` can miss versions.
- `severity[]` holds CVSS vector strings by type; `database_specific` and
  `ecosystem_specific` are free-form, owned by the publishing database.

**Range types, and why ranges are the riskiest part.** SEMVER compares by
SemVer rules. ECOSYSTEM strings are opaque and compared by the ecosystem's own
rules (Debian, Maven and PyPI all differ). GIT uses commit hashes and needs the
repository, so a `versions` list is also expected (OSV schema). The collector
copies the type and events as written and does no version comparison; core's
reducer does that per ecosystem (`ghsa_range.go` comment on `checkGHSABoundOrder`,
`doc.go`). A wrongly widened or narrowed range silently makes Eshu report false
positives or miss real exposure, and nothing downstream can detect it.

**OSV query shape here.** `POST /v1/querybatch`, at most 100 queries per call
(`osv_client.go`). A query is a package plus a version, or a purl with the
version embedded, never both (`validateOSVQuery`; same rule in the OSV API
doc). Each result row answers the query at the same index (OSV API doc). Rows
carry only `id` and `modified`, so the collector then calls `GET /v1/vulns/{id}` for
each distinct id (`provider.go` `collectOSV`).

**GHSA here.** `GET /advisories` on api.github.com with `type`, `modified=<start>..<end>`,
`per_page`, `sort=updated`, `direction=asc`, a bearer token, and `Link
rel="next"` paging (`ghsa_client.go`). GitHub's `modified` filter matches
advisories updated or published in the range (GitHub doc). Types (GitHub
about-page): reviewed = GitHub-checked; unreviewed = auto-imported from NVD,
unchecked; malware = malicious packages, no fix version.

**Facts produced.** One `vulnerability.source_snapshot`, then per advisory one
`vulnerability.cve`, one `vulnerability.affected_package` per distinct package,
and one `vulnerability.reference` per distinct URL (`envelope.go`,
`ghsa_envelope.go`, `docs/reference/facts.md`). Affected-package payload:
`ecosystem`, `package_name`, `package_id`, `purl`, `affected_versions`,
`fixed_versions`, `affected_ranges` (`type`, `events`, optional `releases`).

**Source terms** (`internal/vulnsrc/terms.go`): GHSA is `CC-BY-4.0` with a courtesy
attribution linking https://github.com/advisories. OSV is
`LicenseRef-OSV-per-record`: each record carries its source database's license
(Ubuntu and Alpine CC-BY-SA 4.0; Chainguard and Wolfi CC-BY-NC-ND 4.0), so no single SPDX id is true.
