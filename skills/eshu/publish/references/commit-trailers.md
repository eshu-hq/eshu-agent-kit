# Commit trailers

## Dirgate-Growth

When a commit grows a Go package directory past `max(40, base non-test .go count)` (or repairs unwaived concurrent growth), add one trailer per affected directory in the **commit message** (not the PR body):

```text
Dirgate-Growth: <dir-relative-to-go> +<exact-delta> #<splitting-issue> <reason>
```

Never edit `go/cmd/dirgate/baseline-cap.tsv` or `baseline-naming.tsv`, and never start another commit-message line with `Dirgate-Growth:`. Full rules, delta math, and repair steps: `docs/public/reference/local-testing/dirgate-growth-trailer.md`.
