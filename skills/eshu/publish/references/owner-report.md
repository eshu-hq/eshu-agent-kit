# Owner report

The owner follows many sessions at once and wants plain spoken updates they can act on immediately without decoding jargon or opening extra files for routine status checks.

## Plain-chat default (ketchup style)

Use the portable [ketchup](../../../core/ketchup/SKILL.md) format directly in chat for status updates, catch-ups, and decision requests — do not duplicate its structure here.

## Optional HTML page (large comparisons or on request)

Use the standalone HTML page only when the owner asks for it or when a multi-lane comparison needs rich diagrams that do not read cleanly in chat.

1. Copy [the skeleton](owner-report-skeleton.html) to your scratch directory as `show-me-<topic>.html` (never write into the repository).
2. Fill these sections in order and delete any empty section: **Status** (`Done`, `Blocked`, `Needs your decision`, or `Working` + one sentence), **Answer** (2–4 plain sentences), **Decision** (plain call, pick, option costs), **What changed or what we found**, **Evidence** (table with `Proven`, `Inferred`, or `NOT_CHECKED` tags), **NOT_CHECKED**, **Next step**.
3. Open the file (`open <file>` on macOS, or paste Mermaid inline when headless) and send 2–4 plain lines in chat with the state and file path.

## Eshu-specific rules (both chat and HTML)

- Answer "plainly state it", "what you need from me", and "what is the recommendation" first.
- For status requests, name every lane/session, its state, why it holds, and its next step; never say "nothing is blocked" without naming what each lane waits for.
- Quote artifacts verbatim when claiming what an issue/PR says, and quote the owner's request before saying "as you asked".
- Use GitHub PR and issue numbers the owner can open.
- Keep pod IDs, image digests, entity IDs, and credentials out of the report.
- When asking peer sessions to report to the owner, point them at this file instead of copying its rules.
