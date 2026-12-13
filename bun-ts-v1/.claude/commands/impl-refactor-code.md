---
description: Refactor changed code files - fix duplicates, naming issues, and split large files
argument-hint: "[--base=branch] [--dry-run] [--category=dup|name|split] [--max-lines=800]"
---

Parse `$ARGUMENTS` using these options.

| Option | Description | Default |
|--------|-------------|---------|
| `--base=<branch>` | Base branch to compare against | auto-detect (main/master) |
| `--dry-run` | Show audit findings only, no refactoring | false |
| `--category=<name>` | Focus on specific category | all |
| `--finding=<ids>` | Execute specific findings only | all |
| `--max-lines=<n>` | Line threshold for file split | 800 |

#### Category Options

- `dup` - Duplicate function detection and consolidation
- `name` - Naming issues (typos, unclear names, conventions)
- `split` - Large file splitting
- `all` - All categories (default)

Run `impl-refactor-code-audit` for the selected scope. Present findings with IDs, affected paths, risks and proposed changes. Stop on `--dry-run`, cancellation or no actionable findings. Confirm the selection before applying changes unless already explicitly approved. Pass only approved findings to `impl-refactor-code-orchestrator`. Report verified changes, skipped findings and unresolved risks.
