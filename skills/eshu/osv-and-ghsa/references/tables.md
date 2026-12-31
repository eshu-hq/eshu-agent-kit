# Tables: limits, ecosystems, warning codes, skip reasons, tests

Every row cites a repo file or a vendor doc. Values were read from the code
named, not measured, unless a row says "docs/ghsa.md measured".

## Limits (read from code)

| Limit | Value | Where |
| --- | --- | --- |
| OSV queries per `querybatch` call | 100 | `osv_client.go` `maxOSVBatchQueries` |
| Derived OSV target queries | 100 | `source_derived.go` `maxDerivedOSVTargetQueries` |
| OSV client default timeout | 30 s | `osv_client.go` |
| OSV server-side paging starts | more than about 1,000 vulns for one query, or 3,000 for a batch; "can vary" | OSV batch API doc (https://google.github.io/osv.dev/post-v1-querybatch/) |
| GHSA window | `modified_end` after start, at most 168 h | `ghsa_config.go` |
| GHSA `api_key_env` name pattern | `^[A-Z][A-Z0-9_]{0,63}$` | `ghsa_config.go` |
| GHSA `results_per_page` | 1 to 100 | `ghsa_config.go` |
| GHSA `max_requests` | 1 to 100, 100 is the hard cap | `ghsa_config.go`, `ghsa_attempt.go` |
| GHSA request spacing | 1500 ms per process, own gate (not shared with NVD) | `ghsa_attempt.go` |
| GHSA page | 8 MiB, 30 s client timeout | `ghsa_client.go` |
| GHSA rate-limit wait cap | 1 hour; secondary-limit 403 with no hint waits 60 s; body probe reads 4 KiB | `ghsa_client.go` |
| GHSA retained input per claim | 16 MiB or 5,000 records, else terminal `ghsa_capacity` | `ghsa_attempt.go` |
| GHSA output per claim | 10,000 facts or 2 MiB, whole advisories only | `ghsa_attempt.go` |
| GHSA per-record bounds | text 32 KiB; 500 distinct reference URLs; refused above 1,000 `vulnerabilities`, 256 `identifiers` or `cwes` | `ghsa_envelope.go` |
| GHSA range text | 1,024 bytes; version token 256 bytes | `ghsa_range.go` |
| GitHub primary limit | 60/h unauthenticated, 5,000/h authenticated | GitHub rate-limit doc (https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api) |
| Measured GHSA sizes | 168 h window 4,089,185 bytes; normal reviewed day 782,033 bytes | `docs/ghsa.md` (not re-measured here) |
| Result cap the collector accepts | 32 MiB result, 1 MiB request | `cmd/collector/main.go`; the host reads at most its `stdout_limit_bytes`, 4 MiB by default (Eshu core `extensionhost/process.go`), and that is the limit that binds |

## Ecosystems

OSV ecosystem to Eshu ecosystem uses the text before the first `:` and
`NormalizeEcosystem` (`identity.go` `osvEcosystemToEshu`, `packageidentity.go`).
The suffix is dropped, so `Packagist:https://...` maps to `composer`.

| OSV or GHSA name | Eshu ecosystem |
| --- | --- |
| npm | `npm` |
| PyPI / `pip` | `pypi` |
| Go / `go` | `gomod` |
| Maven | `maven` |
| NuGet | `nuget` |
| Packagist / `composer` | `composer` |
| RubyGems | `rubygems` |
| crates.io / `rust` | `cargo` |
| SwiftURL / `swift` | `swift` |
| Hex / `erlang` (GHSA only) | `hex` |
| Pub | `pub` |
| Debian, Alpine, Ubuntu | `os` |

GHSA names are lower-case and go through an exact table in `ghsa_ecosystem.go`;
`other`, `actions` and anything unlisted are skipped. GitHub's own list is in
the GitHub advisories doc (rubygems, npm, pip, maven, nuget, composer, go, rust,
erlang, actions, pub, other, swift).

OS release lines (`osv_release.go`): `Debian:12` keeps major (`debian:12`);
`Alpine:v3.18` and `Ubuntu:22.04:LTS` keep major.minor; `Ubuntu:Pro:18.04:LTS`
becomes `ubuntu:pro:18.04`, a distinct tag; `Alpine:edge` or a bare `Debian`
names no line. Vectors: `testdata/os_release_line_vectors.json`.

Query side (`provider.go` `osvQueryEcosystem`) also maps `alma` and `rocky`, but
the identity helper has no `os` alias for AlmaLinux or Rocky Linux; reading
`identity.go`, their response entries would be skipped as
`unsupported_ecosystem`. NOT_CHECKED by running it.

## Warning codes on a snapshot (`source_completeness.go`)

OSV: `osv_next_page_token`, `osv_result_count_mismatch`, `osv_blank_vulnerability_id`,
`osv_response_invalid`. GHSA: `ghsa_request_budget`, `ghsa_rate_limited`,
`ghsa_record_too_large`, `ghsa_output_budget`. CVE List:
`cve_list_record_not_found`. A warning means `complete=false`,
a Partial status, and no `trusted_deletion`.

GHSA failure reasons seen in `ghsa_failure_reason_test.go`: `ghsa_token_required`,
`ghsa_capacity`, `ghsa_unsafe_next_link`, `ghsa_link_malformed`,
`ghsa_window_no_progress`.

## Skip reasons (counted, never failures)

- OSV entry: `no_package`, `blank_ecosystem`, `unsupported_ecosystem`,
  `blank_name`, `invalid_purl`, `normalize_failed`; record level
  `no_usable_affected` (`osv_skip.go`).
- GHSA entry: `blank_ecosystem`, `unsupported_ecosystem`, `blank_name`,
  `normalize_failed`, `malformed_range`, `unsupported_range`,
  `malformed_fixed_version`; record level `no_usable_affected` (`ghsa_skip.go`).
- Kept, not skipped: an OS entry whose release line does not parse stays in the
  fact untagged and is counted separately (`osv_affected_merge.go`).

## GHSA range grammar to OSV events (`ghsa_range.go`)

| GitHub text | Events emitted (type `ECOSYSTEM`) |
| --- | --- |
| `>= a, < b` | introduced a, fixed b |
| `>= a, <= b` | introduced a, last_affected b |
| `< b` | introduced "0", fixed b |
| `= a` | introduced a, last_affected a |
| `> a` | skipped, `unsupported_range` |
| empty | no `affected_ranges` (unknown, not all versions) |

## Test and doc map: what pins what

| Behavior | Test or doc |
| --- | --- |
| Contract, stable keys, redaction (parity) | `parity_test.go` |
| Import boundary to core | `boundary_test.go` |
| OSV attestation (row count, page token, blank id) | `fetch_attestation_test.go`, `failclosed_walker_test.go` |
| OSV merge of repeated package entries | `osv_affected_merge_test.go`, `testdata/osv/README.md` |
| OSV skip and release tags | `osv_skip_test.go`, `osv_real_record_test.go`, `osv_affected_release_test.go` |
| Alpine release queries | `osv_alpine_release_test.go` |
| OSV client request shape | `osv_client_test.go` |
| OSV severity and identity edges (shared goldens) | `osv_severity_golden_test.go`, `osv_identity_edges_golden_test.go` |
| GHSA ranges, ecosystems, merge | `ghsa_range_test.go`, `ghsa_ecosystem_test.go`, `ghsa_affected_test.go` |
| GHSA hostile input and sizes | `ghsa_hostile_test.go`, `ghsa_sized_records_test.go` |
| GHSA paging and `Link` | `ghsa_client_test.go`, `ghsa_link_malformed_test.go` |
| GHSA completeness, budgets, never attests | `ghsa_completeness_test.go`, `ghsa_output_budget_test.go`, `ghsa_provider_test.go` |
| GHSA windows and `covered_through` | `ghsa_window_scope_test.go`, `ghsa_window_covered_test.go`, `ghsa_rolling_mirror_test.go` |
| GHSA pacing | `ghsa_pacing_test.go` |
| Token, `auth_mode`, host token | `ghsa_host_token_test.go`, `ghsa_hostminted_admission_test.go`, `ghsa_config_test.go` |
| Credential canary | `credential_canary_test.go`, `ghsa_credential_canary_test.go` |
| Source terms | `source_terms_golden_test.go` (table must equal the shared SDK golden) |
| Cassette-style replay | `cvelist_cassette_test.go` is the only test with that name, and it is CVE List; OSV and GHSA use recorded files in `testdata/` |
| Docs that pin behavior | `docs/ghsa.md`, `docs/reference/configuration.md`, `docs/reference/facts.md`, `docs/concepts/README.md`, `doc.go` |
