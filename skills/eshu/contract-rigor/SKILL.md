---
name: contract-rigor
description: Use when a fact kind, payload shape, eshu-sdk/factschema, eshu-sdk/collector, or specs/fact-kind-registry.v1.yaml changes, or when adding a new standalone collector. Covers semver rules, Conformance Suite, and contract gates.
---

# Contract Rigor

Scope: this is the `eshu` layer of the kit. Relative `docs/` paths, `eshu-*` skill names (all renamed by now; see `skills/registry.md`), and eshu repo tooling (`scripts/`, `specs/`, `make`, `ci-gates`) resolve in the consuming repo checkout (see `skills/registry.md`).

Contract System v1 makes the fact payload, not just the envelope, a versioned
contract between standalone collectors and the reducer. See
`docs/internal/design/contract-system-v1.md` and
`docs/internal/contract-system-contributor-summary.md` (kit mirrors:
`docs/eshu/design/contract-system-v1.md`,
`docs/eshu/contract-system-contributor-summary.md`) for the full design; this
skill is the operating checklist for changes that touch it.

## Does my change touch the contract system?

- A fact kind is added, renamed, removed, or its meaning changes.
- A payload shape changes (field added, removed, renamed, retyped, or a stable
  key's derivation changes).
- `eshu-sdk/factschema` or `eshu-sdk/collector` (in `eshu-hq/eshu-sdk`) is edited.
- `specs/fact-kind-registry.v1.yaml` is edited, or a new standalone collector is added.
- A fixture pack (`eshu-sdk/factschema/fixturepack`) is added or changed.
- A fixture-pack entry overlaps an Expected Snapshot or named Scenario — load
  `e2e-integration-rigor` alongside this skill.

If yes to any, the rules below apply before the change is done. If cited
`scripts/` or `specs/` paths do not exist in the checkout, stop and report
which gate you could not run — never declare conformance by inspection.

## The one rule

> Every repository imports the contracts. No repository imports another
> repository.

Standalone `eshu-collector-*` repos and the `eshu` core reducer meet only in the
independent `eshu-hq/eshu-sdk` modules: `github.com/eshu-hq/eshu-sdk/factschema`
(families at `eshu-sdk/factschema/<family>/v1`, tagged `factschema/vX.Y.Z`) and
`github.com/eshu-hq/eshu-sdk/collector` (tagged `collector/vX.Y.Z`). Neither side
imports the other directly.

## Typed structs and version shims

- **Typed structs only:** never hand-build raw untyped maps for a fact kind that
  has a typed struct in `eshu-sdk/factschema/<family>/v1`. Build payloads from
  the struct, and decode in reducers through `factschema.Decode<Kind>(env)` —
  never raw `payloadString(env.Payload, "key")` lookups. Do not invent a struct
  ahead of an unmigrated family's own migration PR.
- **Version shims live in `eshu-sdk/factschema`:** version handling belongs to
  the decode seam (`eshu-sdk/factschema/decode.go`, e.g. `DecodeAWSResource`),
  never in a reducer handler. Reducers code against the **latest** struct only;
  a handler branching on `schema_version` is a design violation.
- **Missing required fields dead-letter:** a missing required field on decode is
  a classified `input_invalid` dead letter
  (`go/internal/projector/failure/dead_letter_triage.go`,
  `TriageClassInputInvalid`), never a silent empty string or zero value.

## Breaking-change definition

Classify every payload schema change against this policy (design doc section 4):

- **Major** — remove or rename a field, narrow a field's type, or change the
  meaning or stable-key derivation of a field. Requires a decode conversion shim
  in the same `eshu-sdk/factschema` change.
- **Minor** — an additive optional field (reducer needs no change until a
  handler opts in). A new member of a closed string enum is minor only where
  every reader keeps unknown members rather than failing the read (e.g.
  governance-audit stored-row readers); otherwise treat it as major until
  readers are tolerant.
- **Patch** — docs only.

## Contract gates

These gates are blocking in CI (`specs/ci-gates.v1.yaml` in core and
`eshu-hq/eshu-sdk` / collector CI):

- **`factschema-diff`** — `bash scripts/verify-factschema-diff.sh` diffs
  generated JSON Schemas under `eshu-sdk/factschema/schema/` against the prior
  `factschema/v*` tag (or merge-base with `origin/main`). A removed, renamed, or
  narrowed field, widened required set, or deleted schema without a major bump
  fails the build.
- **Layer 2 Conformance Suite** — `eshu-sdk/collector/conformance` validates
  collector manifests, fact kinds, versions, confidences, and fixture payloads
  against checked-in JSON Schemas. Missing required fields fail closed naming
  the offending field. Lockstep fixture packs (`eshu-sdk/factschema/fixturepack`)
  let every standalone collector prove in its own CI that emitted shapes match
  what the target reducer consumes.
- **`payload-usage-manifest`** — `bash scripts/verify-payload-usage-manifest.sh`
  derives from typed `factschema.Decode*` seams which payload fields core
  handlers read, and fails when a handler reads a field no checked-in JSON
  Schema declares.
- **`fact-kind-registry`** — `bash scripts/verify-fact-kind-registry.sh`
  validates typed fact-family contract declarations (`contract.Declare` /
  `contract.Bind`) and regenerates `specs/fact-kind-registry.v1.yaml`,
  `specs/fact-kind-registry-contracts.d/`,
  `go/internal/facts/fact_kind_registry.generated.go`, and
  `FACT_KIND_REGISTRIES.md`. Edit declarations, never generated YAML.
- **`contract-source-of-truth`** — `bash scripts/verify-contracttest.sh`
  verifies contract test fixtures against `specs/fact-kind-registry.v1.yaml` and
  `specs/collector_fact_contract.v1.yaml`.

When a fixture-pack change also touches replay inputs, named Scenarios, or the
Expected Snapshot, load `e2e-integration-rigor` alongside this skill.

## Adding a New Collector (O(1) Core Cost)

Adding a new collector must incur **O(1) core cost** — zero edits to `eshu` core
bash scripts, core CI workflows, or legacy monolith collector lists:

1. **Scaffold in a standalone repository:** create `eshu-collector-<source>`
   from `templates/collector/` with zero edits to `eshu` core scripts or core CI.
2. **Pin published SDK modules:** require published
   `github.com/eshu-hq/eshu-sdk/collector` (`collector/vX.Y.Z`) and
   `github.com/eshu-hq/eshu-sdk/factschema` (`factschema/vX.Y.Z`) in `go.mod` —
   never commit `replace` directives.
3. **Wire the Layer 2 Conformance Suite:** run `eshu-sdk/collector/conformance`
   (`conformance.Run`) and pin lockstep `eshu-sdk/factschema/fixturepack`
   fixtures in collector tests.
4. **Use the reusable CI caller:** wire CI through
   `eshu-hq/.github/.github/workflows/go-collector-ci.yml` pinned by peeled
   commit SHA, plus repository hygiene and docs checks.
5. **Declare producer grants cleanly:** declare producer grants for any
   core-owned fact kinds in `manifest_test.go` and `grant_test.go`; never touch
   core `eshu` CI or monolith collector lists.

## Workflow

1. Confirm whether the change touches a fact kind, payload shape,
   `eshu-sdk/factschema`, `eshu-sdk/collector`, `specs/fact-kind-registry.v1.yaml`,
   a fixture pack, or a new collector; if not, skip this checklist.
2. Classify schema changes as **Major**, **Minor**, or **Patch**; done when any
   Major change includes a decode conversion shim in `eshu-sdk/factschema` and
   no reducer handler branches on `schema_version`.
3. Update declarations and lockstep `eshu-sdk/factschema/fixturepack` entries
   (adding `e2e-integration-rigor` when the Expected Snapshot or named Scenarios
   also change), never hand-editing generated registry YAML.
4. Run the blocking contract gates in the touched repo(s); done when every gate
   exits 0 (if a script is absent in the checkout, stop and report which gate
   could not run):

```bash
bash scripts/verify-factschema-diff.sh
bash scripts/verify-payload-usage-manifest.sh
bash scripts/verify-fact-kind-registry.sh
bash scripts/verify-contracttest.sh
```

## Failure And Recovery

- **`factschema-diff` failure on a breaking change:** bump the payload major
  version, add the conversion shim in `eshu-sdk/factschema/decode.go`, regenerate
  schemas and lockstep `fixturepack` entries, and re-run `verify-factschema-diff.sh`.
- **`payload-usage-manifest` failure:** either declare the missing field in
  `eshu-sdk/factschema` (with a minor bump) or remove the undeclared read from
  the reducer handler, then re-run `verify-payload-usage-manifest.sh`.
- **Conformance Suite failure in a standalone collector:** inspect the named
  missing required field or undeclared fact kind, update the collector manifest
  or typed struct emission, and re-run `go test ./...`.

## Out of scope / related

- Family-migration implementation work across reducers or `eshu-sdk/factschema`:
  this skill defines the rules to apply while doing it.
- Expected Snapshot, named Scenarios, and End-to-End Integration Suite:
  `e2e-integration-rigor`.
- Go edits generally: `golang-engineering`.
- MCP/API response shapes for fact-derived data: `mcp-call-rigor`.
