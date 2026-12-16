---
name: diagnostic-rigor
description: "Use when investigating an unknown Eshu failure, reducer/projector bug (internal/reducer/, internal/projector/), queue stall, backend slowness, flaky test/gate, or wrong API/MCP answer. Establishes cause from evidence before edits."
---

# Diagnostic Rigor

Scope: this is the `eshu` layer of the kit. Relative `docs/` paths, `eshu-*` skill names (all renamed by now; see `skills/registry.md`), and eshu repo tooling resolve in the consuming repo checkout (see `skills/registry.md`).

This skill owns causal diagnosis and observability. Use
[performance-rigor](../performance-rigor/SKILL.md) for optimization,
benchmark design, or any latency, throughput, resource, or wall-time claim.
Ordinary passing test runs do not require this diagnostic workflow.

## Establish The Cause

1. **Read contracts and bind run identity.** Read the relevant runtime contracts
   and active ADR before changing behavior. Bind proof to exact source,
   binary/image digest, retained-data and harness/browser runner identity. A
   stale artifact invalidates a final claim. Never source Compose env files as
   shell programs; pass required variables explicitly without leaking secrets
   into logs or tracked evidence. Done when source SHA and running image/service
   identity are recorded:

   ```bash
   git rev-parse HEAD
   docker compose ps --format json
   ```

2. **Start from raw failing evidence.** Start from the failing run's logs,
   state, and artifacts. Attach each causal claim to an observation; label
   unproven causes as hypotheses whenever repeated. Give an independent
   investigator the symptom and raw evidence, not a cause to confirm. For
   intermittent behavior, report a measured occurrence rate rather than treating
   one passing sample as proof. Done when each candidate cause links to raw
   observed output or is explicitly marked as a hypothesis.

3. **Test one narrow hypothesis.** Form a narrow hypothesis and add telemetry if
   existing signals cannot test it. When asking why existing code behaves a
   certain way, answer from git and PR history rather than rationalizing the
   code (see [explain](../../core/explain/SKILL.md)). Use focused local proof;
   rebuild production binaries before runtime validation. Preserve correctness,
   bounded runtime cost, and intended concurrent behavior. A
   performance-sensitive change needs the impact declaration and applicable
   proof from [performance-rigor](../performance-rigor/SKILL.md) before
   implementation; this skill does not define a second proof ladder. Done when
   a rebuilt local reproduction confirms or rejects the hypothesis.
4. **Break loops, step back to delete complexity, and fix root causes.**
   - **2x Repeat-Fix Escalation (mandatory before editing a hot query, queue, or
     backfill file):** run `git log --oneline --since='30 days ago' -n 10 -- <file>`.
     If the surface was already patched for performance, contention, or stalls
     **2+ times in the last 30 days**, stop patching the symptom and run
     [architect](../../core/architect/SKILL.md) +
     [correct](../../core/correct/SKILL.md) to propose a Level-1 structural
     simplification or deletion instead of another tactical workaround.
   - **Attack the premise (2-fail circuit breaker):** when two or more fixes
     sharing one assumption fail the same gate, stop before attempt #3. Write
     down the shared premise in one sentence, inspect the failure
     *distribution* (not just magnitude), and design a direct observation that
     falsifies that premise before editing again.
   - **Guard only legitimate states:** a nil check, clamp, fallback, or retry is
     a fix only when the state it handles is legitimate. Guarding an impossible
     state hides the bug — trace back to the first wrong decision and fix the
     producer.
   - **Leave an always-on signal:** if root-causing took a deep dig, propose a
     cheap always-on metric or log field (`telemetry-coverage-discipline`) that
     would have surfaced the defect immediately. Done when the root producer is
     fixed and any needed signal is recorded.

## Read The Relevant Procedure

- For reducer, queue, projector, or backend slowness, read
  [runtime-attribution.md](references/runtime-attribution.md). Separate waiting,
  handler work, graph writes, fact loads, conflict/readiness blocking, host
  pressure, ambient backend work, and stale setup before tuning.
- For dashboard/API/MCP failures, read
  [api-mcp-validation.md](references/api-mcp-validation.md). Scope first, require
  limits/timeouts and explicit truncation, inspect truth envelopes, and prove
  response ownership. Do not repeat an unbounded slow or hung call.
- For intermittent tests or live-gate failures, read
  [gate-contention.md](references/gate-contention.md). Check resource contention
  first and serialize heavy gates across the shared host without killing peers.
- For remote/scaled diagnostics, read the performance skill's
  [scaled-run procedure](../performance-rigor/references/scaled-runs.md)
  and [run manifest](../performance-rigor/references/run-manifest.md).
  Enable pprof and capture the effective container environment before
  interpreting slowness; machine-specific connection details stay operator-local.

Use Go, Postgres, Cypher, concurrency, or correlation skills for those changed
surfaces. Worker/lease/claim rewrites require independent concurrency proof;
row-set equivalence does not establish lock or lease safety. Transport-cause
diagnosis has one owner: this skill's cause ladder
(references/api-mcp-validation.md for MCP failures). `mcp-call-rigor` owns
call shape;
point there for envelope and route-mount rules instead of duplicating them.

## Record The Result

State the established cause, evidence, remaining uncertainty, and next action.
Distinguish diagnostic visibility, correctness, handler work, scheduling, and
end-to-end improvements; a diagnostic result need not claim a speedup. Record
rejected hypotheses to avoid repeating them.

For runtime evidence updates and hot-path PRs, read
[performance evidence](../performance-rigor/references/evidence.md) for
tracked markers, commands, and ADR fields. Root-cause notes carry
`Root-Cause Evidence:` naming the establishing observation. A gate verifies that
evidence exists, not that the causal reasoning is sound. Follow the root review
and promotion workflow when implementing the diagnosed fix.
