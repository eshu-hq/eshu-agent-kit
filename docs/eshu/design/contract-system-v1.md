# Contract System v1: Versioned Collector <-> Reducer Contracts

Summary: [Contract System Contributor Summary](../contract-system-contributor-summary.md).

## 1. Design principle

> Every repository imports the contracts. No repository imports another repository.

Collectors and reducers meet only in independently tagged contracts modules (`eshu-sdk/factschema`, `eshu-sdk/collector` in `eshu-hq/eshu-sdk`, tagged `factschema/vX.Y.Z` and `collector/vX.Y.Z`), which import nothing under `go/internal/...`. Replaces `map[string]any` / `payloadString` lookups (which turn missing keys into silent empty-string graph identities) with typed payload structs, generated JSON Schemas, and classified `input_invalid` dead-lettering.

## 2. Five contract artifacts

### 2.1 Contracts module (`eshu-sdk/factschema`)

Layout: `envelope.go` (single envelope unifying `facts.Envelope` and `eshu-sdk/collector.Fact`), `decode.go` (kind-keyed decode registry), `<family>/v1/` (typed structs per kind, e.g. `aws/v1`, `incident/v1`), `schema/` (checked-in generated `<kind>.v1.schema.json`), `fixturepack/` (lockstep replay/conformance fixture packs).
- Required fields = non-pointer struct fields validated on decode; optional = pointers or `omitempty`.
- Imports nothing under `go/internal/...`.
- JSON Schemas generated from structs (`invopop/jsonschema`) and committed for non-Go collectors/conformance.
- `specs/fact-kind-registry.v1.yaml` evolves additively within v1 (minor `version:` bump): adds `payload_schema`, `deprecated_in`, `removed_in`.

### 2.2 Decode seam

Reducers code against the **latest** struct only; version shims live in `eshu-sdk/factschema` (`Decode<Kind>(env)` switches on `major(env.SchemaVersion)`, validates, converts via shims, or returns `ErrUnsupportedMajor`). Missing required fields or unsupported majors dead-letter as `input_invalid` (`go/internal/projector/failure/dead_letter_triage.go`).

### 2.3 Wire protocol (`eshu-sdk/collector`)

`collector-sdk/v1alpha1` (`eshu-sdk/collector/types.go`) promotes to `v1`: bounded `Claim` (scope, generation, fencing token, attempt, deadline, config handle) -> `Result` (`complete | unchanged | partial | retryable | terminal`, facts, bounded statuses).
- Host advertises accepted versions in `Contract` and dual-accepts `N` and `N-1` for >= 2 minor core releases (never dual-emits).
- JSON over Postgres store-and-forward, not gRPC/proto3 (proto3 zero values reintroduce silent missing-field bugs). `proto/eshu/data_plane` is demoted (not source of truth).

### 2.4 Platform guarantees

- **At-least-once** delivery (never exactly-once); idempotent convergence via `stable_fact_key` within `(scope, generation)`.
- **No ordering across fact kinds.** Internal `(conflict_domain, conflict_key)` serialization is not a collector guarantee.
- Generation supersession stops reading old facts immediately; retention deletes later.
- Unknown fact kinds are stored unconsumed (`provenance-only` is valid).
- Dead letters and failure classes are exposed via component diagnostics without DB access.

### 2.5 Conformance and fixture packs

1. `eshu-sdk/collector/conformance` (`conformance.Run`, Layer 2 Conformance Suite) validates fixture payloads against checked-in JSON Schemas (plus kind, version, confidence).
2. Lockstep fixture packs (`eshu-sdk/factschema/fixturepack`) release with `eshu-sdk/factschema` for standalone collector CI and End-to-End Integration Suite verification.

## 3. Change matrix

| Change | Collector repo | Contracts module | Reducer / core |
| --- | --- | --- | --- |
| New collector (existing kinds) or release | Repo/manifest/conformance/tag | — | None |
| Additive optional payload field | Bump dep, emit | Minor bump + schema regen | None until handler reads it |
| New provenance-only fact kind | Namespaced kind in manifest | Optional schema | None (`unknown_kind` stored) |
| Breaking payload change | Emit new major | Major bump + shim | Dep bump + recompile; handler unchanged |
| Wire protocol revision | SDK dep bump on own schedule | Add protocol version | Host dual-accepts; no handler changes |
| New fact kind becoming graph truth | Emit | Schema + registry entry | New reducer handler (deliberate coupling) |

## 4. Versioning and compatibility

| Surface | Scheme | Compatibility rule |
| --- | --- | --- |
| Wire protocol | `collector-sdk/v1`, `v2`, ... | Host dual-accepts N and N-1 for >= 2 minor core releases. |
| Payload schema | Per-kind semver in envelope | Reducer decodes major N and N-1 via shims; `unsupported_minor` stays quarantined-not-authoritative. Major = remove/rename/narrow/stable-key or meaning change; minor = additive optional; patch = docs. |
| Core range | `spec.compatibleCore` | Enforced by conformance. |

Deprecation: `deprecated_in` / `removed_in` in registry v1.1; conformance warns; schema-diff blocks silent breaks.

## 5. Enforcement gates

1. **Schema-diff gate** (contracts CI): diffs generated JSON Schemas vs last tag; blocks removed/renamed/narrowed fields without major bump.
2. **Payload-usage manifest** (core CI): generated from typed decode calls; blocks reducers requiring undeclared fields.
3. **Conformance** (collector CI): fails closed on undeclared kinds, unsupported versions, schema-invalid payloads.
4. **Runtime typed decode**: dead-letters malformed facts as `input_invalid`.

## 6. Migration order & non-goals

Incremental by family (no big-bang JSONB/cassette migration):
1. Scaffold `eshu-sdk/factschema` (unified envelope, decode registry, schema gen).
2. Migrate AWS/IAM/security-group first (delete duplicated constants; add `input_invalid` tests).
3. Land schema-diff gate with first schemas; payload-usage manifest after two families.
4. Land additive registry v1 fields, guarantees doc, fixture packs, conformance payload validation.
5. Migrate remaining families per cutover order (required before `ready_for_cutover`, per [Extraction Criteria](https://github.com/eshu-hq/eshu/blob/main/docs/internal/gates/collector-extraction-policy.md#extraction-criteria)).
6. PagerDuty cutover: external repo, pinned contracts/fixtures, dual-run parity window, remove in-tree copy.

Non-goals: not gRPC; not exactly-once; not a reducer plugin system (truth synthesis stays core-owned).

## 7. Existing assets

| Asset | Disposition |
| --- | --- |
| `eshu-sdk/collector` & `conformance` | Wire-protocol half; extended with schema validation & fixture packs. |
| `specs/fact-kind-registry.v1.yaml` | Kept; additive minor bump (`payload_schema`, deprecation fields). |
| `facts.ClassifySchemaVersion` / admission | Unchanged; envelope gate above payload decode. |
| `proto/eshu/data_plane/*` | Demoted; not source of truth. |
| Duplicated reducer payload-key constants | Deleted per migrated family. |
