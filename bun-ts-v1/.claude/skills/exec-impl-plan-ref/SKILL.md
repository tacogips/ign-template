---
name: exec-impl-plan-ref
description: Use when executing tasks from implementation plans. Provides task selection, parallel execution, progress tracking, and review cycle guidelines.
allowed-tools: Read, Write, Edit, Glob, Grep, Bash, Task, TaskOutput
---

# Execute implementation plans

Use `impl-plans/PROGRESS.json` for selection. Read only the relevant plan sections and their design references. Resolve short names in `impl-plans/active/` and accept existing explicit paths. Use the impl-plan skill's index schema and lock protocol.

- Automatic selection requires a READY phase, a Not Started task and Completed dependencies, including `plan-name:TASK-001` references. Report missing, cyclic or blocked prerequisites. Explicit selection respects dependencies and confines changes to the requested IDs.
- Dry runs are read-only. Before execution the coordinator claims eligible tasks under the index lock, rechecking their status. Release the lock before starting work. Do not take over another worker's in-progress task.
- Group related edits. Parallelize only tasks marked independent with disjoint files and side effects. One implementer verifies the combined result. Use ts-review for requested reviews or high-risk changes. Address concrete findings, with at most three review rounds. Preserve unresolved blockers.
- The executor records task outcomes and evidence in the plan. The coordinator merges status changes under lock, retaining other workers' updates. Complete tasks only when their acceptance criteria pass. Record partial work and blockers, and archive a plan only when all tasks are complete.
