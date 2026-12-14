---
name: raven-quint
description: Specify transitions in Quint and reproduce ITF divergences in Odin.
---

Write the invariant independently of the implementation. Record the operation and
all inputs in the post-state, using op = "init" initially. Check with
`mise exec -- raven-quint check` and `mise run model`. Add typed dispatch callbacks
in replay and compare every observable after initialization and each action.
Never populate actual outputs from expected fields. Run `mise run replay` and
retain the failing ITF path and seed. Use `raven-quint shrink INPUT NEW_FILE` for
deterministic step failures. Replay the shortened file before and after fixing
the implementation and keep it as a regression case.
