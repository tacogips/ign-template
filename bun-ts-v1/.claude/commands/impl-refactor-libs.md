---
description: Find redundant custom implementations and replace them with well-known libraries
argument-hint: "[--scope=path] [--dry-run] [--category=name]"
---

Parse `$ARGUMENTS` using these options.

| Option | Description | Default |
|--------|-------------|---------|
| `--scope=<path>` | Directory or pattern to audit | `src/` |
| `--dry-run` | Show audit findings only, no replacements | false |
| `--category=<name>` | Focus on specific category | all |
| `--finding=<ids>` | Execute specific findings only | all |

#### Category Options

- `error-handling` - Result types, error utilities
- `validation` - Validation logic, schemas
- `utilities` - Debounce, throttle, deep clone, etc.
- `date-time` - Date formatting, parsing
- `async` - Promise utilities, retry logic
- `id-gen` - ID/UUID generation
- `all` - All categories (default)

Run `impl-refactor-libs-audit` for the selected scope. Present findings with IDs, affected paths, risks and proposed changes. Stop on `--dry-run`, cancellation or no actionable findings. Confirm the selection before applying changes unless already explicitly approved. Pass only approved findings to `impl-refactor-libs-orchestrator`. Report verified changes, skipped findings and unresolved risks.
