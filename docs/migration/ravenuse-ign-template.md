# Raven verification in odin-v1

The starter uses the installed Raven CLI for formal work. The tested revision
is `2b50b16`. The source submodule stays at its existing revision for the
template's native unit and dependency checks. Its CLI predates project
verification. Bootstrap installs the executable in `bin/`, prepares build
storage with `raven builds prepare`, and publishes the replay imports with
`raven init`. The source checkout task only initializes the gitlink.

| Earlier check or helper | Current coverage |
| --- | --- |
| Python placement, migration and path lookup | `raven builds prepare`, `raven builds migrate`, `raven builds path`, and `raven home`. The generated-project tests exercise isolation, conflicts and the native command contract. |
| Copied placement test suite | Raven tests the placement implementation upstream. The template keeps a generated-project smoke test for link preservation on repeated preparation. |
| Starter `verify`, `model`, and TLC lines in `test:quint` | `check specs/counter.qnt` and `check specs/kv_lease.qnt` in `raven verify --list`. |
| Starter `replay` | `model specs/counter.qnt (simulate 10x30)` and `replay replay (specs/counter.qnt)`. The seed stays 42. |
| Lean proof and ABI freshness | `proof proofs/Verified.lean` and `bindings lean-odin/lean.odin`. The native export oracle still runs through `raven lean run`. |
| Positive typed adapter freshness | The two `codegen` entries for the counter and lease manifests. The negative and tamper cases stay in `test:quint`. |
| Typed replay and regression fixtures | The typed counter and lease `replay` entries include checked-in traces. `test:quint` still replays the original seed-7 trace sets on clean and mutated builds and checks reduced traces. |
| Strict decoder integrations | `model specs/itf_showcase.qnt` and `replay tests/itf`. `test:itf` retains the decoder unit tests, malformed inputs and the tampered trace. |
| Python shrink invocations | `raven quint shrink TRACE OUTPUT --runner RUNNER`; mismatch, passing-trace and crashing-runner expectations remain in the test drivers. |

The focused mise entry points remain available. `test` depends on
`verify:formal` and still runs the extraction smoke checks for the gate and
array examples, the memory and dependency checks, and the starter negative
controls. It runs the native Lean export oracle separately from the proofs.

The tracked-tree deletion rule keeps the six upstream gate and rate-limiter
fixtures and the project-local `raven:spec` package in place. Raven gives the
local package precedence when it resolves the advanced fragment's collection.
The manifest names each fixture missing its original runner. The gitlink setup stays in use
from the checkout task and the repository's generated-project tests. The
gate-controller and fixed-array sources feed extraction checks, and the
counter and lease examples feed replays and typed mutation tests.

## Testing the template repository

The root `verify:formal` and `test-odin` tasks generate projects and need a
Raven with project verification. They must not depend on what the host has
installed. The root `raven:cli` task builds the tested revision without
optimization into the ignored mise cache, outside any `.raven`. Both test
tasks depend on it and pass its absolute path as `RAVEN_BIN`. A caller can set
`RAVEN_BIN` to an executable whose help lists `raven verify --list`. The root
tasks always use the explicit binary or the revision-specific cache.

A generated project still requires an installed Raven, because its source pin
predates project verification. Moving that pin is a separate owner decision.
After it moves, the project can build its first binary from `vendor/raven/cli`.

## Gekko gaps

This template has no Gekko API dependencies. The supplied Raven design identifies
the old setup script, starter examples, counter model, regression fixtures and
verification orchestration as duplication shared by Emaki and Bukko.
