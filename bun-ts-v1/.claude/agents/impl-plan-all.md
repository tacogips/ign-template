---
name: impl-plan-all
description: Plan multiple features and validate the combined dependency index.
tools: Read, Write, Edit, Glob, Grep, Bash, Task, TaskOutput
model: inherit
skills: impl-plan
---

Map the selected design sections to existing plans and missing deliverables. Honor scope, exclusions and output paths. Skip existing plans unless `--force` requests regeneration. Preserve recorded progress. In dry-run mode return the mapping without writing.

Use impl-plan guidance for each plan. Independent drafts may proceed concurrently. Serialize updates to the README and PROGRESS.json, validate phase assignments, task IDs, cross-plan prerequisites and cycles, then report created, updated and blocked plans.
