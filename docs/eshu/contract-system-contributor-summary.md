# Contract System — Contributor Summary

Short guide to [Contract System v1](design/contract-system-v1.md) for collector authors, reducer authors, and PR reviewers.

## Core rule

> Every repository imports the contracts. No repository imports another repository.

Collectors and reducers meet only in `eshu-sdk/factschema` and `eshu-sdk/collector` (in `eshu-hq/eshu-sdk`) — never duplicated payload-key string constants.

A fact has two versioned layers:
1. **Envelope** (frozen): `fact_kind`, `schema_version`, `stable_fact_key`, `scope_id`, `generation_id`, `collector_kind`, `source_confidence`, `observed_at`, `is_tombstone`, `source_ref`, `payload`. Major mismatches fail admission.
2. **Payload:** typed Go struct under `eshu-sdk/factschema/<family>/v1` + checked-in JSON Schema + lockstep `eshu-sdk/factschema/fixturepack`. Missing required fields dead-letter as `input_invalid`, never silent empty strings.

## Collector & reducer rules

**Collectors:**
- Emit typed structs from `eshu-sdk/factschema` (never hand-built `map[string]any` for typed kinds).
- Declare all kinds, versions, and confidences in the manifest; run `conformance.Run` / `eshu component conform` in CI (fails closed on undeclared kinds, unsupported versions, schema-invalid payloads).
- Optional field addition = contracts minor bump (reducer untouched). Remove/rename/retype = contracts **major bump + conversion shim** (enforced by schema-diff gate).

**Reducers:**
- Decode via `factschema.Decode<Kind>(env)` to receive the **latest** struct; never index `env.Payload[...]` directly for typed kinds.
- Version shims live in `eshu-sdk/factschema`, not handlers.
- Any field a handler requires must be required in the schema (enforced by the payload-usage manifest gate).

## Platform guarantees

- **At-least-once** delivery; idempotent convergence via `stable_fact_key` within `(scope, generation)`.
- **No ordering across fact kinds.**
- Generation supersession stops reads immediately; retention deletes later.
- Unknown fact kinds are stored unconsumed (`provenance-only` is valid).
- Dead letters and failure classes are visible via component diagnostics (no DB access needed).

## Change matrix & versioning

| Change | Where work lands |
| --- | --- |
| New collector (existing kinds) or collector release | Collector repo only |
| Add optional payload field | Contracts (minor) + collector repo |
| Breaking payload change | Contracts (major + shim) + collector repo; core bumps dep |
| New provenance-only fact kind | Collector manifest (namespaced kind); optional schema |
| New fact kind becoming graph truth | Contracts schema + registry entry + reducer handler (coupled by design) |

| Surface | Version | Compatibility |
| --- | --- | --- |
| Wire protocol (`Claim`/`Result`) | `collector-sdk/v1` | Host dual-accepts N and N-1 during deprecation windows |
| Payload schema | Per-kind semver | Major = remove/rename/narrow/meaning change; minor = additive optional; reducer supports N and N-1 via shims |
| Core range | `spec.compatibleCore` | Enforced by conformance |

## Four gates

1. **Schema-diff gate** (contracts CI): blocks non-additive breaks without major bump.
2. **Conformance** (collector CI): validates manifest, kinds, versions, payloads.
3. **Payload-usage manifest** (core CI): blocks handlers reading undeclared fields.
4. **Runtime typed decode**: dead-letters malformed facts as `input_invalid`.
