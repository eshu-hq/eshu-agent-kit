# Reducer target tree — dirgate restack rule

The historical reducer restructure plan (#6061) was purged upstream in
`eshu-hq/eshu#11688`. This mirror keeps only the standing dirgate restack rule
referenced by `templates/repo-overlay/eshu-adapter.md`.

## Restack rule (the dirgate ledger trap)

The old committed-ledger trap (`scripts/lib/dirgate-grandfather.tsv` plus a
generated Go mirror) is gone. `go/cmd/dirgate` now derives directory counts from
git on every run against two write-once baselines (`baseline-cap.tsv`,
`baseline-naming.tsv`), so a rebase has no shared ledger row to re-derive:

- A directory needs `w == max(delta_needed, abs_needed)` growth waived, where
  `delta_needed = max(0, h - max(40, b))` guards each merge and
  `abs_needed = max(0, h - max(40, B0) - W)` catches concurrent unwaived growth
  (`b` = base count, `B0` = baseline row, `W` = waivers reachable from base).
  The base is the first parent of the merge ref in CI, and `origin/main` merged
  with `HEAD` for local pre-push.
- Shrinking, swapping, or renaming inside a directory needs no action. Growing a
  directory past `max(40, base count)` requires a `Dirgate-Growth:` trailer in
  the adding commit (syntax in
  [Dirgate-Growth trailer](https://github.com/eshu-hq/eshu/blob/main/docs/public/reference/local-testing/dirgate-growth-trailer.md)).
- Concurrent PRs adding files to the same directory each carry their own `+1`
  trailer against the base they merge onto; if both land unwaived, the second
  push turns red and a one-commit repair PR adds the missing trailer.
