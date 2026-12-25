---
name: odin-coding
description: Implement, build and test Odin packages with mise and Raven.
---

Start with `mise install` in a trusted checkout. Run `mise exec -- odin check src`
and `mise exec -- odin check replay` for fast feedback. Use `mise run build` for the
linked application. Keep transitions in a package independent of IO. Choose fixed
integer widths at the FFI boundary and document overflow and allocation ownership.
Use defer for owned allocations. Borrowed trace rows expire at the end of replay.
Keep production source files focused and under 1,000 lines: when a file exceeds 1,000 lines,
refactor it into cohesive, responsibility-based files within the same package rather than
splitting arbitrarily, and update any verification or mutant-check paths accordingly.
Compile checks and tests without optimization (`-o:none`). Optimized builds (`-o:speed`)
belong to the release check, benchmarks and shipped binaries: a large package can take
minutes to optimize and seconds without. Run them only when `ODIN_CHECK_RELEASE=1`.
Compile a test binary once and select tests at run time with `-tests:a,b` instead of
compiling again for another `ODIN_TEST_NAMES`. Run independent checks concurrently
with bounded workers, and do not repeat a check that passed on unchanged inputs.
Run `mise run test` before delivery. Report model coverage and proof scope separately.
