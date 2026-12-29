# Templates

Keep sections concise even in leaf packages; retain each README heading with a brief note when a section does not apply (e.g. `None.` under Telemetry).

## README.md template

```markdown
# <Package Title>

## Purpose

<One paragraph: what this package owns and why it exists.>

## Ownership boundary

<What this package owns, and what it explicitly does not.>

## Exported surface

- `<TypeOrFunc>` — <one-line role>

See `doc.go` for the full godoc contract.

## Dependencies

- `<go/internal/...>` — <why this package depends on it>

## Telemetry

- Bootstrap: `github.com/eshu-hq/eshu-sdk/otel` (`BootstrapService` or `BootstrapCollector`) or `go/internal/telemetry`
- Metrics: `<prefix>_<name>_*` — <when emitted>
- Spans: `<SpanName>` — <when started>
- Logs: `telemetrycontract.NewLogger`, scope `<scope>`, phase `<phase>`

## Gotchas / invariants

- <one bullet per non-obvious rule>

## Related docs

- Satellite repos: `docs/reference/telemetry.md` (linked from root `README.md`)
- `eshu` core: `docs/public/reference/telemetry/index.md` or `docs/public/<page>.md`
- Design rationale (if one exists): `docs/internal/design/<file>.md`
```

## doc.go template

```go
// Package <name> <one-sentence summary>.
//
// <Contract: guarantees, failure modes, invariants. Reference the spec, ADR,
// or behavior contract this package implements.>
package <name>
```

## Anti-patterns to reject

- README that is just an alphabetized list of file names (files change; describe the surface, not the directory listing).
- `doc.go` whose comment is only `// Package x.` with nothing else.
- Duplicating the same paragraph in both `README.md` and `doc.go` — link instead.
- Repeating every exported identifier's godoc comment in `README.md`; reserve the README for context godoc cannot carry.
- Filler adjectives ("robust", "powerful", "comprehensive") — cut every one.
