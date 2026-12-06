---
paths:
  - "**/postgres/**"
  - "**/migrations/*.sql"
---

# Postgres, schema, and queue state

**Load `postgres-rigor`.** Add `concurrency-deadlock-rigor` when changing
claim, lease, retry, or queue-ordering behavior.

Add repo-local Eshu paths from `templates/repo-overlay/eshu-adapter.md`.
