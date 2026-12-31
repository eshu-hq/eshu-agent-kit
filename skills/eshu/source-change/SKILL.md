---
name: source-change
description: Load when adding a vulnerability source, adding or changing a fact kind or payload field, or changing how an existing source is read (paging, caps, pacing, deadlines, completeness, result class).
---

# Source change playbook

Scope: this is the `eshu` layer of the kit (`eshu-collector-vulnerability-intelligence`). Relative repo paths (`docs/`, `internal/`, `testdata/`, `AGENTS.md`, `manifest.yaml`, `Makefile`) resolve in the consuming repo checkout (see `skills/registry.md`).

A source change touches far more than the file that does the reading. This is the list of places, in order, with what
proves each. Read `AGENTS.md` first, then the doc that matches the change. The claim path is traced in
[references/flow.md](references/flow.md). CVE List (`cvelist_client.go`, `cvelist_collect.go`) is the template for a plain HTTP source: pacer
with an admit seam, response cap, request budget, and output budget. KEV (`collectKEV` in `provider.go`) is the
shortest source and the tracing spine; it has no pacer, pages a catalogue over one result page across `collector-sdk/v1alpha3` calls (`kev_paging.go`; `kev_output_budget.go` fails terminal only for one row wider than a page), and caps its response body at 8 MiB (`kevMaxResponseBytes`). GHSA (`ghsa_*.go`,
`docs/ghsa.md`) adds a credential, windows, and a request ceiling. The tree is flat today; `docs/decisions/ADR-0002-package-layout.md` plans a split by source, so check
its status before choosing where files go.

Classify first. New source: all steps. New fact kind: 6, 7, 8, 12, 13. New field on an existing kind: 6, 12, 13. Change
to how a source is read: 3, 4, 10, 11, 12, 13, plus 5 when it has a credential. Step 14 always applies. Use focused tests
while working and run `make ci` once before pushing.

## Ordered checklist

1. **Source name and registration** (new source). Add the `Source` const in `runtime.go` and its `<x>SourceName`
   string. Add it to the source switch in `validateTargetRolling` (`runtime.go`), to `collectSingle`,
   `defaultEndpointForSource`, and `targetWithEndpoint` (`provider.go`), and to `ClaimSourceLabelSet`
   (`internal/telemetry/telemetry.go`). A credentialed source sends its token to one origin only: see the GHSA branch of
   `sourceEndpointCandidates`. Proof: `TestClaimSourceLabelsAreBounded` (hard-codes the allowed set; update it),
   `TestGHSASourceIsInClaimSourceLabelSet` as the per-source pattern, and the unsupported-source branch in
   `TestCoverage90CollectKEV`. Operator doc: the `source` label list in `docs/guides/README.md`.
2. **Target schema and validation.** Add fields to `TargetConfig` (`runtime.go`) and their keys to `parseTarget`
   (`config.go`). Write a `validate<X>Target` and call it from `validateTargetRolling`, as `validateGHSATarget`
   (`ghsa_config.go`), `validateNVDTarget`, and `validateCVEListTarget` do. A target rejected at setup
   (`ParseSettings`, `NewCollector`) ends the claim terminal `invalid_config`; an input only known at fetch time (a
   missing token, missing `cve_ids`) is wrapped with `invalidTargetConfigError` and ends `non_retryable`. Either way
   the message names the key, never the value. A field that
   changes what is read or whether the snapshot is whole belongs in `sourceCacheTargetDescriptor`
   (`source_cache_target.go`); GHSA's `advisory_type` and `max_requests` are there. Derived targets exist only for
   `osv` and `first_epss` (`normalizeDerivedTargetConfig`). Proof: `TestParseSettingsRejects`,
   `TestValidateCVEListTarget`, `TestHandleInvalidConfigIsTerminal`, `TestHandleUnknownScopeIsRetryable`,
   `TestGHSACacheDescriptorKeysAdvisoryTypeAndBudget`.
3. **Client with pacing, caps, deadlines.** One file per source. Build the client on `defaultSourceHTTPClient` (30 s
   default in KEV, EPSS, GHSA, CVE List), cap the response body (`ghsaMaxResponseBytes`, `cveListMaxResponseBytes`,
   `nvdMaxResponseBytes`), and return errors through `sourceHTTPStatusError`, `sourceHTTPTransportError`,
   `sourceHTTPDecodeError` (`http_errors.go`) so Retry-After survives. Pace through one process-wide pacer with an
   injectable admit func on `HTTPProvider` (`nvdAdmission`, `ghsaAdmission`, `cveListAdmission`); a credentialed
   source's base-URL test seam stays unexported and a non-default origin is refused without it (`ghsaBaseURL`,
   `TestGHSAProviderRefusesNonDefaultBaseWithoutTheTestSeam`). Refuse cross-origin next links and
   redirects (`ErrGHSAUnsafeNextLink`, `nvd_redirect_test.go`). Response types implement `UnmarshalJSON` with
   `repeatsKey` (`types.go`, `repeated_keys.go`) so a repeated key marks the body ambiguous. Proof:
   `TestKEVClientFetchCatalogUsesBoundedGET`, `TestCVEListPacerSpacesAdmissions`,
   `TestGHSAClientRejectsOversizedBody`, `TestGHSAClientRejectsHostileBodies`,
   `TestGHSARejectsCrossHostLinkWithoutFacts`.
4. **Collect function and dispatch.** Add `collect<X>` on `HTTPProvider`; it returns `(facts, complete, err)`. Bound
   the output (`cveListMaxOutputFacts`, `ghsaMaxOutputFacts`, `nvd_output_budget.go`; 2 MiB and 10,000 facts, from
   `docs/reference/configuration.md`). Oversize fails loudly or sheds whole groups with a warning code (decision 2); an NVD window group over the byte budget or the 10,000-fact cap is paged whole (ADR-0004), and only a group past the 64-page ceiling (`nvdMaxPagedGroupPages`) is shed; a baseline chunk still refuses a group over the fact cap.
   Failures that must be terminal go in `sourceErrorClass` (`source_state.go`); any unlisted error is retryable.
   Proof: `TestCVEListCollectEnforcesPerClaimBudget`, `TestHandleRateLimitedProviderIsRetryableWithBackoff`,
   `TestHandleNonRetryableProviderIsTerminal`, `TestNVDCapacityIsTerminalAndOperatorVisible`.
5. **Credentials** (only if the source takes one). Resolve through `api_key_env` in `parseTarget`; never inline. The
   key reaches only the auth header, never a fact, URL, log line, error text, or label. Add a canary test with a
   sentinel secret that scans the result, the log, and errors, modelled on
   `TestGHSACanaryTokenNeverReachesFactsResultOrLogs`, `TestGHSACanaryProviderErrorTextNeverQuotesTheToken`, and
   `TestNVDFeedRequestsCarryNoCredential`. `TestHandleNeverEmitsCredentials` and
   `TestSanitizeURLDropsOpaqueCredentials` already guard the shared paths.
6. **Envelope builder and stable keys.** Build every fact with `vulnerabilityEnvelope` (`envelope.go`) after
   `validateVulnerabilityEnvelopeContext`: schema `1.0.0`, `reported`, `sanitizeURL` on every URL, `cleanStrings` on
   lists, `correlation_anchors`. The `StableID` identity holds what names the thing (source, advisory or CVE id,
   package id), never generation or time, so a re-read replaces its own facts. A new optional field is omitted when
   empty so existing payloads stay byte-identical (`upstream` and `releases` in `envelope.go`). Bound free text and
   counts (`TestGHSAHugeTextIsBounded`). Proof: `TestParityStableKeyGoldens`,
   `TestParityStableKeySurvivesGenerationRebind`, `TestParityGenerationBindingAndConfidence`,
   `TestParityHostileInputsRejected`, `TestKEVRecordBuildsKnownExploitedFact`, and a published-schema check like
   `osv_status_test.go` (`conformance.ValidatePayloadSchemas`). Note `TestEmittedPayloadsSatisfyPublishedSchemas` only
   runs EPSS facts.
7. **Fact kinds** (new kind only; see decision 1). Add the const to `contract.go` and `FactKinds()` (order matches the
   manifest), then `manifest.yaml` `emittedFacts` (`payloadSchemaRef` equals the kind), then
   `docs/reference/facts.md`, in one change. Proof: `TestManifestDeclaresTheVulnerabilityKinds`,
   `TestDeclaredKindsAreAllEmittedAndSchemaValid`, `TestParityAllKindsAdmitAtV1` (hard-codes 8),
   `TestParityKindsMatchFactschema`. The count "eight" or "8" also sits in `doc.go`, `scripts/record-grants.sh`,
   `docs/reference/configuration.md`, `docs/architecture/README.md`, and `examples/README.md`.
8. **Producer grants** (new kind only). Add one entry to `grant.example.json` and the kind to the loop in
   `scripts/record-grants.sh`. Core issues grants; this repo mints none. Proof:
   `TestGrantExampleCoversExactlyTheManifestKinds`, `TestRecordGrantsScriptListsEveryManifestKind`. Do not bump the
   manifest version or touch the placeholder image digest; releases are the owner's.
9. **Source terms.** Add a `sourceTermsBySource` row in `internal/vulnsrc/terms.go`, with the evidence for the license and
   attribution in the comment above it. The row must equal the shared golden in the eshu-sdk module
   (`fixturepack.SourceTermsGolden()`), so release the golden there and bump `go.mod` first. Map the new snapshot
   constructor in `snapshotFactForSource` (`source_terms_golden_test.go`). Proof:
   `TestSourceTermsTableMatchesSharedGolden`, `TestSourceSnapshotFactsCarrySharedSourceTerms`,
   `TestSourceSnapshotFactOmitsTermsForUnlistedSource`. `cve_list` is the one source that writes its terms directly
   (`cvelist_terms.go`).
10. **Completeness and `trusted_deletion`.** Write a `<x>Truncation` function in `source_completeness.go` (pattern:
    `kevCatalogTruncation`) returning a warning code or "" and set the snapshot's `Complete` and `WarningCode` from
    it. Warning codes are values of the existing `warning_code` field, not new fields. Fail closed on empty, null,
    foreign, or repeated-key bodies. `HTTPProvider.Collect` attests deletion only for a `complete` result that the primary (first) endpoint
    answered (`recordServedEndpoint` in `fallback_attest.go`) and that `attestsDeletion` (`nvd_window_target.go`)
    allows, so exclude a source that cannot prove its set. Proof:
    `TestKEVFetchAttestsOnlyWhenTheDeclaredCountArrived`, `TestMalformedSuccessBodiesNeverAttest`,
    `TestFailedFetchNeverAttests`, `TestMissingAttestationIsFailClosed`, `TestRepeatedKeyBodiesNeverAttest`,
    `TestCachedProviderWithdrawsAttestationWhenItReplaysStoredFacts`, `TestHandleReportsAnUnprovenFetchAsPartial`,
    `TestHandleSetsHintAndTrustedDeletionFromAttestation`; for a source that must never attest,
    `TestGHSAClaimNeverAttestsDeletionOnAnyOutcome`.
    **Response digest.** Set the snapshot's `ResponseDigest` from `responseDigest` (`response_digest.go`) on every
    path: the client hashes each accepted 2xx body (`decodeBoundedSourceJSON` returns the sum), the collector adds
    the sums in read order, and a probe, refetch, or discarded pass adds nothing. A provisional snapshot that sizes
    a budget needs the same fixed-width digest as the final. What it covers per source is in
    `docs/reference/facts.md`. Proof: `TestKEVSnapshotCarriesTheCatalogBodyDigest` and its siblings in
    `response_digest_test.go`; write one for the new source.
11. **Result class and operator signal.** Pick the class on purpose (decision 2). New signals ride the one diagnostic
    line in `collectTarget` (`handler.go`) as bounded counters or closed codes; a failure `reason` comes from a closed
    set (`ghsaFailureReason`, `nvdFailureReason` in `observe.go`). The collector has no telemetry handle. Proof:
    `TestHandleLogsTheWarningCodeOfAnUnprovenFetch`, `TestGHSADroppedAndSkippedRecordsRideTheDiagnosticLine`,
    `TestClaimResultLabelsAreBounded`.
12. **Test categories.** Cover each that applies, with a failing test first for a bug: parity (`parity_test.go`,
    `TestFreshnessHintMatchesTheInTreeCollectorGolden`), golden (`osv_severity_golden_test.go`,
    `nvd_paging_golden_test.go`), hostile input (`ghsa_hostile_test.go`, `failclosed_walker_test.go`), cassette
    (`replay_test.go` `TestReplayParity`, `TestReplayHostileCassetteRejectedAtLoad`; `TestCVEListCassetteParity`),
    boundary (`boundary_test.go`), credential canary (step 5). Fixtures are trimmed real records under `testdata/`;
    never invent text. Add a seeded-violation RED/GREEN pair for any new guard.
13. **Docs, same change.** `docs/reference/configuration.md` (keys, credentials, caps, pacing, time and size limits),
    `docs/reference/facts.md`, `docs/concepts/README.md` (source list, completeness), `docs/architecture/README.md`,
    the root `README.md` source bullet, `docs/guides/README.md` labels, and `doc.go`. A source with long rules gets
    its own page, as `docs/ghsa.md` does. Diagrams live only in `docs/diagrams/README.md`; link to them. A binding
    design choice gets an ADR (decision 6). Every relative link must still resolve. Every new exported name needs a
    real Go doc comment.
14. **Gate.** `make ci`, which includes the coverage floor (`COVERAGE_FLOOR` in the `Makefile`; never lower it), the
    500-line `.go` cap, gofumpt, and `go mod tidy -diff`. CI lanes by path are in `CONTRIBUTING.md`. Then the
    independent diff review from `AGENTS.md`:

```sh
go test -race ./...
make ci
```

## Decisions

Each: situation, rule, why, evidence needed to deviate.

1. **New fact kind or new field?** Rule: a new field on an existing kind when it describes the same entity; a new kind
   only for a different entity with its own stable key, and only after core owns the schema and has granted it. Why:
   kinds belong to Eshu core and the host refuses an ungranted one; every kind in `FactKinds()` must be emitted at
   runtime and backed by a published payload schema (`TestDeclaredKindsAreAllEmittedAndSchemaValid`). Evidence: the
   pinned factschema carries the kind and the payload passes the published-schema check; the core grant exists.
2. **Complete, retryable, or terminal?** Rule: `complete` when the source answered and the facts say what it said (set
   `Complete: false` plus a warning code when the answer is not provably whole, which reads as Partial); `retryable`
   when the identical claim could succeed later (429, 5xx, transport, 408, an unconfigured scope, every NVD feed
   failure); `terminal` when it cannot (bad config, a 4xx other than 408 and 429, a cap hit on an unchanged target).
   Why: `sourceErrorClass` is the one mapping, and a wrong class either loops forever or drops a recoverable claim. A
   failed read never falls back to another transport. Evidence: a captured real response for the status plus a handler
   test pinning the class.
3. **May this read claim `trusted_deletion`?** Rule: only when the answer itself proves the set whole (OSV one row per
   question and no page token, every NVD record and page, every requested CVE List ID returned (a `CVE_RECORD_DNE` miss makes it partial), KEV count equals
   rows, EPSS total equals rows). Never for GHSA, an NVD window, a cache replay, an answer from a `fallback_urls` mirror, or a body that is empty, null, or
   repeats a key. A zero-result answer for a requested ID is not proof of absence: an NVD explicit-ID
   claim that gets one fails retryable as `nvd_cve_not_found` with no facts and no attestation
   (`nvd_cve_not_found_test.go`), while a zero-result window or anchor is a set answer and still
   attests. Why: core deletes what a
   trusted read did not return. Evidence: a captured real response showing the proving field, and a test for each
   fail-closed branch.
4. **Where does a cap or pacing value come from?** Rule: from the provider's published limit or a measurement, written
   beside the constant (the GHSA spacing is under half of GitHub's hourly limit; the 24 h GHSA window comes from sizes
   measured in `docs/ghsa.md`). Change one only with before and after numbers on the same input, and update the
   pinning test and `docs/reference/configuration.md` in the same PR. Never raise a cap to make a failure go away.
   Why: bounds protect the host and the source. Evidence: exact measured figures, or the provider's documented limit.
5. **Do the terms allow this data?** Rule: read the terms first and record what they say in `internal/vulnsrc/terms.go`; collect
   only what they allow; no row means no claimed terms. Why: a wrong promise is worse than no source. Evidence: the
   terms text with its capture date (the NVD row cites a dated archive copy). Unclear or restrictive terms are an
   escalation, not a judgment call.
6. **Does this need a decision record?** Rule: yes when the choice binds future work and a maintainer could reasonably
   argue it: a transport choice (ADR-0001), a layout (ADR-0002), a new completeness model, a permanent pacing
   constraint, an exception to this skill. Use the template and index in `docs/decisions/README.md`. No, for a cap
   change fully covered by decision 4. Evidence to skip: the change reverts by editing one constant and its test.

## Stop and escalate when

Get an independent maintainer review with the raw observations, act on the decision, and record it in the PR, when:

- a change needs an import outside `boundary_test.go`'s allowed list, or any storage, graph, queue, lease, workflow,
  or telemetry handle;
- terms are unclear, silent, or bar copying or storing, or a source looks like it needs a data type its terms do not
  allow;
- a change would let any path report `complete` or `trusted_deletion` on weaker proof, drop a warning code, or turn an
  unproven read into a clean one;
- landing the work seems to need weakening or deleting a parity, hostile, cassette, boundary, or canary test, or
  lowering the coverage floor (a golden update with a stated reason, or the SDK bump step 9 requires, is not this);
- the new kind is not yet in the pinned factschema or granted by core, or the work needs a different SDK line.

## Done means

- [ ] Flow understood from claim to host validation; the right docs read.
- [ ] Every step above that applies is done, or its absence is explained.
- [ ] Failing test first for a bug; contract tests for new behavior; the named tests green.
- [ ] `manifest.yaml`, `docs/reference/facts.md`, `grant.example.json`, `scripts/record-grants.sh` agree (new kind).
- [ ] Source terms row equals the shared golden (new source with terms).
- [ ] Completeness proof stated; `attestsDeletion` and warning codes reviewed.
- [ ] Credential canary exists and passes (source with a credential).
- [ ] Docs and `doc.go` updated; relative links resolve; exported names documented.
- [ ] `make ci` passed on the final head, exit code captured; coverage floor unchanged.
- [ ] Diff reviewed independently; PR text matches the diff; anything unchecked marked NOT_CHECKED.

## Do not

- Add a storage, graph, queue, lease, workflow, or telemetry handle, or import core internals.
- Touch the live network in a test; inject fixtures, `httptest`, or recorded responses.
- Add the GitLab Advisory Database as a source, cache entry, or fixture.
- Put a credential, an unsanitized URL, or a provider body in a fact, log line, error, or label.
- Decide affected, severity, or priority; that is Eshu core's job.
- Weaken or delete a parity, golden, hostile, cassette, boundary, or canary test, or lower the coverage floor.
- Add a retry, serialization, or fallback to hide an unexplained defect.
- Bump the manifest version, the image digest, or cut a release.
