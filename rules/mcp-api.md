---
paths:
  - "**/mcp/**"
  - "**/openapi*"
  - "**/http-api.md"
---

# MCP tools and the HTTP query surface

**Load `mcp-call-rigor`** for the 3-tier tool-routing rule (`rg`/`read_file`,
local SQLite stdio `eshu local mcp`, and hosted HTTP `POST /mcp/message`),
call budgets, and the `{data, truth, error}` envelope. Add
`cypher-query-rigor` when the handler issues graph reads.

Keep OpenAPI, handler tests, and the HTTP API reference in lockstep; add
repo-local Eshu paths (including local SQLite code-graph files) from
`templates/repo-overlay/eshu-adapter.md`.
