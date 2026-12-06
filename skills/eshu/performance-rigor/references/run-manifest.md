# Performance Run Manifest

Use one operator-local JSON manifest per scaled or remote run; never commit it. A committed public aggregate must conform to `specs/scale-benchmark-artifact.v1.yaml` and pass `scripts/verify-scale-benchmark-artifact.sh`. Public issues/PRs may cite only `run_id`, commits, immutable image IDs, non-sensitive profile fields, counts, timings, and the run directory basename.

## Required Shape

```json
{
  "schema_version": 1,
  "run_id": "issue-purpose-YYYYMMDDTHHMMSSZ",
  "experiment": {
    "issue": 0,
    "hypothesis": "bounded statement of the theory",
    "classification": ["phase_wall_clock_win", "target_missed"],
    "primary_metric": "launch_to_api_ready_seconds",
    "start_event": "controller_launch",
    "terminal_event": "api_representative_query_success",
    "target_seconds": 1800,
    "target_contribution": {
      "current_total_seconds": 1869,
      "required_saving_seconds": 69,
      "candidate_stage": "relationship_backfill",
      "candidate_stage_seconds": 555.188,
      "maximum_recoverable_seconds": 555.188,
      "minimum_worthwhile_saving_seconds": 120,
      "expected_saving_seconds": 180,
      "expected_margin_seconds": 111
    }
  },
  "code": {
    "eshu_commit": "full-commit-id",
    "accepted_commit": "merged-equivalent-commit-or-empty",
    "stable_patch_id": "stable-patch-id-or-empty",
    "base_commit": "full-base-commit-id",
    "worktree_clean": true
  },
  "backend": {
    "kind": "nornicdb",
    "commit": "full-backend-commit-or-empty",
    "image_id": "immutable-image-id",
    "platform": "linux/amd64"
  },
  "environment": {
    "hardware_class": "stable-non-sensitive-hardware-class",
    "machine_profile": {
      "category": "cloud_vm",
      "provider": "aws",
      "model": "ec2",
      "instance_type": "provider-instance-type-or-empty",
      "display_name": "AWS EC2 provider-instance-type, 128 GiB"
    },
    "reference_profile": "named-reference-profile-or-empty",
    "absolute_target_applicable": true,
    "resource_envelope": {
      "cpu_architecture": "amd64",
      "logical_cpu_count": 16,
      "memory_bytes": 137438953472,
      "storage_kind": "local-ssd",
      "os_class": "linux",
      "container_cpu_limit": null,
      "container_memory_limit_bytes": null
    }
  },
  "topology": {
    "profile_name": "named-known-good-profile",
    "services": ["postgres", "nornicdb", "bootstrap-index", "api", "mcp"],
    "clean_volumes": true,
    "schema_ready": true,
    "pprof_enabled": true,
    "compose_service_limits": {
      "postgres": {
        "replicas": 1,
        "cpu_limit": null,
        "memory_limit_bytes": null,
        "memory_reservation_bytes": null
      }
    },
    "effective_knobs": {
      "parse_workers": 0,
      "projection_workers": 0,
      "reducer_workers": 0,
      "postgres_max_connections": 0
    }
  },
  "workload": {
    "corpus_id": "stable-corpus-name",
    "repository_count": 0,
    "largest_partition": "non-sensitive-partition-label",
    "input_rows": 0
  },
  "milestones_seconds": {
    "schema_ready": 0,
    "collection_complete": 0,
    "source_local_complete": 0,
    "queue_terminal": 0,
    "shared_materialization_complete": 0,
    "search_ready": 0,
    "post_drain_finalizers_complete": 0,
    "bootstrap_exit": 0,
    "api_ready": 0,
    "mcp_ready": 0,
    "representative_query_success": 0
  },
  "phase_durations_seconds": {
    "collection": 0,
    "relationship_backfill": 0,
    "post_drain_finalization": 0
  },
  "truth": {
    "queue_total": 0,
    "queue_succeeded": 0,
    "queue_failed": 0,
    "queue_dead_letter": 0,
    "repositories": 0,
    "files": 0,
    "entities": 0,
    "search_documents": 0,
    "search_vectors": 0,
    "ready_scopes": 0,
    "pending_scopes": 0
  },
  "readback": {
    "api_health": "pass",
    "mcp_health": "pass",
    "index_status": "pass",
    "representative_api_query": "pass",
    "representative_mcp_query": "pass"
  },
  "resources": {
    "sampling_interval_seconds": 5,
    "compose_service_config_artifact": "compose-service-config.json",
    "compose_service_usage_artifact": "compose-service-usage.jsonl",
    "host_pressure_artifact": "host-pressure.jsonl",
    "service_usage_summary": [
      {
        "service": "postgres",
        "peak_cpu_percent": 72.5,
        "peak_memory_bytes": 2147483648,
        "peak_memory_percent": 1.56,
        "block_read_bytes": 104857600,
        "block_write_bytes": 52428800,
        "restart_count": 0,
        "oom_killed": false
      }
    ],
    "cpu_sample_artifact": "basename-or-empty",
    "io_sample_artifact": "basename-or-empty",
    "pprof_artifacts": []
  },
  "retention": {
    "mode": "stop-and-preserve",
    "compose_project": "issue-run-project",
    "decided_at": "YYYY-MM-DDTHH:MM:SSZ"
  },
  "cleanup": {
    "containers_removed": true,
    "volumes_removed": true,
    "controllers_stopped": true
  },
  "caveats": []
}
```

## Field Rules

- **Unknown vs zero:** Use `null` plus a `caveats` entry for any uncaptured value; `0` means an observed zero. For configured Compose limits, `null` means verified-absent (an unknown limit also uses `null` with a caveat).
- **Commits:** `eshu_commit` produced the evidence; populate `accepted_commit` and `stable_patch_id` only under the rebase carry-forward rule in [scaled-runs.md](scaled-runs.md#evidence-carry-forward-after-rebase).
- **Milestones vs phases:** `milestones_seconds` are elapsed from `start_event`; `phase_durations_seconds` are work inside each phase. Never substitute one for the other.
- **Duration rendering:** Store numeric seconds in JSON; render human reports with both exact seconds and human duration (e.g. `1205.924s (20m05.924s)`).
- **Target contribution, comparability, promotion, and retention:** Follow [SKILL.md](../SKILL.md) (Target Contribution Budget) and [scaled-runs.md](scaled-runs.md) (Resource-Qualified Claims, Comparability Gate, Baseline Promotion, Retention Modes).
