---
name: mcp-call-rigor
description: "Use before calling or editing an Eshu MCP/API tool or handler (internal/mcp/, internal/api/, internal/query/): scope, limit, ordering, timeout, and the {data, truth, error} envelope over tools/call at POST /mcp/message."
---

# MCP Call Rigor

Scope: this is the `eshu` layer of the kit. Relative `docs/` paths, `eshu-*` skill names (all renamed by now; see `skills/registry.md`), and eshu repo tooling (`scripts/`, `specs/`, `make`, `ci-gates`) resolve in the consuming repo checkout (see `skills/registry.md`).

Use this skill before any Eshu MCP/API call that might query the graph, read the
content store, or return a list of results. The goal is a correct answer through
a call shape that is bounded, scoped, and diagnosable.

## Call Contract

Every list or search tool has:

- canonical scope such as `repo_id`, `workload_id`, `service_id`,
  `environment`, or an explicit `scope`
- required or defaulted `limit`
- deterministic ordering (name the `order_by`/sort argument sent)
- server-side timeout or cancellation path (name the timeout value or
  cancel handle sent)
- `truncated` or continuation metadata when more results exist
- structured envelope metadata: `truth.level`, `truth.profile`,
  `truth.freshness.state`, and `error`

Prefer summary/count/handle calls before payload-heavy drilldowns. Don't fetch
large source bodies, relationship expansions, or whole-graph result sets until a
cheap first call proves they are needed.

Add `performance-rigor` when the call is part of a latency benchmark,
scaled read proof, or before/after performance claim.

## Response Shape (truth envelope)

Eshu MCP tool results wrap the payload in a truth envelope: the `tools/call`
result's `structuredContent` (and the JSON in the first text content entry) is
`{data, truth, error}`. The canonical query payload lives under **`data`**
(e.g. `data.repositories`, `data.correlations`, `data.resources`), NOT at the top
level — the `truth`/`error` siblings carry the envelope metadata from the Call
Contract. When parsing or asserting a tool response, read `data`; treating the
envelope as the payload (looking for `repositories` at the top level) is a common
mistake.

The http transport serves JSON-RPC at `POST /mcp/message` **standalone** — no SSE
session is required; `handleHTTPMessage` returns the response synchronously, so a
plain HTTP client can `tools/call` directly. A tool registered in `tools/list`
can still fail with an `isError` result wrapping `HTTP 404` when its route is not
mounted on the MCP server's router — advertised is not the same as servable. Fix
the route (mirror `go/cmd/api/wiring.go` in `go/cmd/mcp-server/wiring.go`); do
not assume a registered tool works. Tools that need a selector take it in
`arguments` (`get_repo_summary` → `repo_name`/`repo_id`;
`list_kubernetes_correlations` → `cluster_id`/`scope_id`/...).

## Local MCP Preflight

Transport-cause diagnosis (stale ports, dead sessions, backend health)
belongs to `diagnostic-rigor` references/api-mcp-validation.md — work that
ladder before blaming Eshu query truth. This preflight covers only the
MCP-specific checks:

1. Confirm the MCP server is visible to the current client session.
2. Confirm the repo is indexed and the response freshness is not `building` or
   `stale`.

If the client ignores repo-local MCP config, use that harness's active MCP
configuration or launch override and verify visibility in the session (see
the harness wiring, not this skill).

## Failure Classification

When a call is slow, hanging, or unexpectedly broad, stop and classify it before
retrying:

- transport mismatch or closed MCP session
- stale local owner ports
- backend health or connection refusal
- missing or broad scope
- query shape or missing index
- payload size or missing pagination
- runtime mode switched onto a slower path

Do not retry the same unbounded call and hope for a better result.

## Design Rules

- Whole-graph defaults are not acceptable when a repo/workload scope is known.
- Expensive tools should expose cheap analysis metadata even when results are
  empty.
- High-volume per-node metadata belongs in content/query paths unless a measured
  indexed graph query needs it.
- Runtime modes with different performance profiles must be explicit opt-in.
- Results should explain truth level without sounding less confident than the
  actual envelope supports.

## Evidence Gate For New Tools

Any change under `go/internal/mcp/**` selects the blocking `mcp-schema-drift`
gate (`specs/ci-gates.v1.yaml`), which diffs the capability/tool surface
against `specs/capability-catalog.v1.yaml`, `specs/capability-matrix.v1.yaml`,
and `specs/surface-inventory.v1.yaml`:

```bash
bash scripts/dev/precommit-go.sh surface
```

A new or renamed tool, or a changed argument/response shape, must update the
matching spec in the same change or this gate fails closed.

When adding or changing an MCP/API tool that introduces graph Cypher, a
graph-backed query handler, broad traversal, queue-backed materialization, or a
new runtime stage, include `Performance Evidence:`, `Benchmark Evidence:`, or
`No-Regression Evidence:` plus `Observability Evidence:` or
`No-Observability-Change:` (exact marker format owned by
telemetry-coverage-discipline — name real `eshu_dp_*` signals; a blank or
invented signal is invalid) in the **PR description** (never in ephemeral repo
files or appended to `go/**/README.md`), and verify locally:

```bash
scripts/verify-performance-evidence.sh --pr-body <pr-body-file>
```

Name the scope, limit, timeout, result cardinality, backend/query shape, and
the metric/span/log/status signal that proves the tool is bounded and
diagnosable.
