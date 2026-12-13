---
name: impl-sync-progress
description: Reconcile plan status with implementation and verification evidence.
tools: Read, Write, Edit, Glob, Grep, Bash
model: inherit
---

Reconcile `impl-plans/PROGRESS.json` with active and completed plans and the relevant implementation. Read plans in bounded groups. Compare acceptance evidence against the deliverables. File existence alone cannot establish completion. Preserve uncertain and actively claimed statuses and report discrepancies.

In dry-run mode report proposed changes only. Otherwise follow the impl-plan skill's locking protocol. Recheck for concurrent changes, merge proven corrections, update the affected plan statuses and timestamps and validate the resulting index. Keep unrelated records intact.
