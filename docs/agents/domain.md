# Domain Docs

How the engineering skills should consume this repo's domain documentation when exploring the codebase.

## Before exploring, read these

- **`CONTEXT-MAP.md`** at the repo root: it lists the contexts and points at one `CONTEXT.md` per context (the root `CONTEXT.md` is Orchestrator core). Read each one relevant to the topic.
- **`docs/adr/`**: read ADRs that touch the area you're about to work in. For the password manager context, also check `Sources/<Target>/docs/` for context-scoped decisions.

If any of these files don't exist, **proceed silently**. Don't flag their absence; don't suggest creating them upfront. The `/domain-modeling` skill (reached via `/grill-with-docs` and `/improve-codebase-architecture`) creates them lazily when terms or decisions actually get resolved.

## File structure

Multi-context repo (this one — `CONTEXT-MAP.md` at the root):

```
/
├── CONTEXT-MAP.md                      ← lists the contexts and their seams
├── CONTEXT.md                          ← Orchestrator core
├── docs/adr/                           ← system-wide decisions
└── Sources/
    └── OrchestratorPasswordManager/
        ├── CONTEXT.md
        └── docs/                       ← context-specific decisions
```

A new context gets its own `Sources/<Target>/CONTEXT.md` and an entry in `CONTEXT-MAP.md`.

## Use the glossary's vocabulary

When your output names a domain concept (in an issue title, a refactor proposal, a hypothesis, a test name), use the term as defined in the relevant `CONTEXT.md`. Don't drift to synonyms the glossary explicitly avoids. Never let one context's terminology leak into another (a "Session" in Orchestrator core is a PTY terminal; qualify the word elsewhere).

If the concept you need isn't in the glossary yet, that's a signal: either you're inventing language the project doesn't use (reconsider) or there's a real gap (note it for `/domain-modeling`).

## Flag ADR conflicts

If your output contradicts an existing ADR, surface it explicitly rather than silently overriding:

> _Contradicts ADR-0007 (event-sourced orders), but worth reopening because…_
