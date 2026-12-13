---
name: tauri-lint-verify
description: Select the appropriate mise verification task for Tauri frontend, backend or shared changes.
---

# Tauri verification

Choose one scope after integrating the edits. Report checks blocked by missing tools or platform support.

- Frontend only — `mise run lint-ts` covers Biome and TypeScript.
- Backend only — use `fmt-check`, `lint-rust`, `check-rust` and `test-rust` through mise.
- Both layers or shared configuration — `mise run verify` includes both sets of checks.
- Lint-only requests — `mise run lint` covers both layers.
