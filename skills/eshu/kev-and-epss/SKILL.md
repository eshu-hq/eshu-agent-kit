---
name: kev-and-epss
description: Load when changing or debugging the CISA KEV or FIRST EPSS reads, the known_exploited or epss_score facts, their completeness checks (trusted_deletion, count and total mismatches), cache replays of them, or any claim about what an exploitation signal means.
---

# KEV and EPSS in this collector

Scope: this is the `eshu` layer of the kit (`eshu-collector-vulnerability-intelligence`). Relative repo paths (`docs/`, `internal/`, `testdata/`, `AGENTS.md`, `manifest.yaml`, `Makefile`) resolve in the consuming repo checkout (see `skills/registry.md`).

Fields, payload keys, and the test map: [references/fields-and-pins.md](references/fields-and-pins.md). Vendor
facts were read on 2026-11-15; re-fetch before relying on a number, because the
counts here change.

## The primer (define each term once)

- **CVE**: a public ID for one software flaw. Both sources key on it.
- **KEV**: CISA's Known Exploited Vulnerabilities catalog, CVEs CISA says are
  exploited in the wild. Entry needs a CVE ID, reliable exploitation evidence,
  and a clear fix (cisa.gov/known-exploited-vulnerabilities). One JSON file; the
  live feed declared `count` 1781 at `catalogVersion` 2026.11.13
  (cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json).
- **EPSS**: FIRST's score for how likely a CVE is to see exploitation activity
  in the next 30 days. Two numbers per CVE: `epss` (probability, 0 to 1) and
  `percentile` (rank among all scored CVEs). Recomputed daily, published around
  13:30 UTC (first.org/epss/faq). FIRST says it does not measure damage or
  severity (same page). The model is retrained from time to time; FIRST lists
  v4 on 2025-03-17 and v5 on 2026-06-15 (first.org/epss/data), and scores shift
  at those boundaries because the method changed, not the flaw.
- **Signal**: evidence that something is true of a CVE in the world. KEV says
  "exploited". EPSS says "likely to be". Neither says "this matters to you".
  Impact is decided in Eshu core, never here (`doc.go`, `AGENTS.md`).
- **Whole read**: an answer proven complete; only it lets Eshu core delete older
  facts (`trusted_deletion`).

## How this repo reads each

Each claim emits one `vulnerability.source_snapshot` plus one fact per row. KEV
fetches the whole catalog file in one GET (`kev_client.go`, paged on the way out
to the host when over `result_page_bound_bytes`). EPSS sends `cve=<comma list>`
and an optional `date`, following `offset` continuations up to `maxEPSSPages`
(20) and `maxEPSSRows` (2,000) (`epss_client.go`). There is no collector-side
pacer or retry for either, a 30 s client timeout, and a 429 returns retryable with the longest `Retry-After`
(`provider.go`, `docs/reference/configuration.md`). Findings-derived EPSS claims (`vuln-intel://first_epss/_slot/<bucket>/<page>`
with `0 <= bucket < 64` and `page >= 0`) carry at most 100 IDs and fail terminal
as `findings_transport` when malformed or disabled (`derived.go`,
`sharded_scope.go`). The reference file has the table and payload keys. The snapshot's
`response_digest` hashes the accepted body (or bodies in offset order for paged
EPSS reads) (`response_digest.go`, `docs/reference/facts.md`).

## Decisions

### 1. When does a read count as whole?
- **Rule**: KEV is whole only if the body repeats no JSON key, `catalogVersion`
  is non-blank, `count` is above 0, and `count` equals the rows received.
  EPSS is whole only if `status` is OK, `total` and `data` each appear once
  (data not null), `offset` is 0, and `total` equals the rows received.
  (`source_completeness.go`.)
- **Why**: an empty `{}`, `null`, or error body decodes to zeros and looks like
  "no records"; attesting that would retract everything in the scope.
- **To deviate**: a captured real source response showing the rule wrongly
  rejects a good answer, plus a red-then-green case in
  `TestKEVFetchAttestsOnlyWhenTheDeclaredCountArrived` or
  `TestEPSSFetchAttestsOnlyWhenTheReportedTotalArrived`.
- **Know the limit**: EPSS "whole" means FIRST's answer was not cut short, not
  that every requested CVE got a score. Rows are never compared to the requested
  IDs, and `total: 0` with no rows passes (a pinned test case).

### 2. Count or total mismatch
- **Rule**: still commit the facts, with `complete: false` and `warning_code`
  `kev_count_mismatch` / `epss_total_mismatch` (`*_response_invalid` for a
  malformed body). The claim reads Partial and `trusted_deletion` stays false
  (`provider.go`, `handler.go`). Do not "repair" the count or add a retry loop to
  make it go away (`AGENTS.md`, "Evidence Rules").
  A KEV row too large for one result page is not this case: it commits nothing
  and fails terminal with class `kev_output_budget` (see Gotchas), because a
  catalogue without that row at or above half the prior one would replace it in
  core.
- **Why**: the host refuses an empty or under-half replacement when deletion is
  not trusted (`docs/concepts/README.md`); a loud warning beats a wrong delete.
- **To deviate**: see the escalation list.

### 3. When is `trusted_deletion` allowed?
- **Rule**: true only when the provider returned no error, the read passed the
  whole-read check, the target allows attestation (every KEV and EPSS target
  does; GHSA and NVD window scopes never do, `attestsDeletion` in
  `nvd_window_target.go`), the endpoint that answered was the first candidate
  (`recordServedEndpoint`, `fallback_attest.go`), and no cache replay withdrew
  it (`fetch_attestation.go`). The attestation starts false.
- **Why**: Eshu core deletes on this flag.
- **Mirrors never attest**: a `fallback_urls` mirror that answers consistently
  still commits its facts and may read `complete: true`, but `trusted_deletion`
  stays false and the `complete` line carries `fallback_endpoint: true` and
  `endpoint_index` (no URL). The count and total checks prove a mirror agrees
  with itself, not that it equals CISA or FIRST, so only the primary may attest
  (`TestFallbackServedResultNeverAttestsTrustedDeletion`).
- **To deviate**: never set it from a new code path, and never let a fallback
  attest. Escalate. This is on the escalation list: core retracts KEV entries it
  does not see, so a mirror that returns a self-consistent but incomplete
  catalog is a deletion risk.

### 4. A replayed or cached copy
- **Rule**: an offline replay and a stale-fallback replay both reset the
  attestation, so `trusted_deletion` is false (`source_cache.go`). A replay keeps
  the original `observed_at` and the original facts, including the original
  `complete` value, and only gains `cache_*` keys. A stale artifact is refused.
- **Why**: a replay proves nothing about today's upstream.
- **To deviate**: keep
  `TestCachedProviderWithdrawsAttestationWhenItReplaysStoredFacts` green, and
  keep `cache_*` keys out of the freshness hint (`freshness.go`).
- **Know the limit**: do not read `complete: true` on a replayed snapshot as
  "fresh and whole"; check `cache_mode` and `trusted_deletion`. This is read
  from `annotateSourceCacheEnvelopes`; no test pins the payload value.

### 5. Date-only versus timestamp fields
- **Rule**: carry every date as the source's trimmed string. KEV `dateAdded`,
  `dueDate` and EPSS `date` are `YYYY-MM-DD` with no zone; KEV `dateReleased` is
  a date-time (cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities_schema.json).
  Do not parse to a timestamp, add midnight UTC, or compute "overdue" here.
- **Why**: a date has no zone, so a timestamp invents precision. The live
  `dateReleased` had four fractional digits against the schema's three.
- **To deviate**: a documented consumer need from core, and tests that pin the
  string form is unchanged for existing facts.

### 6. EPSS changes daily: identity and freshness hint
- **Rule**: the stable key is `(cve_id, source)` without `score_date`, so a
  daily re-read replaces its own key per CVE rather than minting a new key each
  day (`epss_envelope.go`). Keep `probability`, `percentile`, and `score_date`
  on the emitted fact payload as the source's raw strings (for example
  `"0.710000000"` and `"2026-11-26"`), never floats, and keep `source_record_id`
  as `<cve_id>#<score_date>`. In `freshnessHint` (`freshness.go`), omit
  `score_date` and floor `percentile` to two decimals (`0.01`) using exact
  bounded decimal arithmetic so daily score-date ticks and sub-0.01 rank drift
  do not trigger duplicate generations when the score has not meaningfully
  moved.
- **Why**: daily FIRST EPSS refreshes advance `score_date` and shift 9-decimal
  percentiles by ~0.00005 even on unchanged probabilities; hashing raw
  `score_date` and 9-decimal percentiles into the key and hint caused daily
  re-ingestion storms downstream. Keeping raw fields on the payload preserves
  full source fidelity for Eshu core while keeping steady-state hints quiet.
- **To deviate**: any change to the key, hint normalization, or payload shape
  moves hints and identity for stored facts and invalidates the End-to-End
  Integration Suite fixture cassette. Prove with the freshness tests,
  re-record the cassette, and escalate.
- **Know the limit**: the repo records no model version (the response
  `version` field is the API's `1.0`, and it is not copied to the fact).
  `freshnessHint` passes out-of-range or malformed percentile strings through
  unchanged rather than panicking or rounding them.

### 7. KEV identity and catalog releases
- **Rule**: the key is `(cve_id, source)`, with no catalog version, so a re-read
  replaces its own row (`kev_envelope.go`). Each row's payload carries
  `catalog_version` and `catalog_date_released`, so every new release changes
  every row's payload and the claim's hint even when the row did not change.
- **Why**: provenance on each row; the cost is one new generation per release.
- **To deviate**: moving those payload fields changes every KEV hint.
- **Know the limit**: a CVE absent from a later whole catalog read can be
  retracted by core. Whether CISA ever removes entries is NOT_CHECKED.

### 8. What these signals may claim
- **May**: "CISA lists CVE-X as known exploited, added on D, catalog version V,
  required action A, ransomware flag F." "FIRST scored CVE-X at probability P,
  percentile Q, on date D." Confidence is `reported`.
- **May not**: that a customer asset is affected, how severe or urgent it is,
  that being absent from KEV means not exploited, that a low EPSS means safe, or
  that KEV `dueDate` binds Eshu users (CISA applies it to federal civilian
  agencies under BOD 26-04, cisa.gov/known-exploited-vulnerabilities).
- **Why**: impact truth lives in Eshu core (`doc.go`).
- **To deviate**: never from this repo; route it to core.

### 9. EPSS batch size
- **Rule**: at most 100 IDs per claim (enforced for derived findings chunks
  only), and the joined `cve` value under 2000 characters
  (`maxEPSSCVEQueryChars`; FIRST documents the same cap, api.first.org/epss).
  The client sends no `limit` or `offset` and never pages.
- **Why**: the live response shows `limit` 100, so a larger list most likely
  returns `total` above the rows and warns (inferred; NOT_CHECKED live).
- **To deviate**: paging needs a new `offset` completeness rule; escalate. FIRST
  says the API is for lookups and points bulk use at the daily CSV
  (first.org/epss/data).

### 10. A new source field (for example `forensicTriage`)
- **Rule**: the live KEV feed now carries `forensicTriage`; this repo ignores it.
  Add no payload key alone: the kinds belong to Eshu core at schema 1.0.0
  (`docs/reference/facts.md`). Whether the SDK schema accepts a new key is
  NOT_CHECKED; change `manifest.yaml` and the facts doc together.

### 11. Source terms
- **Rule**: KEV is `CC0-1.0`; EPSS is `NOASSERTION` with FIRST's attribution
  line (`internal/vulnsrc/terms.go`). FIRST asks for attribution and names no license
  (first.org/epss/faq). A row change needs the SDK golden and a `go.mod`
  bump first (`TestSourceTermsTableMatchesSharedGolden`).

## Stop and escalate when
- A change would let a read set `trusted_deletion` that today does not, or would
  treat `total: 0` or a missing CVE differently.
- You want EPSS paging, a date range, or the bulk CSV.
- A change touches a stable key, `score_date`, `catalog_version`, or any payload
  key. This moves freshness hints for stored facts.
- A real response contradicts a rule here (new count semantics, new fields).
- You are asked to publish a severity, priority, or "affected" verdict.
- You need to touch `internal/vulnsrc/terms.go` or the shared golden, or KEV growth
  threatens the per-claim size cap (see Gotchas).

## Gotchas
- The EPSS score is a probability that moves every day, and a percentile is a
  rank, not a second probability.
- `docs/reference/configuration.md` gives each NVD, GHSA, and CVE List claim
  10,000 facts and 2 MiB of facts (`nvd_output_budget.go`, `ghsa_attempt.go`,
  `cvelist_collect.go`). KEV has no total budget: it pages over
  `collector-sdk/v1alpha3` (`kev_paging.go`). KEV is one whole-catalogue scope
  with no cursor, so it can neither shed nor split across claims; every call
  re-reads the catalogue and serves one page of at most `resultPageBoundBytes`
  (4 MiB host default `stdout_limit_bytes` minus 64 KiB, `result_page_bound.go`),
  or of the optional instance key `result_page_bound_bytes` (`result_page_bound.go`),
  which is one key for every source that pages, not a KEV-only one.
  The request carries no host limit, so the key is how an operator matches a
  host that changed `stdout_limit_bytes`: set it to that limit minus 65,536.
  Range 262,144 to 33,488,896; out of range or malformed fails setup terminal.
  The deployed host's value was not checked.
  Page 0 pins the generation (observation time, freshness hint,
  `trusted_deletion`) and the declared total in the cursor; every later page
  repeats them, and a continuation whose re-read hint differs, or that cannot
  attest a whole read page 0 attested, returns retryable `kev_catalogue_changed`
  with no facts. Never shed rows to fit, and never let a page carry a different
  release: `trusted_deletion: false` does not make core keep what it did not
  get, because core refuses only an empty or under-half successor. A catalogue
  that fits one page stays an unpaged result. Only one row wider than a whole
  page cannot be paged; it fails terminal with `ErrKEVCapacity` and class
  `kev_output_budget`, which keeps the prior whole generation active in core.
  Measured on 2026-11-15 with the real `KEVRecordEnvelope` over the live
  catalog, 1,781 rows produce about 2.54 MB (2,536,625 bytes) of facts (without
  the snapshot), about 1,424 bytes per row, so the live catalogue is one page.
  The ceiling that now binds is the 8 MiB response cap (`kevMaxResponseBytes`),
  about 8,000 live-shaped rows. Treat a change to the KEV page bound, the cursor
  fields, or what the freshness hint covers as a contract decision and escalate
  it: the host pins the generation across pages.
  Tests: `kev_paging_test.go`, `kev_output_budget_test.go`. KEV (8 MiB), EPSS (1 MiB), and OSV (16 MiB per
  querybatch response, 8 MiB per record) cap their response bodies and fail a
  larger body instead of truncating it; the caps are in `kev_client.go`, `epss_client.go` and `osv_client.go`.
- Embedded URLs in `notes` are credential-stripped by `sanitizeURL`
  (`TestKEVRecordBuildsKnownExploitedFact`).

## Before you change it

1. Read `AGENTS.md`, `docs/concepts/README.md`, and the code path:
   `handler.go` -> `provider.go` -> client -> envelope -> `source_completeness.go`.
2. Write a failing test first. Completeness: `fetch_attestation_test.go`,
   `nested_repeat_test.go`, `failclosed_walker_test.go`.
3. Cover facts (`kev_epss_envelope_test.go`, `provider_test.go`,
   `findings_epss_test.go`), hints (`freshness_test.go`), cache (`cache_test.go`
   and the replay test in decision 4), and terms (`source_terms_golden_test.go`).
4. Update docs in the same change: `docs/reference/facts.md`, `manifest.yaml`,
   `docs/concepts/README.md`, `doc.go`, then run the gate:

```sh
go test -race ./...
make ci
```
