---
paths:
  - "docs/**/*.md"
---

# Documentation

Run the docs build for navigation or project-guidance changes:

```bash
uv run --with mkdocs --with mkdocs-material --with pymdown-extensions \
  mkdocs build --strict --clean --config-file docs/mkdocs.yml
```

Cite sections by heading, not line number. Capability, maturity, and support
claims require evidence at the tier asserted.
