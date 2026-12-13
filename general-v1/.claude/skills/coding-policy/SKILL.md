---
name: coding-policy
description: Use when writing, reviewing, or refactoring source code or scripts in this general workspace. Provides file-size and modularity rules that apply across languages.
allowed-tools: Read, Grep, Glob
---

# Coding Policy

This skill defines general source-code maintainability rules for this workspace.

## File size

Split touched files of 1000+ lines by responsibility unless the user explicitly excludes that work. Keep public entry points stable.

## Modularity

- Keep files focused on one responsibility.
- Avoid using one catch-all utilities file as a dumping ground.
- Prefer explicit names that reveal the purpose of the extracted module.
