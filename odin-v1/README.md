# @ign-var:PROJECT_NAME={current_dir}@

Proof-driven Odin starter for macOS with Xcode command line tools and mise.
Run from the project root. Review the configuration before trusting it.

Install a Raven binary with Veil support (revision `ebbf1cc` or newer)
before setting up the project. Put it on PATH, or set `RAVEN_BIN` to its absolute
path. To build it yourself, use a separate checkout of
[Raven](https://github.com/tacogips/raven/tree/ebbf1cc). Run `odin check cli -vet`
and `odin build cli -o:none -out:/path/to/bin/raven` there with the pinned Odin
toolchain. Choose an output outside `.raven`.

```sh
mise trust
mise install
mise run raven:init
mise exec -- raven veil install   # once per machine
mise run test
mise exec -- raven verify --list
```

The setup task installs the binary in the ignored `bin/` directory, runs
`raven builds prepare`, then runs `raven init` to publish the Odin replay
package. The test task initializes the template's existing source submodule
for native dependency checks. Commit the gitlink and `.gitmodules` when
publishing a generated project's Git repository. The project uses the installed
Raven for formal work.

After setup, `bin/raven` is first on the mise PATH. To upgrade it, run
`RAVEN_BIN=/path/to/new/raven mise run build:cli`. Without that override,
`build:cli` reinstalls the current binary.

Run `mise exec -- raven verify` for formal verification. The inventory shows
the Lean proofs, binding and adapter freshness, Quint model checks and Odin
replays. Set discovery exceptions in `raven.json`. Models are checked with Veil
and need no Java. `raven veil install` takes about 5 GB and is shared by all
projects. To choose its folder, set `[veil] home` in `~/.config/raven/config.toml`.
`mise run test` also runs the native Lean export oracle,
IR extraction smoke checks and failure controls. `mise run test:itf` and
`mise run test:quint` exercise the decoder and typed mutation controls.

## Build output

`raven builds prepare` prepares two local links.
`.raven` points to `~/.builds/raven/<directory>-<hash>/` and
`_apalache-out` points to its `_apalache-out` subdirectory. The hash is
the first 16 hex digits of SHA-256 of the canonical checkout path. Same-name
clones and worktrees have distinct paths. Switching branches in place
reuses the same directory. Set `RAVEN_BUILD_ROOT` before the first run to
choose another parent. The CLI binaries stay in ignored `bin/`.

Set the user policy in `~/.config/raven/config.toml` or, if set,
`$XDG_CONFIG_HOME/raven/config.toml`. For example,

```toml
[build]
build-dir = "~/.builds/raven/{workspace-name}-{workspace-path-hash}"
```

A plain absolute parent directory also works. Raven adds the checkout
name and path hash automatically. Custom leaf patterns must include
`{workspace-path-hash}`. The environment override `RAVEN_BUILD_ROOT`
takes precedence. Run `raven home` at the checkout root for the active output
directory. It follows the existing `.raven` link or uses the existing local
directory. Before setup it reports the configured destination without writing.
A dangling link or file fails the lookup. Before changing HOME, follow the guarded preparation sequence in
[AGENTS.md](AGENTS.md#temporary-files).
Use `raven builds path` to inspect the configured migration destination,
`raven builds prepare` to create links and `raven builds migrate` to move
existing outputs while idle.

With an explicit build directory, a local output directory or a mismatched
link stops preparation before any verification command writes to it. Use
`raven home` and `raven builds path` to inspect the active and configured
directories. When no build policy is set, existing usable checkouts keep
their active location. Stop writers before `mise run builds:migrate`.
Migration refuses to merge existing output trees.

For disposable test binaries use `raven builds run -- PROGRAM [ARG...]`.
The child writes to `RAVEN_RUN_DIR`. Success removes that private directory.
Failures keep it for inspection. Set `RAVEN_KEEP_TEST_SCRATCH=1` to retain a
successful run. A successful `raven quint test` reclaims its verified traces
unless `RAVEN_QUINT_KEEP_ALL=1` is set. To check the same traces twice,
append `--after-replay PROGRAM [ARG...]` to the test command. The program
receives `RAVEN_TRACE_DIR` and must succeed before cleanup. See `raven skill`
for more examples.

The Lean-specific `RAVEN_LEAN_OUT` and `RAVEN_LEAN_OLEAN` settings
still override their respective defaults.

## Odin build output

Use the `odin` mise task for standalone Odin packages. It sends executables,
test binaries, and libraries to `~/.builds/odin/<package>-<path-hash>/`. The hash
uses the first 12 hexadecimal digits of SHA-256 of the resolved absolute
package path. Separate checkouts and same-named packages get separate
directories. Set `ODIN_BUILD_ROOT` to use another root.

Each invocation creates a private `run-*` directory directly under that
hashed directory for `TMPDIR`, `TMP` and `TEMP`. It is removed when the
command returns, including on compiler failure. To locate the checkout's
hashed directory before changing HOME, run `python3 -B scripts/odin_paths.py`.

`python3 -B scripts/odin_paths.py --logical` prints the same directory (same
device and inode) spelled through the configured root, such as
`ODIN_BUILD_ROOT` or `~/.builds/odin`, without resolving symlink aliases or
collapsing `..`. A relative root is anchored at the current directory. Other
flags are rejected, and the command fails if the spelling does not reach the
directory. Capture it after the Raven preflight in AGENTS.md and before
changing HOME, then pass it as one quoted argument to a foreground subprocess
of the existing background runner. Keep the runner's cleanup rules:

```sh
logical=$(python3 -B scripts/odin_paths.py --logical) || exit $?
HOME="$private_home" some-command "$logical" || exit $?
```

```text
mise run odin build replay
mise run odin test path/to/package
mise run odin build path/to/library -build-mode:static
mise run odin build path/to/library -build-mode:shared
```

Use `mise run odin run path/to/package` to run a program, or
`mise run odin -- run path/to/package -- arg1` to pass it an argument.
Odin removes executables from `run` and `test` after they finish unless you pass
`-keep-executable`. Raven verification uses `.raven/` for its integration
outputs and traces.

## From Odin to Quint and Lean

Start with a pure Odin package or an explicit state transition. Use the
compiler check and inspect the reported arithmetic obligations.

```text
raven ir check examples/gate_controller
raven ir obligations examples/gate_controller
raven ir extract-quint examples/gate_controller -o .raven/gate.qnt
raven quint check .raven/gate.qnt
raven ir extract-lean examples/gate_controller -o .raven/Gate.lean
raven lean olean .raven/Gate.lean
```

The extraction is restricted to the supported verification fragment. Keep
independent Quint invariants and Lean proofs in separate files. Use
`raven ir check-quint SOURCE OUTPUT` and `raven ir check-lean SOURCE OUTPUT`
to detect stale generated models. Typechecking generated definitions alone
does not establish a property of your implementation.

### Checked array updates

The advanced fragment supports fixed arrays, slices, concrete generic
instances and restricted mutable borrows. Try the grid example with
checked indexing and arithmetic.

```text
raven ir check --fragment=advanced examples/fixed_arrays
raven ir extract-quint --fragment=advanced examples/fixed_arrays -o .raven/grid.qnt
raven quint check .raven/grid.qnt
raven ir extract-lean --fragment=advanced examples/fixed_arrays -o .raven/Grid.lean
raven lean olean .raven/Grid.lean
```

Quint requires finite bounds for loops and recursion. Check
`raven ir bounds --fragment=advanced PACKAGE` and supply
`--quint-bound PROC=K` where needed. Treat a bound failure as a distinct
outcome and prove the bound separately if the application requires it.

## Quint to Odin

```text
raven quint check specs/counter.qnt
raven quint verify specs/counter.qnt --invariant safe
raven quint refute specs/counter.qnt NAME   # NAME must be violated
raven quint simulate specs/counter.qnt safe 10 30 42
raven quint test specs/counter.qnt safe 10 30 42
```

The last three arguments select trace count, step bound and seed. Each run
prints a fresh directory. Use `raven quint replay PATH.itf.json` to repeat a
trace or `raven quint shrink PATH.itf.json NEW.itf.json` to save the shortest
failing prefix of a deterministic step mismatch. The original stays intact.

The counter saturates at ten and resets to zero. In replay/main.odin, register
callbacks in a quint-odin Model parameterized by your state type. The selector
names a string field of each ITF state. The first operation must be init.
Callbacks consume inputs from the current row. The comparator checks the
independently computed state on every row. Use q.integer for signed 64-bit
integers including ITF #bigint. Other values are raw Odin JSON unions.
Set RAVEN_RUNNER to select another runner package. TLC checks the model.
Replay checks only the sampled executions of the implementation.

## Lean to Odin

```text
raven lean prove proofs/Verified.lean
raven lean bindings --all
raven lean build
raven lean run
```

The example proves an upper bound and preservation below the limit for UInt32
clamp. Odin calls the compiled function after Lean initialization. The ABI
generator accepts raven_ exports with supported fixed-width scalar C types.
Review generated lean-odin/lean.odin when signatures change. Build rejects
stale bindings. Use relative alphanumeric module paths and a single standalone
Lean module. The local executable uses the project library and pinned Lean
runtime. Rebuild after moving the checkout. The proof covers the Lean function.
The host, compiler, FFI and memory management remain trusted.

Regenerate typed replay adapters with `raven quint codegen --all` after editing a model schema.
