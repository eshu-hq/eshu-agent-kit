# One claim, end to end

Traced from the code in the root package. KEV is the shortest source, so it is
the spine. GHSA notes mark where a credentialed, windowed source differs. All
files are in the repository root unless a path says otherwise. Every name below
was found with `rg` in this tree.

| # | Stage | Where | What happens |
| --- | --- | --- | --- |
| 1 | Process entry | `cmd/collector/main.go` | `command.Run` reads one request from stdin (cap 1 MiB) and writes one result (cap 32 MiB) through `Handler.Handle`. |
| 2 | Claim check | `handler.go` `Handle` | Refuses a `claim.collector_kind` other than `CollectorKind` (`contract.go`). |
| 3 | Config | `config.go` `ParseSettings`, `parseTarget` | Decodes `config` into `SourceConfig`. The API key is read from the env var named by `api_key_env` here. A parse error becomes a terminal `invalid_config` result; the log line names keys, never values. |
| 4 | Collector build | `runtime.go` `NewCollector`, `validateTargetRolling` | Validates every target (source name switch, per-source `validate*Target`), rejects duplicate `scope_id`, wraps the provider in the source cache when `source_cache` is set. |
| 5 | Scope to target | `runtime.go` `ResolveTarget` | Configured target, NVD or GHSA window scope, derived OSV target, or an error. The error becomes a retryable `unknown_scope` result. |
| 6 | Collect shell | `runtime.go` `Collector.Collect` | Records attempt, calls the provider, records success or failure state, classifies a failure with `classifiedSourceFailure`. |
| 7 | Provider | `provider.go` `HTTPProvider.Collect`, `collectSingle` | Tries endpoint candidates (`sourceEndpointCandidates`; GHSA gets exactly one origin). `collectSingle` switches on `target.Source` and builds the `VulnerabilityEnvelopeContext`. The default branch is the "unsupported vulnerability intelligence source" error. |
| 8 | Source read | `kev_client.go` `KEVClient.FetchCatalog` | One bounded GET, 30 s client timeout (`defaultSourceHTTPClient`), status and decode errors typed through `http_errors.go`. |
| 9 | Completeness | `source_completeness.go` `kevCatalogTruncation` | Returns a warning code, or "" when the declared count equals the rows and nothing repeats a JSON key. |
| 10 | Facts | `provider.go` `collectKEV`, `source_snapshot.go`, `kev_envelope.go` | One `vulnerability.source_snapshot` (with `Complete`, `WarningCode`, terms from `sourceTermsBySource`) then one `vulnerability.known_exploited` per row. `vulnerabilityEnvelope` (`envelope.go`) stamps schema `1.0.0`, `reported` confidence, `SourceRef` with `sanitizeURL`, and the `StableID` key. |
| 11 | Attestation | `provider.go` `Collect` calls `recordServedEndpoint(ctx, index, complete && attestsDeletion(target))`, which attests only when the answering candidate is index 0 (`fallback_attest.go`) | `attestsDeletion` is in `nvd_window_target.go`. It returns false only for GHSA and NVD window scopes. `fetch_attestation.go` holds the per-claim flag; the cache wrapper calls `resetAttestation` on a replay. |
| 12 | Result | `handler.go` `collectTarget` | `freshnessHint(facts)` (`freshness.go`), `snapshotUnproven` and `snapshotWarningCode` (`source_completeness.go`), one JSON diagnostic line, then `sdk.Result` with `State: ResultComplete`, `TrustedDeletion: fetchAttested.complete()`, and `completeStatus` (Partial when any snapshot is unproven). |
| 13 | Failure result | `handler.go` `failureResult` | `sourceErrorClass` (`source_state.go`) picks `rate_limited`, `retryable` or `non_retryable`, and `failureResult` may then rename the class (for example to `kev_output_budget`). Terminal gives `terminalResult`; the rest give `retryableResult` with `retryAfterSeconds` (upstream Retry-After, else 60). |
| 14 | Host | outside this repo | Validates the result against the manifest, grants, and published schemas, then commits. The collector never sees a store. |

## GHSA differences worth copying

- Token check before the pacer (`collectGHSA` in `ghsa_collect.go`): a claim with no token spends no request slot and fails as `ghsa_token_required`.
- Pacing and attempt caps live in `ghsa_attempt.go` (`ghsaRequestSpacing`, `ghsaMaxRecordsPerAttempt`, `ghsaMaxOutputFacts`); validation limits in `ghsa_config.go`.
- Output budget reserves the snapshot first, then admits whole advisories (`ghsaOutputBudget` in `ghsa_attempt.go`), so an over-budget claim drops the newest records and says so in `warning_code`.
- A window claim stamps `covered_through` on the snapshot (`ghsaCoveredThrough`).
- Window scopes are synthesized from a configured anchor (`ghsaWindowAnchorTarget` in `ResolveTarget`).

## Defaults that bite a new source

- `attestsDeletion` defaults to true. A new source that returns `complete` is attested as a whole read unless you exclude it.
- `sourceErrorClass` treats any unclassified error as `retryable`. A cap or invalid-input error must be added to its terminal list or wrapped with `invalidTargetConfigError`, or the host will retry it forever.
- `normalizeDerivedTargetConfig` drops every derived source except `osv` and `first_epss`.
- `sourceCacheTargetDescriptor` only keys the fields it names; a new field that changes what is read must be added.
