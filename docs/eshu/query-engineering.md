# Prove production query contracts (#7881)

Extends `internal/queryplan`'s manifest and production binding. Guarantee: correctness on declared fixtures and measured workload budgets (not universal semantics or global optimality).

## Design before coding

Record contracts in the executable registry (`go/internal/queryplan/pilot_contract.go`, `pilot_evidence.go`, YAML under `internal/queryplan/testdata/`) before editing covered families:
- Semantics: auth boundaries, current vs historical truth, nulls, duplicates, ordering, pagination, truthful partial responses.
- Workload & provenance: cardinalities, fixture-only selectivity, skew, depth, fanout, `max_result_payload_bytes`, query count, budgets, execution owner, backend/version, emitted variants, parameter cases, schema/migrations/indexes, dataset, independent oracle, proof runner.
- `max_result_payload_bytes` bounds canonical JSON of the full DB row array for one statement (excluding HTTP/MCP envelopes); checked on every normal sample, while the oracle checks result identity. Fixture or page-shape changes require re-measurement and contract updates.
- Exceptions name exact emitted variant, reason, measured cost, and evidence artifact. Sequential scans can fit small/low-selectivity tables; do not require one exact plan when several meet contract and budget. Never claim unmeasured write/storage index savings.

## Pilot boundary

- **Cloud-resource pages** (`PostgresCloudResourceListStore.ListCloudResourceIdentities`): 64 SQL variants, 96 parameter cases, both access classes, all filter/cursor masks.
- **Import dependencies** (`codequery/imports` readers/handler): 488 request shapes, 280 Cypher variants, 282 statement cases, both access classes.

| Manifest family | Backend | Variants | Cases |
|---|---|---:|---:|
| `QP-CLOUD-RESOURCE-IDENTITY-PAGE` | PostgreSQL | 64 | 96 |
| `QP-CODE-IMPORT-CROSS-MODULE-CALLS` | Neo4j | 124 | 124 |
| `QP-CODE-IMPORT-CYCLE-EDGES` | Neo4j | 4 | 4 |
| `QP-CODE-IMPORT-PACKAGES` | Neo4j | 60 | 60 |
| `QP-CODE-IMPORT-ROWS-REPOSITORY` | Neo4j | 28 | 30 |
| `QP-CODE-IMPORT-SOURCE-MODULE-FILES` | Neo4j | 16 | 16 |
| `QP-CODE-IMPORT-SOURCE-MODULE-ROWS` | Neo4j | 32 | 32 |
| `QP-CODE-IMPORT-TARGET-MODULE-FILES` | Neo4j | 16 | 16 |

Removing any declared contract/case must fail coverage. `coverage.json` tracks 19 legacy families and 109 excluded PG files separately.

## Backend decision rules

**PostgreSQL 18** ([EXPLAIN](https://www.postgresql.org/docs/18/sql-explain.html)):
- Join source facts to active generation and reject tombstones; never treat every owner-ledger row as current.
- Apply scope/repository grants before `LIMIT`; `OR public = true` requires an explicit public-access contract.
- Seek-paginate stably on `(resource_type, uid)`. Bound key batches with declared query counts; filter before grouping; measure real index size and insert/update cost.

**Cypher / Neo4j** (pinned `docker-compose.neo4j.yml`; [Cypher 25 plans](https://neo4j.com/docs/cypher-manual/25/planning-and-tuning/execution-plans/)):
- Legacy `PROFILE` uses `neo4j-queryplan`; paired runs use `neo4j-community` — never mix evidence across profiles; pair base/candidate on the same pinned image.
- Anchor on label + indexed identity; bound all expansions (never `[:CALLS*]`).
- Apply `r.id IN $allowed_repo_ids` to **both** repository aliases before `SKIP`/`LIMIT` (grants in comments, projections, or permissive disjunctions do not constrain reads).
- Pilot parser must consume full accepted grammar (preserving nesting/precedence) and fail closed on unsupported syntax; declare multiplicity before `DISTINCT`.

## Reproducible evidence & rewrite declarations

- Profile (`EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)` / `PROFILE`) on disposable DBs only; time normal queries separately. Never turn unavailable metrics into `0`.
- Artifacts record: emitted bytes, params/hashes, source/base/candidate/harness commits, engine/config, schema/migration/index IDs, dataset version/seed/distribution, oracle expected vs actual, plans/work/raw timings.
- Required edge cases: nulls, duplicates, empty grants/results, inaccessible selectors, current/history mixes, tombstones, skewed scopes, high-degree graphs, large payloads, cursor boundaries, expensive misses.
- Capped cycle enumeration ending with `truncated: true, has_more: false` is a valid partial answer.
- Pair base/candidate on identical workload/config/seed/storage; alternate samples; separate cold (PG cold discards plans only, not buffers) vs warm; do not require exact equality of nondeterministic counters.
- Graph runner checks all 488 request shapes and fails if any request exceeds **3 graph reads** (including repeated identical statements).

**Author-side recalibration (until paired executables land):** intentional rewrites declare exact paths + issue + reason; base-vs-candidate diff must equal the declared set exactly or fail closed:
- Graph readers: `methodologyCommittedRewriteDeclaration` (`go/internal/query/methodology_identity_test.go`).
- PG readers: `methodologyCommittedPostgresReaderRewriteDeclaration` (`go/internal/query/methodology_postgres_rewrite_declaration_test.go`; migrations pin stays strict).
- Existing graph schema: `methodologyCommittedSchemaDeclaration` (`go/internal/query/methodology_schema_declaration_test.go`, `go/internal/graph/schema*.go`; new files need no declaration; deletions fail closed on inventory; `TestMethodologySchemaDeclarationGate` holds RED/GREEN arms).
- **Mutual exclusion:** schema and reader declarations cannot both be active in one PR.

## Enforcement stages & regressions

- **Before commit:** `bash scripts/verify-query-methodology.sh --static` (worktree == staged index; contracts/parser/source binding).
- **Before push / PR CI:** `query-plan-regression` in `make pre-pr` and blocking `verify-contracts` (disposable PG + Neo4j, clean committed checkout, frozen `identity.json` with `candidate`/`target`/`base`). `scripts/test-verify-query-methodology.sh` tests missing output, failed producers, and selectors.
- **Dedicated CI roots:** 10 methodology files (`dedicated_ci` under `query-methodology`: 7 helpers + PG, Neo4j graph, MCP roots); every root must emit Go JSON run + PASS (zero matches/skips fail even on exit 0).
- **Scale job:** manual `methodology scale (neo4j)` (4 workers, 20 req/op, 3 samples) validates GET/POST/MCP oracle results; does not replace NornicDB checks.
- **Regressions:** #7335 (Neo4j has no `UnboundedExpand` — inspect expansion details & parsed text); #6794 (latency alone misses work increases — keep PG buffer budgets); **HTTP 200 != MCP tool success**; retain planted RED/GREEN checks (removed scope filter, missing index, unbounded traversal, missing artifact, stale identity, omitted case).
