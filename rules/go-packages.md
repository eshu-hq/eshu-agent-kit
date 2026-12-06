---
paths:
  - "**/*.go"
---

# Go package work

**Load `golang-engineering`.**

Read the directory's `AGENTS.md` before editing: Claude reads scoped `AGENTS.md`
only when a rule or prompt points at it (Codex resolves them automatically).
Add repo-local Eshu paths from `templates/repo-overlay/eshu-adapter.md`.

Also load when the file touches:

- Cypher, graph reads/writes, indexes: `cypher-query-rigor`
- Postgres SQL, DDL, migrations, queue queries: `postgres-rigor`
- Workers, leases, conflict keys, retries, queue ordering: `concurrency-deadlock-rigor`
- Correlation, materialization, deployment tracing: `correlation-truth`
- MCP or API tool calls, bounded graph-backed queries: `mcp-call-rigor`
- Benchmarks, query/index optimization, throughput: `performance-rigor`
- Fact kinds, payload shapes, schema definitions: `contract-rigor`
