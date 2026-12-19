# Architecture Decision Records

This folder holds Architecture Decision Records (ADRs) for Tartelet. An ADR records one decision: the context, the choice, and why that choice was made. The code stays the source of truth for what the app does.

`GLOSSARY.md` at the repo root holds the shared vocabulary. Use those terms in an ADR.

## File names

Number files sequentially:

```
docs/adr/0001-<slug>.md
docs/adr/0002-<slug>.md
```

`<slug>` is a short lowercase hyphenated name, for example `0001-two-macos-seats.md`. Scan this folder for the highest number and add one. Do not reuse or renumber a published ADR.

## Format

Keep each ADR short. Use these three headings:

```md
# {Short title of the decision}

## Context

{What situation forced a choice. Name the constraints and the real alternatives.}

## Decision

{What we chose, in one to three sentences.}

## Consequences

{What becomes easier, harder, or forbidden because of this choice.}
```

Optional: a **Considered Options** section, only when the rejected alternatives are worth remembering.

## When to write one

Write an ADR only when all three are true:

1. The decision is hard to reverse.
2. A later reader would find the choice surprising without the context.
3. There was a real trade-off, and one option was picked for specific reasons.

Skip a decision that is easy to undo, unsurprising, or the only obvious option.

## When a decision changes

Write a new ADR for the new decision. In its Context or Considered Options, say what the earlier ADR chose and why that choice no longer holds. Leave the old file in place so the history stays readable, and note in the old ADR that a later number supersedes it.

## Landing spot

Skills such as `grill-with-docs`, `to-spec`, and `triage` read this folder before proposing work. If a proposal contradicts an ADR, say so and name the ADR rather than silently overriding it.

No ADRs are recorded yet. Add `0001-<slug>.md` when the first decision clears the bar above.
