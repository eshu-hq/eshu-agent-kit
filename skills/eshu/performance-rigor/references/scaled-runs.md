# Scaled And Remote Performance Runs

Every scaled or remote evidence run emits an operator-local manifest following [run-manifest.md](run-manifest.md). Never publish hostnames, IPs, users, key paths, checkout paths, or secret-bearing DSNs.

## Resource-Qualified Claims

An absolute wall-clock target applies only when `reference_profile` names the accepted profile, `absolute_target_applicable` is `true`, and `environment.resource_envelope` is comparable (a free-form `hardware_class` or `machine_profile.display_name` alone is insufficient because CPU generation, throttling, storage latency, virtualization, or container limits skew wall time).

- Smaller contributor machines can prove correctness and same-machine relative before/after deltas; mark them non-comparable to the reference profile and never classify a missed reference-profile target as a product regression. Never publish a minimum hardware recommendation from a single machine.
- Capture phase-tagged per-service usage (`resources.service_usage_summary` + host pressure) across the whole run — a final `docker stats` snapshot misses peaks and cannot attribute pressure to a phase.
- Configured `compose_service_limits` are comparability **inputs** (must match); observed `service_usage_summary` is an **outcome** (report before/after deltas; missing usage leaves capacity claims incomplete).

## Remote Preflight

Refresh Git truth before reading merged skills, evidence, or code (`git fetch origin && git merge-base --is-ancestor <merge-commit> origin/main`). Remote source must come from a pushed, reviewed Git branch — never `rsync` or copy an unreviewed worktree.

Before launch, verify every manifest identity/input field (`code`, `backend`, `environment`, `topology`, `workload`, and controller terminal condition). Bind evidence to exact source hash, image digest, corpus, and harness hash — a stale image or runner invalidates the run. Stop before launch if topology or profile differs from baseline without an explicit experimental reason.

## Milestones And Comparability Gate

Capture each milestone in `run-manifest.md`'s `milestones_seconds` separately; never compare `queue_terminal` against `bootstrap_exit` or `representative_query_success`. Render durations as exact seconds plus human value (`1205.924s (20m05.924s)`).

Before computing a speedup, confirm old and new manifests agree on `start_event`, `terminal_event`, corpus/cardinality, Eshu profile, backend image/platform, topology/services, `effective_knobs`, clean/warm volumes, `resource_envelope`, `compose_service_limits`, `absolute_target_applicable`, and terminal `truth` counts. If any load-bearing field differs, label the end-to-end comparison non-comparable (compare only identical sub-phases with an explicit caveat, or rerun the baseline). Never hide setup time on one side.

## Stop Conditions

- Stop and profile if a healthy run regresses by >10% or >60 seconds.
- Stop at the declared time box unless bounded, observable progress continues toward an operator-scale terminal proof; never set a time box shorter than the measured cold-start floor.
- Do not merge a local-path win as an end-to-end target win when the target was missed.
- Run the full corpus at most once per proven candidate unless a comparability or proof failure requires a rerun.

## Baseline Promotion

Keep one accepted operator-local manifest per proof profile. Promote a replacement only when the worktree/commit is clean, metric boundaries and topology are explicit, the queue is non-empty and fully succeeded with zero failed/dead-letter work, readiness truth is terminal, and API/MCP/index/representative readbacks pass. A truthful baseline may still classify the target as missed. Retain the prior baseline until promotion succeeds; artifact-backed terminal counts override earlier controller summaries if post-drain work reopens the queue.

## Retention Modes

Declare one mode in the manifest using a unique issue/run Compose project label (act only on that label; never broad-prune):

- `stop-and-preserve`: stop containers/workers while keeping labeled volumes for review follow-up (does not waive eventual cleanup).
- `keep-live`: only when the user explicitly requests an interactive stack.
- `destroy`: remove labeled containers, volumes, networks, controllers, and temporary credentials after merge or final disposition.

## Evidence Carry-Forward After Rebase

A remote result may carry forward across a base-only rebase only when old and new commits share identical stable patch IDs and the incoming base diff does not touch measured runtime, schema, topology, fixtures, or proof harness. Record both commits and `stable_patch_id`. Carry-forward never waives `make pre-push`, `code-review` waiver/review notes, or targeted local proof on the rebased head.
