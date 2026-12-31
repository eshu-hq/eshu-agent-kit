---
name: e2e-integration-rigor
description: Use when collector fact emission, reducer/projector graph writes, or query/MCP response shapes change and must pass the End-to-End Integration Suite. Update fixture packs, named Scenarios, and the Expected Snapshot together.
---

# End-to-End Integration Rigor

Scope: this is the `eshu` layer of the kit. Relative `docs/` paths, `eshu-*` skill names (all renamed by now; see `skills/registry.md`), and eshu repo tooling (`scripts/`, `specs/`, `make`, `ci-gates`) resolve in the consuming repo checkout (see `skills/registry.md`).

Eshu validates polyrepo truth through a five-layer testing pyramid:

| Layer | Suite | Scope |
| --- | --- | --- |
| Layer 1 | **Unit & Package Tests** | Fast, hermetic Go and TypeScript tests inside each repository |
| Layer 2 | **Conformance Suite** | `eshu-sdk/collector/conformance` + `eshu-sdk/factschema/fixturepack` contract validation in each standalone `eshu-collector-*` repo |
| Layer 3 | **Determinism Matrix** | Idempotent graph-write, retry, and replay-order verification in `eshu` core |
| Layer 4 | **Fault-Injection Suite** | Lease-expiry, transient failure, and recovery verification in `eshu` core |
| Layer 5 | **End-to-End Integration Suite** | Go-native cross-repo replay and live stack verification against the **Expected Snapshot** and named **Scenarios**, plus `eshu-e2e` browser/API/MCP checks |

The End-to-End Integration Suite replays fixed inputs through the real pipeline
(`sync -> discover -> parse -> collect -> reduce -> project -> query`) on Neo4j
and asserts the resulting graph and query truth against two committed artifacts:

- **Fixture Packs & Replay Inputs** — lockstep `eshu-sdk/factschema/fixturepack`
  entries (and static fixture repos under `tests/fixtures/ecosystems/`) carrying
  credential-free, synthetic collector facts.
- **Expected Snapshot & Named Scenarios** — the committed snapshot defining
  required named **Scenarios**, node/edge count tolerances, and HTTP (`eshu-api`)
  plus MCP (`eshu-mcp`) query shapes.

## Operating rule

**If your change alters what the pipeline projects or returns, update the
fixture pack, named Scenarios, and Expected Snapshot in the same change, and
prove it with the End-to-End Integration Suite.** The suite exists to fail when
code and expected truth drift. Never silence a red run by loosening assertions;
fix the code or update the snapshot to the new, verified truth under review.

## Does my change touch the End-to-End Integration Suite?

Ask this before finishing any change to these surfaces:

- **Collector fact emission** (standalone `eshu-collector-*` repositories and
  `eshu-sdk/factschema/fixturepack`): new or changed fact kind, payload field,
  or evidence kind requires updating the lockstep fixture pack and verifying
  through the Conformance Suite and End-to-End Integration Suite.
- **Reducer / projector graph writes** (`go/internal/reducer/*`,
  `go/internal/projector/*`, `go/internal/storage/cypher/*`): new or changed
  node label, edge type, correlation, or property requires updating the
  Expected Snapshot's named Scenarios, count bounds, or required properties.
- **Query or MCP tool response shape** (`go/internal/query/*`,
  `go/internal/mcp/*`, `eshu-api`, `eshu-mcp`, `go/cmd/eshu` wiring): new or
  renamed response fields, tools, or routes require updating `query_shapes.http`
  and `query_shapes.mcp`.
- **A new verb or ecosystem** (parser + collector + correlation): add a fixture
  or fixture-pack entry producing the edge and a named **Scenario** that
  isolates it with an `evidence_kinds` predicate.

## Fixture packs vs static fixture repos

- **Collector edges** (cloud, k8s, vault, OCI, package, terraform-state,
  prometheus, incident, vulnerability intelligence, and other standalone
  `eshu-collector-*` repos) come from lockstep `eshu-sdk/factschema/fixturepack`
  replay inputs validated by the Layer 2 Conformance Suite.
- **Static-parse edges** (code, gitlab, atlantis, terragrunt, kustomize) come
  from fixture repos under `tests/fixtures/ecosystems/`.

## Replay input contract

- **`fact_kind` is replayed verbatim.** The replay source emits the envelope
  kind string as-is with no namespace transform. It must be byte-equal to the
  constant matched by the consuming reducer; a mismatched kind is silently
  inert (no error, zero nodes).
- **Cross-fact join keys are matched literally**, not re-derived. Linked facts
  join on string-equal keys (`service_account_join_key`, `role_join_key`, etc.).
  Use consistent synthetic values across related facts.
- **Synthetic/redacted data only.** Never commit real ARNs, account IDs, IPs,
  hostnames, or employer identifiers.
- A **0-node suite result is almost always a `fact_kind` or join-key mismatch**,
  not a graph-writer bug. Verify projection emits nodes before blaming Cypher.

## Expected Snapshot and named Scenarios contract

- **Named Scenarios** are existence assertions; node/edge **count ranges** are
  cardinality assertions; **`query_shapes`** assert HTTP and MCP response truth.
- Every new named Scenario must appear in both the Expected Snapshot and the
  Go-native integration runner's required scenario list, or it is silently not
  asserted (a **false green**). Shared edge types (`DEPENDS_ON`, `DEPLOYS_FROM`)
  need an `evidence_kinds` predicate to isolate a verb.
- **Calibrate count ranges to the deterministic fixture set**, not aspirations.
  Tolerances are asserted as required in full mode; promote advisory entries to
  required or delete them.
- **MCP query shapes** are asserted live over the `{data, truth, error}` truth
  envelope; see `mcp-call-rigor` for envelope and route-mount rules.
- **Governance-gated families assert `max: 0`.** The SecretsIAM graph projection
  is OFF by default (`ESHU_REDUCER_SECRETS_IAM_GRAPH_PROJECTION_ENABLED`);
  never enable a governed feature just to satisfy a count.

## Validate

1. Update the lockstep fixture pack (`eshu-sdk/factschema/fixturepack`) or
   static fixture repo (`tests/fixtures/ecosystems/`) together with the
   Expected Snapshot and named Scenarios list in the same change.
2. Run Layer 1/2 hermetic contract and integration mirror tests, then run the
   Layer 5 Go-native End-to-End Integration Suite on Neo4j (look up the exact
   gate commands in `specs/ci-gates.v1.yaml` in the target repo):

```bash
# Layer 1-2: fast hermetic unit, fixturepack, and integration mirror tests
cd go && go test ./internal/replay/... ./internal/reducer/... -count=1
# Layer 5: live End-to-End Integration Suite on Neo4j (lookup exact command in specs/ci-gates.v1.yaml)
rg -n -A 8 'e2e|integration|snapshot' specs/ci-gates.v1.yaml
ESHU_GRAPH_BACKEND=neo4j make e2e-integration
```

3. Confirm the full live run reports zero required failures and zero advisory
   warnings, and verify browser/API/MCP checks in `eshu-e2e` when UI, `eshu-api`,
   or `eshu-mcp` surfaces changed. Never run `docker compose down -v` while an
   integration run is live (it kills the run's backends).

## Failure And Recovery

- **0-node integration failure:** inspect verbatim `fact_kind` spelling and
  literal cross-fact join keys in the replay input before blaming the graph
  writer; fix the mismatch and rerun the End-to-End Integration Suite.
- **New named Scenario silently skipped (false green):** register the Scenario
  name in both the Expected Snapshot and the runner's required scenario list,
  then re-run the hermetic mirror and live suite.
- **Count or query-shape diff fails after a pipeline change:** determine whether
  code regressed or the Expected Snapshot drifted; fix the code or update the
  Expected Snapshot under review rather than loosening tolerances, then rerun
  until green.
- **Drain timeout on a shared host:** check for overlapping live-gate runs
  (`scripts/lib/live-gate-lock.sh`) and host load before attributing the failure
  to reducer or queue logic (see `diagnostic-rigor`).

## Out of scope / related

- Fact schemas, Conformance Suite, and adding a new collector: `contract-rigor`.
- Hot-path Cypher/perf evidence on graph writes: `cypher-query-rigor`.
- Correlation/materialization truth and Determinism Matrix: `correlation-truth`.
- MCP truth envelope and route wiring (`eshu-api` / `eshu-mcp`): `mcp-call-rigor`.
