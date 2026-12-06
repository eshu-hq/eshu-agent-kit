# Orchestration, PR, And CI Discipline

> Kit extract of `eshu/AGENTS.md` § Orchestration, PR, And CI Discipline.
> Hook-enforced guards live in [hooks/README.md](../../hooks/README.md); merge
> and CI rules live in [When a PR may merge](agent-git-hygiene.md#when-a-pr-may-merge).

- **Subagent dispatch:** Use bounded subagents/workflows for two or more
  independent lanes (or record why inline is right); keep single-lane work
  inline (overrides Muse's inline default). Pick tiers from
  [Agent Orchestration Model](agent-orchestration.md#roles-models-and-tools);
  subagents never downgrade their model, and leaf roles do not dispatch.
- **Promotion ownership:** Only the coordinator runs `make pre-push` (once,
  before push) or `make pre-pr`/`pre-pr-full`. Subagents run focused tests and
  registry-selected static gates ([contention](agent-guide.md#live-gate-serialization-and-contention)).
- **Before coding:** Check open/merged PRs (`gh pr list --state all --search <issue>`)
  for duplicate work and isolate formatter drift in its own commit
  ([guards](agent-guide.md#duplicate-work-and-formatter-drift-guards)).
- **PR and issue bookkeeping:** Arm the CI watcher after `gh pr create`
  (`session-lifecycle` babysit-prs), label new issues and link their epic
  (`issue-driver`), and comment on `#N` with remaining work when `Refs #N`
  leaves an issue open.
- **Merge-ready bar:** PR title and body must match the final diff with
  before/after evidence (derivable-figure P3 exception in
  [merge-bar.md](../../skills/eshu/code-review/references/merge-bar.md#derivable-figures));
  close CI and review threads per [When a PR may merge](agent-git-hygiene.md#when-a-pr-may-merge)
  and `resolve-review-threads`.
