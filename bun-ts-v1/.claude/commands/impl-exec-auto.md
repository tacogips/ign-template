---
description: Automatically select and execute parallelizable tasks from implementation plan(s)
argument-hint: "[plan-path] [--dry-run]"
---

Use `$ARGUMENTS` as an optional plan path or short name and optional `--dry-run`. Follow exec-impl-plan-ref. Use impl-exec-auto for read-only selection. Report eligible IDs and blockers. Stop for dry runs or an empty selection.

As coordinator, claim the selected tasks and dispatch impl-exec-specific with their plan paths and IDs. Merge verified results into the index and report newly available tasks.
