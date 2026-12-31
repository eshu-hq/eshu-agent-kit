---
name: osv-and-ghsa
description: "Load when changing or debugging the OSV or GHSA reads: version-range handling, package identity and ecosystem mapping, OSV paging and completeness, GHSA tokens, auth_mode, windows, pacing, or budgets."
---

# OSV and GHSA reads

Scope: this is the `eshu` layer of the kit (`eshu-collector-vulnerability-intelligence`). Relative repo paths (`docs/`, `internal/`, `testdata/`, `AGENTS.md`, `manifest.yaml`, `Makefile`) resolve in the consuming repo checkout (see `skills/registry.md`).

Plain-language guide for engineers new to vulnerability data. Full primer:
[references/primer.md](references/primer.md). Tables, limits, test map:
[references/tables.md](references/tables.md). Paths are relative to the repo root.

## Primer (short)

- **Package advisory vs CVE data.** A CVE/NVD record describes one numbered flaw,
  mostly in product terms (CPE is product evidence only, `doc.go`). An OSV or
  GHSA advisory names a registry package plus affected version ranges: the
  precise input for "is this package at this version affected". The collector
  reports `reported` facts; core decides impact (`doc.go`, `AGENTS.md`).
- **OSV record** (https://ossf.github.io/osv-schema/): `id`, `aliases`,
  `upstream`, `related`, `withdrawn`; `affected[]` with `package {ecosystem,
  name, purl}`, `ranges` (events `introduced`, then `fixed` or `last_affected`,
  optional `limit`), explicit `versions`; `severity[]`; free-form
  `database_specific`. Go mirror: `types.go`.
- **Ranges are the riskiest part.** SEMVER compares by SemVer; ECOSYSTEM strings
  are opaque and follow each ecosystem's own rules; GIT uses commit hashes and
  needs the repo (OSV schema). This collector copies type and events as written
  and does no version comparison; core's reducer compares per ecosystem
  (`ghsa_range.go`, `doc.go`). A widened or narrowed range silently yields
  false positives or missed exposure.
- **OSV reads here:** `POST /v1/querybatch`, at most 100 queries, one result row
  per query in order, rows hold only `id` and `modified`, then `GET /v1/vulns/{id}`
  per distinct id (`osv_client.go`, `provider.go`; OSV API
  https://google.github.io/osv.dev/post-v1-querybatch/).
- **GHSA reads here:** `GET /advisories` on api.github.com with `type`,
  `modified=<start>..<end>`, `per_page`, `sort=updated`, `direction=asc`, a
  bearer token, `Link rel="next"` paging (`ghsa_client.go`). Types: reviewed
  (GitHub-checked), unreviewed (unchecked NVD import), malware (no fix version)
  (https://docs.github.com/en/rest/security-advisories/global-advisories).
- **Facts:** one `source_snapshot`, then per advisory a `cve`, one
  `affected_package` per distinct package, and `reference` facts
  (`envelope.go`, `ghsa_envelope.go`, `docs/reference/facts.md`).
- **Response digest:** the snapshot's `response_digest` covers the OSV batch answer then each record in sorted ID
  order, and each accepted GHSA page in `Link` order, including pages whose records the output budget later dropped
  (`response_digest.go`, `docs/reference/facts.md`).
- **Terms** (`internal/vulnsrc/terms.go`): GHSA `CC-BY-4.0`; OSV `LicenseRef-OSV-per-record`
  (each record keeps its source database's license, so no single SPDX id is true).

## Decisions (situation, rule, why, proof needed before deviating)

**D1. A range or ecosystem the collector cannot read exactly.**
Rule: skip that entry and count it (typed reason); never guess, never widen.
Why: a wrong range is worse than a missing one because it looks authoritative.
Prove first: a failing case in `ghsa_range_test.go` or `osv_skip_test.go`, plus
a captured real record (`testdata/osv`, `testdata/ghsa`). GHSA rules (`ghsa_range.go`): empty
range string means unknown (no `affected_ranges`), not "all versions"; more than
two constraints, a duplicate or reversed bound, a Unicode digit, or `1.x`
wildcards are malformed; an exclusive lower bound (`> 1.0`) has no OSV event and
is `unsupported_range`; upper-only starts at `"0"`.

**D2. Several `affected[]` entries for one package.**
Rule: merge into one fact; ranges are alternatives, so concatenate, drop exact
repeats, sort by a canonical key (`osv_affected_merge.go`).
Why: the stable key is (advisory, package, source); two facts under it make the
host reject the whole batch. Prove first: `osv_affected_merge_test.go` against
`testdata/osv/GHSA-67hx-6x53-jw92.json`.

**D3. GIT-only, unsupported-ecosystem and OS release entries.**
Rule: an entry with no package (Git-only) or an ecosystem Eshu has no identity
for (for example GitHub Actions) is skipped and counted; if every entry is
skipped the record emits nothing (`envelope.go`, `osv_skip.go`). Debian, Alpine
and Ubuntu entries map to ecosystem `os` and keep a `releases` tag per range
(`osv_release.go`); a release line that will not parse is kept untagged and
counted, never dropped. A package with GIT-typed ranges is passed through as
type `GIT`; how core evaluates it is NOT_CHECKED. Why: skipping is
observable, silent guessing is not. Prove first: `osv_real_record_test.go`,
`osv_affected_release_test.go`, `testdata/os_release_line_vectors.json`.
Alpine: OSV answers the bare `Alpine` ecosystem with nothing; queries must carry
`Alpine:v3.18` style releases (`testdata/osv/README.md`, `osv_alpine_release_test.go`).

**D4. GHSA unreviewed and malware advisories.**
Rule: only `reviewed` and `malware` configs are admitted; `unreviewed` and any
other value fail admission. Records of another type in a page are dropped and
counted (`ghsa_dropped_unreviewed`, `ghsa_dropped_other_type`), never emitted
(`ghsa_config.go`, `ghsa_collect.go`, `ghsa_envelope.go`). Malware is its own
stream (`vuln-intel://ghsa/malware`) and carries no fix version (GitHub about
page). Why: unreviewed data is unchecked NVD copy. Prove first: owner decision
recorded as an ADR in `docs/decisions/`, plus `ghsa_envelope_test.go` and
`ghsa_provider_records_test.go` cases. Malware volume per day: NOT_CHECKED.

**D5. Window size and output budget (GHSA).**
Rule: a window is at most 168h (`ghsaMaxModifiedWindow`); use 24h in practice.
One claim publishes at most 10,000 facts and 2 MiB, whole advisories only, with
`ghsa_output_budget`. Why: `docs/ghsa.md` reports a 168h window at 4,089,185
bytes (cut) and a normal reviewed day at 782,033 bytes (not re-measured).
Prove first: before and after byte counts on the same recorded input
(`ghsa_output_budget_test.go`), and the host's result cap, which is NOT_CHECKED.

**D6. Pacing and rate limits.**
Rule: GHSA requests are at least 1500 ms apart per process, on a gate separate
from NVD (`ghsa_attempt.go`): 2,400/hour against GitHub's 5,000/hour
authenticated primary limit (GitHub rate-limit doc). 429, or 403 with
Retry-After or `x-ratelimit-remaining: 0`, fails retryable; waits cap at one
hour; a 403 whose first 4 KiB says "secondary rate limit" waits 60 s
(`ghsa_client.go`). Other 401/403/404 are terminal. Processes are not
coordinated with each other. Why: never burn the shared token. Prove first:
`ghsa_pacing_test.go` and `ghsa_client_test.go` plus a measurement; `AGENTS.md`
says no cap, pacing or retry change without one. Do not add retries to hide a
failure.

**D7. Token handling and `auth_mode`.**
Rule: the token is `Authorization: Bearer` only, never a query parameter, fact,
log, metric label or error. A static target names `api_key_env` (an uppercase
ASCII env-var name up to 64 chars; exact regex in [references/tables.md](references/tables.md));
unset or blank fails `ghsa_token_required` before any request. With
`auth_mode: "host_minted"` the target names no `api_key_env`; the host injects
`host_github_app_token {token, scope_id}` per claim and the static env value is
ignored (`ghsa_host_token.go`, `ghsa_config.go`). A host-minted claim with no
token fails only as `ghsa_token_required`, never `invalid_config`, so it cannot
poison other scopes. `base_url` must be exactly `https://api.github.com`; no
`feed_url`, no `fallback_urls`; redirects and off-origin `Link` URLs are refused,
because each would carry the token elsewhere. Operators must not set
`host_github_app_token` themselves. Prove first: `ghsa_credential_canary_test.go`,
`ghsa_host_token_test.go`, `ghsa_hostminted_admission_test.go`, `credential_canary_test.go`.

**D8. What proves completeness.**
OSV: attestation (`trusted_deletion`) only if the row count equals the query
count, no row has `next_page_token` remaining after bounded follow-up paging, no
vuln id is blank, and no JSON key repeats (`source_completeness.go`). `QueryBatch`
follows `next_page_token` up to `maxOSVBatchPages` (16) and
`maxOSVBatchVulnerabilities` (50,000), sending only unfinished queries and
following token-only (zero-vuln) continuation pages; if tokens remain at the cap
or repeat, it commits with `complete=false` and
`warning_code` (`osv_next_page_token`,
`osv_result_count_mismatch`, `osv_blank_vulnerability_id`, `osv_response_invalid`).
OSV starts paging past about 1,000 vulns per query or 3,000 per batch (OSV API
doc), so narrow queries instead of raising anything. GHSA: never attested
(`attestsDeletion` in `nvd_window_target.go`), even when `complete=true`;
`complete` feeds readiness only. A cache replay never counts as whole
(`resetAttestation`), and neither does an answer from a `fallback_urls` mirror
(`fallback_attest.go`). Why: core deletes old facts only on a proven whole read.
Prove first: `fetch_attestation_test.go`, `TestGHSAClaimNeverAttestsDeletionOnAnyOutcome`.
Weakening this needs an owner ruling (see Stop and escalate).

**D9. Missing, repeated or reordered pages.**
GHSA follows only a same-origin `/advisories` `rel="next"` link. An unparseable
`Link` entry fails retryable (`ghsa_link_malformed`) with no facts, not an early
finish; a repeated next link fails; a non-array body, repeated JSON key, or more
records than `per_page` is refused; a duplicate advisory id keeps its later copy
(`ghsa_client.go`, `ghsa_collect.go`). `covered_through` is the earlier of window
end and last response `Date`; a stopped walk covers to the newest kept record,
and a prefix not passing the window start fails `ghsa_window_no_progress` with no
facts. Page order is not checked by the code; the "newest records are dropped at
the cut" claim assumes `sort=updated`, `direction=asc` (`ghsa_collect.go`), and
GitHub's ordering guarantee is NOT_CHECKED. OSV rows are matched by position, so a
reordered or short answer cannot be repaired: count mismatch is incomplete.
Prove first: `ghsa_link_malformed_test.go`, `ghsa_window_covered_test.go`.

**D10. Aliases and identity.**
OSV `cve_id` is the first alias starting `CVE-`, else the advisory id; aliases
are cleaned verbatim; `upstream` stays a separate directed key and never feeds
aliases, anchors or `cve_id`; `withdrawn` sets `status: withdrawn` (`envelope.go`).
GHSA `cve_id` is the record's `cve_id` upper-cased, empty if none; aliases are
`identifiers` minus its own GHSA id (`ghsa_envelope.go`). Stable keys include the
source, so a direct GHSA fact and an OSV copy of the same GHSA id never share a
key; core groups them (`docs/ghsa.md`). Package ids go through one shared helper
for both sources (`ghsa_ecosystem.go`). Prove first: `osv_identity_edges_golden_test.go`,
`ghsa_ecosystem_test.go`; a key change re-writes history, so it also needs an owner ruling.

## Gotchas

- GHSA `cve_id` is empty when absent; OSV falls back to the advisory id. Do not unify them.
- GitHub ecosystem names differ from OSV's (`erlang` is Hex, `pip` is `pypi`,
  `rust` is `cargo`); `other` and `actions` are skipped (`ghsa_ecosystem.go`).
- CVSS: v4 first, then v3, by prefix; v2 never promoted; OSV has vector strings
  only while GHSA also captures `cvss_score` and `cvss_metrics` from valid
  `(0, 10]` scores; `MODERATE` becomes `medium` (`osv_severity.go`, `ghsa_envelope.go`).
- GHSA `modified` matches published or updated, so a fixed window decays as
  records are updated again (`docs/ghsa.md`).
- A stored later GHSA window or incomplete snapshot supersedes the earlier one in
  core's active truth (`docs/ghsa.md`); do not add a static `ghsa` production target.
- `osv_delta` is admitted with a known OSV bucket directory and `cursor_path`,
  emitting `vulnerability.changed_name` facts without a `source_snapshot` or
  `trusted_deletion` (`runtime.go`, `osv_delta.go`). A pass is bounded to one
  result page of fact bytes (a single record wider than the page fails terminal
  as `osv_delta_output_budget`), and its cursor additions stay pending under the
  claim's `generation_id` until a new `generation_id` promotes them
  (`osv_delta_cursor.go`). Retryable claim failures re-claim with the same
  `generation_id` and an incremented `fencing_token`, replaying `seen`
  idempotently without losing facts; under the v1alpha1 protocol there is no
  commit-acknowledgment callback, so a terminal rejection of a generation
  followed by a brand-new `generation_id` promotes prior pending pairs
  (operators recover by resetting the cursor file).
- A slot scope (`vuln-intel://osv/<eco>/_slot/<vslot>/<chunk>`, vslot below
  1024) carries no queries: they come only from `Claim.ScopeQueries`
  (`slot_scope.go`, `sharded_scope.go`). Never repair a bad transport by
  dropping entries, and never query an Alpine slot (no release in the id):
  each ends terminal `slot_transport`. A config gap stays `unknown_scope`, as
  for `_batch`. Core's grammar lives in its `vulnsource.ParseDerivedOSVSlotScope`.
- Never fetch or store the GitLab Advisory Database (`doc.go`, `internal/vulnsrc/terms.go`).
- No OSV/GHSA test is named "cassette"; recorded responses live in `testdata/osv`
  and the only GHSA fixture is synthetic (`testdata/ghsa`).

## Before you change it

1. Read `AGENTS.md`, `docs/ghsa.md`, `docs/reference/configuration.md`, `doc.go`.
2. Write the failing test first; keep green parity (`parity_test.go`), hostile
   (`ghsa_hostile_test.go`, `failclosed_walker_test.go`), golden
   (`osv_severity_golden_test.go`, `osv_identity_edges_golden_test.go`,
   `source_terms_golden_test.go`), canary (`credential_canary_test.go`,
   `ghsa_credential_canary_test.go`), `boundary_test.go`; full map in tables.md.
3. Source-behavior claims need a captured real response or vendor doc, not one sample.
4. Update docs in the same PR: `docs/ghsa.md`, `docs/reference/`, `docs/concepts/`,
   `doc.go`, `manifest.yaml` with `docs/reference/facts.md` for fact changes.
5. Goldens change only with a stated reason; never weaken a contract test.
6. Run the repo CI gate and keep `.go` files under 500 lines:

```sh
go test -race ./...
make ci
```

## Stop and escalate when

- A change would let GHSA, or an OSV read with a page token, a row-count
  mismatch or a repeated key, attest `trusted_deletion` or report `complete=true`.
- A token could reach a fact, log, metric label, error, URL or any host other
  than `api.github.com`, or a canary test would need loosening.
- Source terms change: a new source, a new license value, `unreviewed` ingestion,
  or any GitLab content.
- A range would be widened, or an unparseable range kept instead of skipped.
- A stable key, `scope_id` shape, or fact schema changes (core and golden impact).
