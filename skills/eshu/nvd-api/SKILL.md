---
name: nvd-api
description: Load before changing or debugging NVD reads in this collector - modified-date windows, paging, pacing and retries, caps, the optional data-feed transport, trusted_deletion, or NVD fact fields.
---

# NVD in this collector

Scope: this is the `eshu` layer of the kit (`eshu-collector-vulnerability-intelligence`). Relative repo paths (`docs/`, `internal/`, `testdata/`, `AGENTS.md`, `manifest.yaml`, `Makefile`) resolve in the consuming repo checkout (see `skills/registry.md`).

Numbers, fields, gotchas, tests: [references/limits-and-tests.md](references/limits-and-tests.md).
`NOT_CHECKED` means unverified; do not turn it into a fact.

## Primer (define once)

- **NVD** is the US National Vulnerability Database: CVE records plus its own
  analysis. We only read it.
- **CVE** is a public ID for one software flaw, like `CVE-2026-0001`. **CPE** is
  a text name for a product and version; NVD uses it to say "this product is
  affected". It names products, not packages. **CVSS** is a 0-10 severity score
  plus a vector; NVD may carry V2, V3.0, V3.1, and V4.0 side by side.
- **vulnStatus** is NVD's own analysis state for a record. We pass it through as
  `status`. The official schema types it as a free string with no enum
  (`https://csrc.nist.gov/schema/nvd/api/2.0/cve_api_json_2.0.schema`). The
  meaning of each value is NOT_CHECKED. Values seen in the live Modified feed on
  2026-11-15 included Awaiting Analysis, Deferred, Analyzed, Modified, Undergoing
  Analysis, Rejected (about 4% of an eight-day window), and Received; treat that as
  an observation, not a list to hard-code.
- **lastModified window**: records NVD changed between two instants
  (`lastModStartDate`, `lastModEndDate`); how we follow NVD over time.
- **Claim**: one unit of work from Eshu core. **Facts** are the typed records we
  return (`docs/reference/facts.md`); the host commits them (`doc.go`).

We emit one `vulnerability.cve` per CVE, one `vulnerability.affected_product` per
CPE match, one `vulnerability.reference` per link, and one
`vulnerability.source_snapshot` per read. What is affected, and how severe, is
decided in core (`docs/concepts/README.md`).

The snapshot's `response_digest` covers the pages the walk kept (a probe reused as walk page 0 is kept and
counted; a discarded probe that was read again, a refetch, or a discarded pass is not counted), the pinned feed
file for a feed-served window, and the pinned year file for a baseline chunk. It is plumbing on the window
observation (`nvdWindowObservation.responses`), not window or cursor logic (`response_digest.go`,
`docs/reference/facts.md`).

## How a read works

1. **Explicit IDs** (`cve_ids`): one `cveIds` request per ID (`nvdRecords`).
   **Window** (`modified_start`, `modified_end`, `results_per_page`): pages from
   `startIndex` until `totalResults`; at most 120 days, page size 1 to 2000,
   checked at setup (`validateNVDTarget`).
2. **Rolling windows**: core mints a scope per window,
   `vuln-intel://nvd/_window/<startMicros>-<endMicros>`. It borrows URL, key name,
   and page size from the one window-mode "anchor" target (`nvd_window_target.go`).
3. **Pacing and caps** per claim: 6 s between request starts per process (same
   with or without a key), 100 requests, 5,000 records, 16 MiB decoded, 8 MiB per
   page, 10,000 facts, 2 MiB of facts.
4. **Optional feed** (`nvd_feed_transport: true`): a rolling window the Modified
   feed provably holds is read from that file (other host, other limits).
   The year feeds that baseline chunks read, and the window tail that older-than-M0 windows read, live on a seed volume that only
   `collector refresh-nvd-seed` writes (a sidecar, one refresher per volume, an
   flock on `.refresh.lock`, one closed-set stderr line per pass; see ADR-0006).
   The same pass writes the day-partitioned window tail under `window-tail/`
   (ADR-0008); a failed tail keeps the previous tail and never fails the year pass.
   The local year-file stream takes the claim context: a deadline is
   `nvd_feed_timeout`, never `nvd_feed_decode`.
   Do not refresh the seed from a claim.
5. **Timestamps**: we send unzoned UTC (`2006-01-02T15:04:05.000`,
   `formatNVDDate`). We parse zoned and unzoned answers and read unzoned as UTC
   (`parseNVDResponseTimestamp`). Facts keep NVD's own strings (`published_at`,
   `modified_at`), trimmed.

## Decisions

Heading is the situation; then rule, reason, and the evidence needed to deviate.
A "captured response" is a real NVD answer saved as a fixture (tests never touch
the live network, per `AGENTS.md`).

### Situation: you want wider, narrower, or smarter windows
- Rule: a configured window stays at or under 120 days. Live width is core's
  choice. The planner here (`planNVDWindow`: 48 h default, 30 day max, 1 h floor)
  and `checkNVDStaticWindow` are called only from tests.
- Reason: they stay equal with core's golden vectors.
- Deviate only with: matching core changes, an updated digest
  (`nvdWindowScopeVectorsDigest`), and `TestNVDWindowScopeSharedGolden` passing.

### Situation: pages are slow, oversize, or malformed
Malformed means missing paging fields, a repeated JSON key, a repeated or changed
CVE, or a `totalResults` that moves.
- Rule: always set `results_per_page`. On an oversize page, halve it down to 50 and
  refetch the same offset; only then narrow the window (`nvdHalvePageSize`). On a
  malformed page, fail the claim closed with no partial facts
  (`checkNVDWindowPage`). Never repair a page or raise the 8 MiB bound.
- Reason: oversize is a transport issue; an untrusted page cannot prove a whole read.
- Deviate only with: before and after numbers on one window, or a captured
  response showing the shape is legitimate, plus a test in `nvd_paging_edge_test.go`.

### Situation: NVD is slow, throttles, or fails
- Rule: keep the 6 s per-process spacing and phase-split NVD HTTP timeouts
  (10 s dial, 10 s TLS handshake, 60 s response header, 30 s post-header body
  read, 0 flat `http.Client.Timeout`, plus a 5 s claim-deadline safety margin
  when more than 5 s remain). A window page gets 3 tries on fast transient or
  429 failures, honoring Retry-After up to 30 s, and at most 2 attempts
  (`nvdMaxPageTimeoutAttempts`) on timeout failures; retries stop early when
  remaining claim deadline is `<= 71 s` after a timeout or `<= 15 s` after a
  non-timeout error. When 5 s or less of the claim deadline remains, the claim
  stops trying further `fallback_urls` endpoint candidates
  (`stopNVDEndpointRetry`) and ends carrying the earlier candidate's failure
  class (retryable for transient failures unless a candidate returned a
  terminal capacity, request-budget, or config error, or every tried candidate
  failed non-retryably). Every try spends the 100-request budget. Terminal means
  capacity, request budget, bad config, and 4xx other than 408 and 429. 429 is
  `rate_limited`. Everything else is retryable (`sourceErrorClass`), and
  timeouts keep the closed `nvd_fetch_failed` class with a closed phase
  `reason` on the failure line (`nvd_dial_timeout`,
  `nvd_tls_handshake_timeout`, `nvd_response_header_timeout`,
  `nvd_body_read_timeout`, `nvd_claim_deadline_margin`, or
  `nvd_request_timeout`).
- Reason: `AGENTS.md`: retries and serialization are not fixes for an unexplained defect.
- Deviate only with: NVD's published limit (NOT_CHECKED) and a measured baseline,
  never "because we have a key" alone.

### Situation: a claim hits a cap
- Rule: explicit-ID and static targets fail terminal with no facts. A rolling window
  narrows its fetch end by density, and on output-budget overflow emits a
  whole-`lastModified`-group prefix. Two outcomes differ, so tell them apart:
  - Deferred tail: the groups after the prefix are not lost. The cursor moves to the
    instant of the first group left out, the next window starts on it and reads it
    whole, and `complete` stays true. One rule covers every case: the first group not
    emitted, whatever kept it out, or the fetched end when every group was emitted.
  - Paged oversize group: a first group over the 2 MiB byte budget, or over the
    10,000-fact cap (that cap bounds one host call, not a group), is emitted
    whole and alone as a `collector-sdk/v1alpha3` paged result, each page cut at
    the byte bound and at 10,000 facts (`nvd_paging.go`, `nvd_paged_group.go`, `result_pager.go`; ADR-0004). The
    snapshot carries `nvd_paged_generation`; a continuation re-reads only that group
    through the transport that served page 0 and compares a digest of its record
    facts (`nvd_generation_changed` retryable, `nvd_cursor_invalid` terminal, one
    fact over a page `nvd_output_budget` terminal). The source cache is bypassed.
    The page is `resultPageBoundFrom(ctx)` (`result_page_bound.go`): the default
    4,128,768 bytes or the instance's `result_page_bound_bytes`, read per claim by
    the pager and by the wide-fact check (`nvdFactsFitPage(facts, bound)`), the one
    figure KEV pages by.
  - Baseline chunks are not groups at all (ADR-0009): a chunk is the longest record
    prefix in `(lastModified ms, canonical CVE ID by byte order)` that fits
    `nvd_baseline_chunk_budget_bytes` (default 16 MiB, range 2 MiB to 24 MiB, clamped
    to 48 result pages). A cut can fall inside one instant, so the scope is
    `.../<start_unix_us>` or `.../<start_unix_us>/<from_cve_id>`, and the verdict
    stamps `nvd_baseline_advance_to_cve_id` for such a cut (and on a complete verdict
    that lands on a four-segment start). The complete line carries
    `nvd_baseline_chunk_{records,facts,budget_bytes,pages}`,
    `nvd_baseline_cut_inside_instant` and `nvd_baseline_year_records_{done,total}`
    (`nvd_baseline_stats.go`); budget is the effective, clamped one. No cap refuses a
    baseline chunk; a lone record over the budget is served alone, paged, and the
    continuation skips the Modified probe via cursor pins. Never compare the ID
    numerically, and never cut by stamp alone (`nvd_baseline_position.go`,
    `nvd_baseline_slice.go`). The 24 MiB ceiling is a measured RSS limit.
  - Shed blocking group: only when a group would need more than 64 pages
    (`nvdMaxPagedGroupPages`, the host's default `MaxResultPages` for one claim),
    that group is skipped for good and the cursor moves past it. A start-stamp
    group is never shed for size short of that ceiling; past it, it is shed like
    any group (ADR-0004 item 2, ADR-0007 item 5). The evidence is `complete: false`
    with `warning_code: nvd_output_budget`; the shed tally goes only to the
    diagnostic line. An operator has to act on it.
  Both transports are half-open on the cursor: the next window starts at the first
  group left out. When the first group alone is over the fact cap, the feed hands
  the claim to the API walk (`group_oversize`), which pages it; over only the
  byte budget, it serves the group paged from the feed. A baseline chunk still
  refuses a group over the fact cap. Nothing emittable
  fails retryable `nvd_window_no_progress` (`nvd_window_split.go`). Fetch-side caps
  (input bytes, records, requests, a probe still oversize at 50 per page) stay
  terminal once narrowing reaches 1 h, except that an input-byte or record cap at the
  floor, and a probe oversize at 50 per page that asked from the widened start, get the
  one widened-start retry below before they end terminal. Never split a group.
- Reason: the cursor can only advance to an instant; a terminal output failure
  would wedge it behind one fat group.
- Deviate only with: `nvd_window_continuity_test.go` and `nvd_window_shed_test.go`
  still green, plus a measurement.

### Situation: you are tempted to promise `trusted_deletion`
- Rule: only when the fetch finished without error, `attestsDeletion` is true
  (the static anchor and CVE-mode targets; never a rolling window or GHSA), and
  the first (primary) endpoint answered. A `fallback_urls` mirror success commits
  its facts, may read complete, and never attests; the snapshot's
  `coverage_descriptor.executed_endpoint` names the mirror and the `complete`
  line carries `fallback_endpoint` and `endpoint_index`. Add no snapshot payload
  key for this (`fallback_attest.go`). A
  cache replay resets it (`resetAttestation`). Shedding a group sets
  `complete: false` with `warning_code: nvd_output_budget`. An explicit-ID request
  that comes back empty never attests. Live NVD answers an unknown `cveIds` value
  with HTTP 200 and `totalResults: 0`, the same bytes as an ID it has not indexed
  yet, so the answer proves nothing about absence. `FetchCVEByID` callers fail the
  whole claim retryable with `ErrNVDCVENotFound`, the host-visible failure class
  `nvd_cve_not_found` (never `nvd_fetch_failed`, which means transport or decode),
  and the failure-line reason `nvd_cve_not_found` plus `nvd_ids_not_found`, the
  count of distinct empty IDs. Every listed ID is probed before the claim fails so
  the count is exact; each distinct ID costs one paced request, within the
  attempt budget. The claim publishes no facts, attests nothing, and a mixed
  batch publishes nothing. The remedy for an ID NVD
  will never hold is to remove it from `cve_ids`. A zero-result window or static
  anchor is a different case: `totalResults` proves the set, so it still commits
  an empty snapshot. NVD retires a record by returning it with `vulnStatus:
  Rejected`, which already passes through. Pinned by `nvd_cve_not_found_test.go`.
- Reason: each rolling window covers a slice of a shared stream, so a later
  complete window would delete facts outside it.
- Deviate only with: an escalation (below).

### Situation: a record is Rejected, or you want to act on `vulnStatus`
- Rule: no. Emit every record with `status` as NVD wrote it. Nothing here filters
  Rejected or any other status, and no test pins a status list.
- Reason: reading a status is impact truth (core's); a drop hides a rejection.
- Deviate only with: a captured response, the vendor's status definitions
  (NOT_CHECKED today), a test, and an owner decision.

### Situation: you compare, format, or store a time
- Rule: unzoned NVD API times are UTC (the feed header's own unzoned time is not;
  the code ignores it). Normalize to UTC milliseconds. The feed slice is half-open
  `[start, end)`. Whether the API window includes both ends is refuted for the
  stored-equals-shown model: a captured probe (`testdata/probes/`) shows a record
  displayed at T returned by `[T, T+1ms]` and not by `[T, T]`. Earlier 1 ms probes
  put each of six records in exactly one adjacent window, but on different sides.
  Both fit NVD storing a finer-than-millisecond `lastModified` and showing it
  rounded, or an exclusive end; the probes cannot tell those apart. So do not reason about a record "exactly at
  the boundary", and do not state an inclusive or exclusive end as settled. The head
  is the first page `timestamp` that parses; the cursor advances to
  `min(plannedEnd, head)` (`decideNVDWindowAdvance`).
- Overlap: a rolling API window asks NVD from one millisecond before its minted
  start (`nvdWindowQueryStart`) and drops every record shown before that start
  (`nvdItemBeforeWindowStart`). A record shown at the boundary but stored just below
  it is then read by the window that starts there, even when a feed window ended
  there. The minted start, the coverage descriptor, the scope, and the verdict keys
  do not change; a static anchor or explicit window is not widened; a window already
  at the 120-day cap keeps its minted start, so the feed-to-API seam stays open for a
  rolling window of exactly 120 days. The shared planner's 30-day maximum cannot
  reach it, and NVD's reaction to 120 days plus 1 ms is NOT_CHECKED. A narrowed walk
  of a 120-day window does widen, because the range check runs against the narrowed
  end.
- Widened-start retry: a feed-served group at `e-1ms` fits the feed's output caps but
  can exceed the API's 5,000-record or 16 MiB input caps, so the next API window,
  widened one millisecond, would fail terminal at the 1 h floor on records it drops
  anyway. When the floor walk fails `ErrNVDCapacity` with a widened start, it
  refetches that floor window once from the minted start (`nvdSplitWindowRecords`).
  The unreserved probe page asks from the widened start too: when it is still over
  the 8 MiB page bound at the 50-per-page floor, the claim re-probes once from the
  minted start and never reads the overlap group, if the 100-request budget has room
  for the re-probe and one following page; otherwise the claim fails terminal with the
  existing probe message. Both triggers share the one
  `startRetried` flag, so a window gets one widened-start retry in all. The retry
  commits `complete: false`, `warning_code: nvd_widened_start_retry`,
  and `nvd_window_retry_reason: widened_start_capacity`, on the prefix-split emit,
  including a window with an unreadable-stamp record. A second capacity failure, including a minted-start
  probe still oversize at the floor, stays terminal. A shed in the same claim keeps
  `nvd_output_budget` as the code; the reason key still names the retry. The retry
  gives up the 1 ms seam guard for that window, which is why it is incomplete and not
  clean. Static and explicit windows, and a window at the 120-day cap, never retry.
- Reason: API-to-API tiling stays gap-free because the server compares the same
  stored value on both sides; a skewed local clock becomes lag, not a gap. A feed
  window followed by an API window was the unproven seam: the feed slices on the
  shown value and the API on the stored one, so a record shown at the end `e` and
  stored below it fell in neither (`nvd_window_submillisecond_seam_test.go` models
  that server; whether NVD really rounds its display is NOT_CHECKED). The overlap is
  safe under rounding up or down, and a re-read is idempotent by stable key (a record
  shown at the window end can be read by two adjacent API claims; the stable key makes
  that harmless). Dropped read-backs still count toward the claim's request and
  5,000-record budget and are not counted on the diagnostic line; the rate is
  bounded by that cap.
- Deviate only with: `nvd_window_boundary_test.go` and `nvd_feed_equivalence_test.go`
  green, plus a boundary probe that shows the stored precision, not only the displayed
  value. The overlap itself is accepted without that probe, because a 1 ms overlap is
  correct whether NVD rounds up, rounds down, or truncates its display; the probe is
  still NOT_CHECKED. Moving or removing the overlap, or relying on one display model,
  needs the probe.

### Situation: choosing or changing feed versus API
- Rule: default off. When on, the selector runs cheapest first: window ends at or
  after the `.meta` time means API; under 150 s of deadline means API; otherwise
  stream the feed once for the oldest and newest `lastModified` (M0, M1) and serve
  it only when `end <= M1` and `start >= M0`, or, when `nvd_seed_dir` is set and
  `start < M0`, from one or two day buckets of the window tail overlaid by the
  Modified feed when `start` is at or after the tail's low bound and `end` is at
  or before the minimum seed horizon over every CVE-id year
  (`nvd_feed_seed_window.go`; a window never opens a year file; a stale year is
  `nvd_feed_year_stale`, a missing, damaged or incomplete tail
  `nvd_feed_seed_unavailable`, a window older than the tail `nvd_feed_before_seed`,
  all run the API; a failed bucket read re-reads the manifest and retries once on
  a new generation, `nvd_feed_seed_retry.go`). A selector failure means "not
  covered", never a failed claim. Once the feed is chosen, the claim stays on it;
  failures are `retryable` `nvd_feed_*`. The exceptions are a first group over
  the caps by itself, and a damaged tail bucket, which run the API walk.
- Reason: one claim must not spend both budgets or flap between sources.
- Deviate only with: `nvd_feed_selector_test.go`, a measured feed read on a
  year-sized file, and an egress check for `nvd.nist.gov`.

### Situation: a blank ID, an odd `lastModified`, or a record with no CPE data
- Rule: a blank CVE ID fails the claim. In a rolling window a record with a
  blank or unparsable `lastModified` takes the window start as its position:
  it joins the start group (with any record stamped exactly at the start),
  sorts by CVE ID there, takes the same prefix split and the same cursor rule
  as every other group, and flags `record_timestamp_unparsable`. The window has
  no all-or-nothing emit. A paged group holding one keeps the minted window on
  its continuation (the cursor's `unord` marker) because a server filters that
  record by a stamp the claim never saw. A start group over the 10,000-fact cap
  pages whole and alone like any group (ADR-0007 item 5); only one past the
  64-page ceiling is shed loud. On the feed, such a record is its own retryable
  class, `nvd_feed_record_unreadable` (not `nvd_feed_decode`, which stays for a
  corrupt file): the probe routes the window to the API, which commits it. A
  baseline chunk has no API walk, so the record is positioned at the year's
  first instant with its own CVE ID, and the chunk whose range holds that
  position commits it (never refused for size, ADR-0009), every chunk of the
  year stamps `nvd_baseline_unreadable_records`, and the record never moves the
  resume position past a record (ADR-0005). Never skip the
  record and never refuse the year: the planner leaves a year only on
  `year_complete`. No configurations means no `affected_product`; the
  `vulnerability.cve` and references still emit.
- Reason: the start position never passes an unreadable record a claim did not
  commit, and we never invent a match or drop a record the API path commits.
- Deviate only with: a captured record plus a test in `nvd_envelope_test.go`.

### Situation: you want a CPE match to become a package or an "affected" verdict
- Rule: do not. Keep one `affected_product` per `(criteria, matchCriteriaId)`, keep
  `vulnerable`, the version bounds, and the `negate` and `operator` flags, and fold
  repeats by `nvdMatchSet`. Stay labelled product evidence.
- Reason: CPE is product-level and often imprecise; core ranks package-native
  evidence above it (`doc.go`, `docs/concepts/README.md`).
- Deviate only with: an owner decision and an updated contract with core.

### Situation: you want to emit another NVD field
- Rule: emit only source truth stated without judgment. Update `manifest.yaml`,
  `docs/reference/facts.md`, and the tests together. Never add a fact kind (core
  owns kinds and grants). Whether the host rejects unknown payload keys is
  NOT_CHECKED; prove it with a test against the host validator first.
- Reason: a wrong fact makes core trust or delete the wrong things.
- Deviate only with: a fixture from a captured record and a passing contract test.

## Source terms and the API key

- Terms row: `internal/vulnsrc/terms.go` holds license `LicenseRef-NVD-API-Terms-of-Use` and
  the attribution "This product uses the NVD API but is not endorsed or certified
  by the NVD." The row must equal the SDK's shared golden
  (`TestSourceTermsTableMatchesSharedGolden`). Terms also bar crediting NVD for
  modified content; live text NOT_CHECKED.
- Key: `api_key_env` names an environment variable. The key travels only in the
  `apiKey` header, never a query parameter; blank sends no header. It never appears
  in a fact, log, metric label, or error. Rolling-window snapshots carry only a
  boolean `nvd_keyed` (`nvd_window_target.go`).

## Stop and escalate when

Stop and get an independent maintainer review, with raw evidence, if a change would:
- weaken completeness: attest a rolling window, mark a shed or partial read
  complete, count a cache replay as fresh, publish partial facts after a failed
  window, or split a `lastModified` group;
- edit `internal/vulnsrc/terms.go` or add a source with terms (SDK golden release first);
- change the coverage descriptor, `NVDEndpointCandidates`, the window scope format,
  or a cursor verdict key (core reads these byte for byte);
- add a fact kind or rename a payload key;
- raise a cap, speed up pacing, or add a retry without before and after numbers;
- move the API key out of the `apiKey` header, or emit it or a response body. Know
  that a keyed target's `fallback_urls` must share the primary endpoint's exact
  scheme, host, and port, or admission and `HTTPProvider.Collect` refuse it with
  `nvd_fallback_key_refused` (`nvd_key_scope.go`); a mirror on another origin takes
  an unkeyed target. Do not loosen that rule, add an allowlist, or follow
  redirects without an independent review;
- turn the feed on by default, or let a selected feed fall back mid-claim.

## Before you change it

1. Read `AGENTS.md` and the matching doc (`docs/reference/configuration.md`,
   `docs/concepts/README.md`, ADR-0001 for the feed).
2. Name the entry point (`HTTPProvider.Collect`, `provider.go`), what runs before
   (admission, `runtime.go`) and after (handler, then host commit), and who reads
   your output (core, through the snapshot keys).
3. Write the failing test first, from a captured response, not from memory.
4. Run the NVD tests in the reference, then the gate in `CONTRIBUTING.md`.
5. Update `docs/reference/`, `docs/concepts/`, and `doc.go` in the same change, and
   mark anything unchecked as NOT_CHECKED.

```sh
go test -race ./internal/vulnsrc/nvd/...
make ci
```
