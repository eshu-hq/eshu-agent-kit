# TDD Workflow And Testing Traps

Bug fixes and new behavior follow red-first TDD on production paths (see `SKILL.md` § Behavioral proof).

## Loop

1. Write the smallest failing test on the production path and confirm it fails for the intended reason before editing implementation code.
2. Implement the minimal fix, re-run focused tests, then expand to affected callers and package boundaries.
3. If test sensitivity is uncertain (no red-first run), temporarily mutate the production assertion, confirm the test fails, and `git restore` the file.

## Eshu testing traps

- **`t.Context()` in `t.Cleanup` fails immediately:** `t.Context()` is cancelled *before* `t.Cleanup` runs, so teardown I/O using `t.Context()` fails at once. Use `context.Background()` with its own timeout and report cleanup errors with `t.Errorf`.
- **Teardown connection ownership:** Teardown registered in `t.Cleanup` that needs a DB/backend connection must own that connection — a `defer db.Close()` in the test body runs *before* `t.Cleanup`. See `docs/internal/timing-proof-rules.md` (kit mirror: `docs/eshu/timing-proof-rules.md`).
- **Build-tag blindness:** `go test ./...` silently skips files behind unmet `//go:build` tags. Verify tagged tests run with explicit `-tags` and `go test -list '.*'`.
- **Assertions:** Assert observable contracts (`errors.Is`/`errors.As`, return values, durable state) rather than internal call order or fragile mocks; pair negative ("never happens") cases with a positive case.
