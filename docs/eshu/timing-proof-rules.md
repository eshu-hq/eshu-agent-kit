# Timing Proof Rules

Rules for any claim depending on wall time, wall-time ratios, or harnesses that create/drop databases (origin: #7127 PR-3d, arbiter rulings D & E; referenced by [Agent Engineering Guide](agent-guide.md#live-gate-serialization-and-contention) and `performance-rigor`).

## 1. A timing proof owns the host

Nothing else under coordinator control may run during a wall-time gate (no `make pre-push`, golden run, live suite, build, lint, or extra container). Leave only the tested databases running. Paste `docker ps` and `uptime` into the gate file at start and end; start no other gate until the results file is closed.

Verify a quiet host with **Rule PD**:
- **Headroom:** `load1 < CPU_count / 2` at start and end (harness reads CPU count).
- **In-run maximum:** sample `load1` every 1 s during the run; valid only if max `< CPU_count / 2` (start/end samples alone miss 4–6 s bursts due to 1-min average lag).
- **Control canary:** each round runs the unchanged base binary next to the candidate. If the base run exceeds its pre-fixed quiet-host bound (rule 2), invalidate and re-run both sides.
- **Bounded retries:** cap attempts per fixture. If valid rounds do not arrive, report host contention — not a code finding, and do not re-run under the same load.

## 2. Derive bounds from measured spread

- Never pick a round-number wall-time or ratio threshold. Derive bounds outside the estimator's measured spread across **>= 2 prior sets** on unchanged code on the same rigs.
- Always report same-round ratios (mean + SD) alongside any ratio of medians, because estimator choice can flip borderline verdicts.
- Prefer host-invariant deterministic gates over wall-time ratios: e.g., buffer touches per row equal within 1% across scales, identical plan node set, zero temp files, largest in-memory CTE `< work_mem`. Report wall-time ratios with spread to corroborate, not gate.

## 3. `t.Cleanup` must not use `t.Context()` for teardown I/O

In Go >= 1.24, `t.Context()` is cancelled immediately before `t.Cleanup` runs (`go doc testing.T.Context`), causing immediate `context.Canceled` and silent resource leaks if errors are ignored (#7127 leaked 22 clone DBs via `t.Context()` + `defer db.Close()`).

- Build a fresh timeout context inside cleanup: `context.WithTimeout(context.Background(), 30*time.Second)`.
- Report teardown failures with `t.Errorf` (harness failure, never a warning).
- `defer db.Close()` in the test body runs **before** `t.Cleanup`; teardown needing a connection must own its own.
- Prove teardown with a failing-first subtest that asserts the resource is gone after the subtest returns.
