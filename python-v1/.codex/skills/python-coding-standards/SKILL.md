---
name: python-coding-standards
description: Use when writing, reviewing, or refactoring Python code. Provides typing, module layout, error handling, testing, and uv-based workflow guidance.
allowed-tools: Read, Grep, Glob
---

# Python Coding Standards

Python conventions for this project. Apply when writing, reviewing, or refactoring Python code.

## File size

Split touched files of 1000+ lines by responsibility unless the user explicitly excludes that work. Keep public entry points stable.

## Project Layout

- Keep application code under `src/@ign-var:PACKAGE_NAME@/`
- Keep tests under `tests/`
- Use `__main__.py` only as a thin entry point
- Put reusable logic in importable modules instead of inline CLI code

## Code Style

- Prefer `pathlib.Path` over raw path strings
- Prefer dataclasses or small classes only when they simplify state management
- Raise specific exceptions when failure needs to propagate
- Return simple value objects instead of overloaded tuples
- Keep side effects near the CLI boundary

## Typing

- Add return types to public functions
- Use concrete collection types where practical
- Prefer `str | None` style syntax for optional values
- Avoid `Any` unless a boundary genuinely requires it

## Testing

- Add or update tests for behavior changes
- Cover both success and failure paths for CLI-facing logic
- Prefer readable fixtures over heavy indirection
