# NVD limits, fields, and the tests that pin them

Cite by file and symbol, not line number. Every value below was read from the
code named next to it. "Repo claim" means the code or docs assert a fact about
NVD; it was not re-checked against a vendor page (see the NOT_CHECKED list at the
end).

## Numbers per claim (API path)

| Limit | Value | Where |
| --- | --- | --- |
| Endpoint default | `https://services.nvd.nist.gov/rest/json/cves/2.0` | `internal/vulnsrc/nvd/client.go` `defaultNVDBaseURL` |
| Window width | at most 120 days (equal is allowed) | `internal/vulnsrc/nvd/client.go` `nvdMaxModifiedWindow`, `checkNVDModifiedWindow` |
| Page size | explicit, 1 to 2000 | `internal/vulnsrc/nvd/client.go` `nvdMaxResultsPerPage`, `validateNVDTarget` |
| Page size floor when halving | 50 | `nvd_pagination.go` `nvdMinResultsPerPage` |
| Requests per claim | 100 (one request per explicit CVE ID, so at most 100 IDs) | `nvd_pagination.go` `nvdMaxRequestsPerAttempt` |
| Request spacing | 6 s, per process, same with or without a key | `nvd_pacing.go` `nvdRequestSpacing`, `sharedNVDAdmission` |
| One response body | 8 MiB, else an oversize-page error | `internal/vulnsrc/nvd/client.go` `nvdMaxResponseBytes` |
| Decoded input per claim | 16 MiB | `nvd_pagination.go` `nvdMaxRetainedInputBytes` |
| Records per claim | 5,000 | `nvd_pagination.go` `nvdMaxRecordsPerAttempt` |
| Facts per claim | 10,000 (also the facts per page; a group over it pages) | `nvd_output_budget.go` `nvdMaxOutputFacts` |
| Bytes of facts per claim | 2 MiB (marshalled size plus 1 per fact) | `nvd_output_budget.go` `nvdMaxOutputBytes` |
| Cache artifact | 16 MiB | `nvd_cache_capacity.go` |
| HTTP timeouts (phase-split) | 10 s dial, 10 s TLS handshake, 60 s response headers, 30 s post-header body read, `Timeout: 0`, 5 s claim-deadline margin (when > 5 s left); the 60 s response-header and 30 s body-read bounds are unmeasured operational tolerances (chosen from observed >30 s flat-timeout NVD stalls so 2 attempts + 6 s pacing fit comfortably inside the 600 s claim lease), not a live NVD percentile sweep — watch stderr `reason` counts for `nvd_response_header_timeout` and `nvd_body_read_timeout` if tuning is needed | `internal/vulnsrc/nvd/client.go` `defaultNVDHTTPTimeouts`, `nvdClaimDeadlineSafetyMargin` |
| Page refetches | 3 tries per page offset on fast transient/429; 2 tries on timeouts; early stop at `<= 71 s` (timeout) or `<= 15 s` (transient) | `nvd_window_page_retry.go` `nvdMaxPageFetchAttempts`, `nvdMaxPageTimeoutAttempts` |
| Retry-After honored between refetches | capped at 30 s | `nvd_window_page_retry.go` `nvdMaxPageRetryDelay` |
| Redirects | never followed (would escape the request budget) | `internal/vulnsrc/nvd/client.go` `doRequest` |

## Numbers (data-feed path, only with `nvd_feed_transport: true`)

| Limit | Value | Where |
| --- | --- | --- |
| Feed host | `https://nvd.nist.gov/feeds/json/cve/2.0` (not the API host) | `nvd_feed_client.go` `defaultNVDFeedBaseURL` |
| Files | `nvdcve-2.0-modified.meta`, `nvdcve-2.0-modified.json.gz` | `nvd_feed_client.go` |
| `.meta` read | 10 s, 16 KiB | `defaultNVDFeedLimits`, `nvdFeedMetaMaxBytes` |
| One feed read | 120 s total | `defaultNVDFeedLimits` |
| Stall rule | blocked on network 10 s with under 100,000 B/s of compressed data | `defaultNVDFeedLimits`, `nvd_feed_stream.go` |
| Decompressed cap | 1 GiB | `defaultNVDFeedLimits` |
| Minimum claim deadline | 150 s, else the API runs | `defaultNVDFeedLimits` |
| Digest | SHA-256 of the decompressed JSON, never of the `.gz` | `nvd_feed_client.go` `nvdFeedMeta` |

The feed spends none of the API's 100-request budget or 6 s pacing and never
sends the API key (`docs/reference/configuration.md`).

## Planner constants (parity math, not production control)

`nvd_window_planner.go`: default chunk 48 h, max chunk 30 days, floor 1 h,
bootstrap lookback 30 days, clock-skew budget 5 minutes, backlog alert at 0.8 of
the 120-day cap. `planNVDWindow` and `checkNVDStaticWindow` are called only from
tests. In production the coordinator in Eshu core mints windows as
`vuln-intel://nvd/_window/<startMicros>-<endMicros>` (`nvd_window_target.go`);
this repo only parses them. Changing a planner constant changes nothing live
unless the core tree and the shared vectors change together.

## Fact fields (what we emit from an NVD record)

From `nvd_envelope.go`:

- `vulnerability.cve` payload: `cve_id`, `advisory_id`, `status` (vulnStatus,
  trimmed, otherwise untouched), `published_at`, `modified_at` (strings exactly as
  NVD wrote them, trimmed), `source_identifier`, `descriptions`, `cwes`,
  `cvss_score`, `cvss_vector`, `severity_label`, `cvss_metrics`,
  `correlation_anchors`.
- Headline CVSS score/vector/label come from the highest version present, in the
  order V4.0, V3.1, V3.0, V2, using the first entry of that array regardless of its
  `type` (`cvssScoreVectorLabelAndMetrics`). All versions are kept in `cvss_metrics`
  with their `type`. The first entry is usually a CNA (Secondary) score, not NVD's
  own (Primary): in the live Modified feed on 2026-11-15 the first v3.1 entry was
  Secondary far more often than Primary, and the first v4.0 entry was Secondary
  every time. So `cvss_score`, `cvss_vector`, and `severity_label` on
  `vulnerability.cve` are often a CNA's score. Never present them as NVD's verdict;
  read `cvss_metrics` and report each.
- `vulnerability.affected_product`: one per distinct `(criteria, matchCriteriaId)`.
  Carries `vulnerable`, the four `version_*` bounds, and the configuration and
  node `operator` and `negate` flags. Repeats fold by `nvdMatchSet`: an entry that
  affirms wins, then a non-negated one, then the smaller tie key, so the result
  does not depend on array order.
- `vulnerability.reference`: one per sanitized URL. Repeats (and URLs that
  sanitize to the same value) fold into one fact with the union of tags.
- Stable keys include `source: nvd`, so an NVD key never collides with an OSV key.
- Snapshot keys on a rolling window (`nvd_window_target.go`,
  `nvd_feed_selector.go`): `nvd_window_advance_to_unix_us`,
  `nvd_window_head_unix_us`, `nvd_window_should_advance`,
  `nvd_window_time_anomaly_reason`, `nvd_window_pages_refetched`,
  `nvd_window_pages_downsized`, `nvd_keyed`, `nvd_window_split`, `nvd_window_retry_reason`
  (only on a window that retried from its minted start, by probe or by walk), and, with the
  feed on, `nvd_transport`, `nvd_feed_selector`, `nvd_feed_time_unix_us`,
  `nvd_feed_span_start_unix_us`, `nvd_feed_sha256`. Core reads exactly the
  verdict keys; do not rename them.

## Failure classes

- Terminal (`ErrorClassNonRetryable`): capacity, request budget, config errors,
  and any 4xx except 408 and 429 (`source_state.go` `sourceErrorClass`).
- `rate_limited`: 429, carrying the longest Retry-After seen.
- Retryable: everything else, including 5xx and transport errors. Named
  `nvd_http_<status>` or `nvd_fetch_failed` (`observe.go`).
- Feed path: always retryable, own classes `nvd_feed_*` (`nvd_feed_errors.go`).
  The feed check must stay first in `sourceErrorClass`.
- `nvd_window_no_progress`: a window that sheds every group (retryable).
- `nvd_cve_not_found`: an explicit `cveIds` request NVD answered with no record
  (retryable, no facts, no attestation). The failure line adds `nvd_ids_not_found`.

## Which test or doc pins what

| Behavior | Pinned by |
| --- | --- |
| 6 s spacing, cancellation, no burst after delayed timers | `nvd_pacing_test.go` |
| Paging to `totalResults`, bad metadata, no partial facts, request budget | `nvd_paging_test.go`, `nvd_paging_edge_test.go`, `nvd_paging_golden_test.go` |
| Caps are terminal and never replay a cache | `nvd_capacity_test.go` |
| Oversize page halves, then narrows | `nvd_window_capacity_split_test.go`, `nvd_window_page_fallback_test.go` |
| Page refetch, Retry-After cap, no refetch on 4xx | `nvd_window_page_retry_test.go` |
| Edge-failure class names | `nvd_fastfail_test.go` |
| Timeout tolerance, phase splits, max-2 timeout retries, early stop, 5 s margin, observe split | `nvd_timeout_tolerance_test.go`, `nvd_timeout_retry_test.go`, `nvd_timeout_class_test.go` |
| Oversize group paging (T1-T9), continuation integrity, cache bypass | `nvd_paged_window_test.go`, `nvd_paged_continuation_test.go`, `nvd_paged_feed_test.go`, `nvd_paged_baseline_test.go`, `nvd_paged_cache_test.go` |
| Baseline record-atomic chunks, position grammar, budget, continuation, RSS | `nvd_baseline_record_atomic_test.go`, `nvd_baseline_position_test.go`, `nvd_baseline_budget_test.go`, `nvd_baseline_continuation_test.go`, `nvd_baseline_rss_test.go`, `nvd_baseline_corpus_test.go` (env-gated) |
| Shed and no-progress, widened-start retry limits | `nvd_window_shed_test.go`, `nvd_window_split_prefix_test.go` |
| Window tiling across restarts and splits, feed-then-API widened-start retry | `nvd_window_continuity_test.go` |
| Widened-start re-probe when the probe page is oversize at 50 per page | `nvd_window_widened_probe_test.go` |
| Timestamp shapes, UTC, window ends | `nvd_window_boundary_test.go` |
| Feed-to-API seam, one-millisecond start overlap, cap exception | `nvd_window_submillisecond_seam_test.go` |
| Window scope parse and the shared digest | `nvd_window_target_test.go` (`TestNVDWindowScopeSharedGolden`) |
| Rolling window never attests deletion | `nvd_window_target_test.go` (`TestWindowFetchNeverAttestsTrustedDeletion`) |
| Admission: bad window or page size is terminal | `nvd_admission_test.go` |
| Fact shape, stable keys, negate and operator flags | `nvd_envelope_test.go`, `nvd_match_merge_test.go` |
| Coverage descriptor equals core's reader contract | `nvd_coverage_descriptor_drift_test.go` |
| Key goes only in the `apiKey` header; keyed flag only | `nvd_keyed_fact_test.go`, `credential_canary_test.go` |
| No redirects | `nvd_redirect_test.go` |
| Feed coverage rule, caught-up, deadline | `nvd_feed_selector_test.go` |
| Tail-served windows: coverage edge, minimum horizon, stale seed, guard, low bound, deadline floor, overlay, damaged and refreshed buckets | `nvd_window_seed_test.go`, `nvd_window_seed_edge_test.go`, `nvd_window_seed_fault_test.go`, `nvd_window_seed_paged_test.go` |
| Feed stall judged on network wait | `nvd_feed_stall_test.go`, `nvd_feed_stall_e2e_test.go` |
| Feed digest is over decompressed JSON | `nvd_feed_digest_test.go` |
| Feed overflow keeps whole groups | `nvd_feed_overflow_test.go` |
| Feed and API emit the same facts, half-open slice, head is M1 | `nvd_feed_equivalence_test.go` |
| Feed config switch is a strict boolean | `nvd_feed_config_test.go` |
| Source terms row equals the shared golden | `source_terms_golden_test.go` |

Docs: `docs/reference/configuration.md` (limits, credentials),
`docs/reference/facts.md` (fact kinds), `docs/concepts/README.md` (completeness,
feed selection), `docs/guides/README.md` (failure classes and what to do),
`docs/decisions/ADR-0001-nvd-feed-transport.md` (feed choices), `doc.go`
(package contract). `docs/decisions/ADR-0002-package-layout.md` plans a split
into one package per source, so file paths here may move, and some symbols will be
renamed with their package (the plan turns `nvdPacer` into `fetch.Pacer`); check
the decision's status first.

## Gotchas

- `planNVDWindow` and `checkNVDStaticWindow` are called only from tests. A
  configured target is checked by `validateNVDTarget` (120 days, page size), which
  does not apply the "end at most now plus 5 minutes" rule.
- Explicit-ID lookups never retry. Window pages get up to 3 tries on fast transient/429 failures and up to 2 attempts on timeouts (stopping early at `<= 71 s` / `<= 15 s` remaining).
- The 6 s spacing is per process, so concurrent claims in one process share it.
- The feed slice is half-open `[start, end)`. Whether the API window includes both
  ends is NOT_CHECKED (see the time situation in `SKILL.md`).
- A rolling API window sends `lastModStartDate` one millisecond before its minted
  start and drops records shown before the minted start (`nvd_window_overlap.go`).
  A test that asserts the wire start of a rolling window must expect that value.
- The feed host (`nvd.nist.gov`) is not the API host (`services.nvd.nist.gov`);
  an allowlist for one does not cover the other. With the feed on and the host
  blocked, each rolling claim waits up to 10 s, then runs the API.
- The `.meta` digest covers the decompressed JSON, not the `.gz` file.
- Feed-served facts name the feed file as their source; the coverage descriptor
  still names the API endpoint, because readiness matching compares it with core's.
- Rolling windows can still end terminal: fetch-side caps hit after narrowing
  reaches 1 h and the one widened-start retry also fails, a probe still oversize at 50 per page after its one minted-start re-probe (or with no widened start to give up, or too little of the 100-request budget left for the re-probe and one page), an exhausted 100-request
  budget, and a start group (an unparsable `lastModified` joins it) that would need
  more than 64 pages (`nvdMaxPagedGroupPages`), which is shed loud and drains. A start
  group over only the 10,000-fact cap pages whole.
- vulnStatus is a plain string; do not hard-code a list of values.
- Splitting the root package (ADR-0002) will move files and rename some symbols.

## NOT_CHECKED

These could not be read from an official NVD page. The `nvd.nist.gov` developer
pages rendered only a title to the fetch tool, and web archive copies were
blocked.

- NVD's published request limits with and without an API key, and its advice on
  sleeping between requests. The repo uses a flat 6 s; the reason it gives is
  fixed spacing, not a vendor number.
- The meaning of each `vulnStatus` value. The only vendor source read
  (`https://csrc.nist.gov/schema/nvd/api/2.0/cve_api_json_2.0.schema`) types
  `vulnStatus` as a plain string with no enumerated values.
- The live NVD terms-of-use text. `internal/vulnsrc/terms.go` records that it was confirmed
  against an archived copy dated 2026-01-01; this skill did not re-read it.
- Whether NVD rounds or truncates the millisecond it shows for a finer stored
  `lastModified`. No probe isolates stored precision; the overlap holds either way,
  and `nvd_window_submillisecond_seam_test.go` assumes rounding up. The captured
  probes in `testdata/probes/` (see its README, pinned by
  `nvd_window_probe_fixture_test.go`) refute "stored equals shown, with inclusive ends" but
  cannot separate sub-millisecond storage from an exclusive end.
- That the Modified feed covers about eight days (stated in
  `docs/concepts/README.md`; the code measures the span itself as M0 to M1).
- Whether NVD treats a lastMod range as inclusive at both ends. The captured
  probe says not for a record stored at its shown millisecond: `[T, T]` returned
  nothing for a record shown at T (`testdata/probes/`). The
  `nvd_window_boundary_test.go` comment that states inclusive ends is therefore
  unproven. The earlier six-record probes fit a stored sub-millisecond
  `lastModified` shown rounded, or an exclusive end. The feed-then-API seam is
  unproven live; the overlap closes it under every model.
- Whether payload fields are validated against the SDK `factschema` package.
  Treat any new or renamed payload field as unproven until a test against the
  host validator says otherwise.
