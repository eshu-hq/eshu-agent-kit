# KEV and EPSS: fields, payloads, and pinning tests

All repo paths are relative to the repository root. Vendor details were read on
2026-11-15; re-fetch the source before relying on one.

## KEV row to fact

CISA's schema (cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities_schema.json)
lists top-level `catalogVersion`, `dateReleased` (date-time), `count`, and
`vulnerabilities`. Each row has `cveID`, `vendorProject`, `product`,
`vulnerabilityName`, `dateAdded` (date), `shortDescription`, `requiredAction`,
`dueDate` (date), optional `knownRansomwareCampaignUse` (`Known` or `Unknown`),
`notes`, `cwes`, and a newer optional `forensicTriage` (`Yes` or `No`).
`types.go` (`KEVCatalog`, `KEVVulnerability`) decodes all of these except
`forensicTriage`, which the decoder drops. NOT_CHECKED: whether CISA can repeat a
CVE across rows.

`KEVRecordEnvelope` (`kev_envelope.go`) writes `vulnerability.known_exploited`:

| Payload key | From |
|---|---|
| `source` | constant `cisa_kev` |
| `catalog_version`, `catalog_date_released` | catalog `catalogVersion`, `dateReleased` |
| `cve_id`, `vendor_project`, `product`, `vulnerability_name` | row, trimmed |
| `date_added`, `due_date` | row, trimmed strings |
| `short_description`, `required_action` | row, trimmed |
| `known_ransomware_campaign_use` | row, trimmed (`Known` or `Unknown` per CISA) |
| `notes` | row, run through `sanitizeURL` (credential-stripped) |
| `cwes` | row, `cleanStrings` |
| `correlation_anchors` | `[cve_id]` |
| `collector_instance_id` | claim context |

- Stable key: `StableID(kind, {cve_id, source})`. Source record ID: the CVE ID.
- A blank `cveID` is an error, not a skipped row.

## EPSS row to fact

FIRST's API (api.first.org/epss) takes `cve` (comma separated, 2000 characters
max, commas included) and `date` (`YYYY-MM-DD`, since 2021-04-14), and answers
`status`, `status-code`, `version`, `access`, `total`, `offset`, `limit`,
`data[]`. Each row has `cve`, `epss`, `percentile` (both decimal strings), `date`.
FIRST documents `limit` and `offset` only in passing (first.org/epss/data says
the API is for lookups, with the daily CSV for bulk use).

`EPSSScoreEnvelope` (`epss_envelope.go`) writes `vulnerability.epss_score`:
`source` (`first_epss`), `cve_id`, `probability` (from `epss`), `percentile`,
`score_date`, `correlation_anchors`, `collector_instance_id`.

- Stable key: `StableID(kind, {cve_id, source})` (no `score_date`). Source
  record ID: `<cve_id>#<score_date>`. `freshnessHint` omits `score_date` and
  floors `percentile` to `0.01` via exact bounded decimal arithmetic without
  mutating the emitted payload.
- Blank `cve` or blank `date` is an error. No model version is stored.

## Snapshot payload (both sources)

`newVulnerabilitySourceSnapshotEnvelope` (`source_snapshot.go`) writes
`source`, `query_count`, `result_count`, `response_digest`, `complete`,
`warning_code`, `warning_message`, `license`, `attribution`, and the cache adds
`cache_*` keys on a replay. KEV sets `result_count` only; EPSS sets
`query_count` (requested IDs) and `result_count` (rows). Each sets
`response_digest` to the sha256 of the one body read (`docs/reference/facts.md`).

Warning codes for these sources (`source_completeness.go`):
`kev_count_mismatch`, `kev_response_invalid`, `epss_total_mismatch`,
`epss_response_invalid`. The KEV failure classes are failure classes, not warning
codes. A catalogue over one page is no longer a failure: KEV answers as
`collector-sdk/v1alpha3` pages (`kev_paging.go`). `kev_output_budget` is terminal
only for a single row wider than one page (`resultPageBoundBytes`,
`result_page_bound.go`), which commits no facts. `kev_catalogue_changed` is
retryable: a continuation page re-read a catalogue other than the one page 0
split, so it commits no facts and the next claim restarts at page 0.
`kev_cursor_invalid` is terminal: the cursor was not minted by this collector for
the claim's generation.

On a paged generation, the generation's `observed_at` is pinned to page 0 through
the cursor, but each fact keeps the `observed_at` of the call that read it, so
facts on later pages are seconds newer than the generation. The SDK validator
accepts this and the freshness hint leaves `observed_at` out. Pin the fact
`observed_at` from the cursor if core is ever found to key on it.

## Source terms

`internal/vulnsrc/terms.go`: `cisa_kev` is `CC0-1.0` with the CISA catalog attribution
(basis cited there: the `cisagov/kev-data` LICENSE; the cisa.gov pages read for
this skill state no license, so the vendor side is NOT_CHECKED). `first_epss`
is `NOASSERTION` with the FIRST attribution line (FIRST's FAQ, first.org/epss/faq,
asks for attribution and names no license). The table must equal the shared
golden in `eshu-sdk`.

## What pins what

| Behavior | Test (file) |
|---|---|
| KEV whole-read cases (count equals rows, short, long, no count, no version, `{}`, `null`, count 0) | `TestKEVFetchAttestsOnlyWhenTheDeclaredCountArrived` (`fetch_attestation_test.go`) |
| EPSS whole-read cases (total, offset, status, missing or null data, repeated keys, total 0) | `TestEPSSFetchAttestsOnlyWhenTheReportedTotalArrived` (same file) |
| Malformed 200 bodies never attest | `TestMalformedSuccessBodiesNeverAttest`, `TestRepeatedKeyBodiesNeverAttest` (same file) |
| Repeated keys in KEV rows | `TestNestedRepeatedKeyBodiesNeverAttest` (`nested_repeat_test.go`) |
| Out-of-range number never hides a repeat | `TestOutOfRangeNumberNeverHidesARepeatedKey` (`failclosed_walker_test.go`) |
| Failed fetch and missing attestation fail closed | `TestFailedFetchNeverAttests`, `TestMissingAttestationIsFailClosed` |
| Cache replay withdraws attestation | `TestCachedProviderWithdrawsAttestationWhenItReplaysStoredFacts` |
| `trusted_deletion` and hint set from attestation | `TestHandleSetsHintAndTrustedDeletionFromAttestation` (`freshness_test.go`) |
| Warning code reaches the log line and Partial status | `TestHandleLogsTheWarningCodeOfAnUnprovenFetch`, `TestHandleReportsAnUnprovenFetchAsPartial` |
| Hint is content-only and parity with in-tree golden | `TestFreshnessHintIsStableForUnchangedContent`, `TestFreshnessHintMatchesTheInTreeCollectorGolden` |
| EPSS stable key and freshness hint ignore `score_date` and sub-0.01 percentile drift while preserving raw payload | `TestEPSSFreshnessHintAndStableKeyIgnoreDateAndSubCentDrift` (`freshness_test.go`) |
| KEV fact shape, URL stripping, blank CVE | `TestKEVRecordBuildsKnownExploitedFact`, `TestKEVRecordRequiresCVEID` (`kev_epss_envelope_test.go`) |
| KEV output budget: one row wider than a page fails terminal with no facts, live-sized catalogue attests, headroom under the host default, no cache replay | `kev_output_budget_test.go` |
| Result page bound key `result_page_bound_bytes` (KEV pages by it today): parse range, plain-digit integers only (`1e6` and `1048576.0` refused), never quotes the value, smaller bound pages and reassembles, default unchanged, row wider than the configured bound | `result_page_bound_test.go` |
| KEV paging: catalogue over the page bound splits losslessly, one page stays unpaged, changed catalogue or lost whole-read check refuses retryable, unusable cursor fails terminal, paged manifest and results | `kev_paging_test.go` |
| EPSS fact shape, blank CVE or date | `TestEPSSScoreBuildsScoreFact`, `TestEPSSScoreRequiresCVEIDAndScoreDate` |
| KEV and EPSS clients (bounded GET, 2000-char cap) | `kev_client_test.go`, `epss_client_test.go` |
| End-to-end EPSS collection | `TestHTTPProviderCollectsEPSSScoresAndSnapshot` (`provider_test.go`) |
| Findings-derived EPSS: setup, caps, `_slot` and `_findings` terminal refusals | `findings_epss_test.go`, `findings_epss_slot_test.go` (`TestFindingsCapMatchesChunkCap`, `TestHandleFindingsEPSS*`, `TestParseFindingsEPSSSlotScope*`) |
| Source terms on snapshots | `TestSourceSnapshotFactsCarrySharedSourceTerms`, `TestSourceTermsTableMatchesSharedGolden` (`source_terms_golden_test.go`) |

Gaps: no unit test calls `kevCatalogTruncation` or `epssResultTruncation`
directly; they are covered through the provider tests above. No test pins the
`complete` value of a replayed snapshot.
