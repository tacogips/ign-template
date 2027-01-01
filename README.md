# ign-template

A template repository for [ign](https://github.com/tacogips/ign), a CLI tool for project scaffolding through template-based code generation.

## What is ign?

ign is a CLI tool for initializing projects from templates. It downloads templates from GitHub repositories and generates new projects through variable substitution with a simple single-command workflow.

For detailed usage, installation instructions, and command reference, see the [ign README](https://github.com/tacogips/ign#readme).

## Quick Start

```bash
# Install the tools declared by this repository
mise install

# Use this template
ign checkout github.com/tacogips/ign-template/go-v1 ./my-project
```

## Available Templates

| Template | Description |
|----------|-------------|
| `go-v1` | Go project with mise configuration, Claude Code configuration |
| `general-v1` | General investigation workspace with browser tooling and reusable agent skills |
| `ios-app-v1` | SwiftUI iOS app with SwiftPM modules, Xcode project wrapper, simulator checks, and iOS archive/export helpers |
| `odin-v1` | Odin with mise, Raven, Quint model checking and Lean 4 native proofs |
| `python-v1` | Modern Python project with uv, src layout, Ruff, and pytest |
| `swift-v1` | SwiftPM project with mise, optional [Xcode app signing](swift-v1/verification/cli-signing.md), Homebrew formula and macOS Cask release support |
| `tauri-v1` | Tauri desktop app with Bun, Vite, TypeScript, Rust, and mise configuration |

Runtime defaults are pinned to Go `1.27.3`, Node.js `24.22.1`, Bun `1.4.4`,
and uv `0.13.6`. The Go template shares its `GO_VERSION` default between
`go.mod`, mise, and template metadata. Override it only with a release that
includes the required security fixes.

## Using Templates

```bash
# From GitHub
ign checkout github.com/tacogips/ign-template/go-v1
ign checkout github.com/tacogips/ign-template/general-v1
ign checkout github.com/tacogips/ign-template/ios-app-v1
ign checkout github.com/tacogips/ign-template/python-v1
ign checkout github.com/tacogips/ign-template/swift-v1
ign checkout github.com/tacogips/ign-template/tauri-v1

# With output directory
ign checkout github.com/tacogips/ign-template/go-v1 ./my-project
ign checkout github.com/tacogips/ign-template/general-v1 ./my-investigation
ign checkout github.com/tacogips/ign-template/ios-app-v1 ./my-ios-app
ign checkout github.com/tacogips/ign-template/python-v1 ./my-python-project
ign checkout github.com/tacogips/ign-template/odin-v1 ./my-odin-project
ign checkout github.com/tacogips/ign-template/swift-v1 ./my-swift-project
ign checkout github.com/tacogips/ign-template/tauri-v1 ./my-tauri-app

# Preview without writing files
ign checkout github.com/tacogips/ign-template/go-v1 --dry-run
ign checkout github.com/tacogips/ign-template/general-v1 --dry-run
ign checkout github.com/tacogips/ign-template/ios-app-v1 --dry-run
ign checkout github.com/tacogips/ign-template/python-v1 --dry-run
ign checkout github.com/tacogips/ign-template/swift-v1 --dry-run
ign checkout github.com/tacogips/ign-template/tauri-v1 --dry-run
```

For a generated Odin project, run `mise run raven:init`. It can build the
Raven revision pinned in the project's `mise.toml` or install an executable
supplied via `RAVEN_BIN`. Use `mise run verify:coverage` to check proofs,
models, bindings and replays. See the [Odin template README](odin-v1/README.md)
for bootstrap and testing.

## Lean 4 Verification

Every generated project declares Lean 4.36.0 and Lake in mise. Enable the
project's `.envrc` with direnv before installing to keep mise's toolchain
storage under the project's `.mise/` directory.

```bash
# Install and run Lean without installing the application's other tools.
mise install github:leanprover/lean4
mise run --skip-tools verify:lean
mise run --skip-tools verify:lean -- verification/MyProof.lean
```

After a full `mise install`, run `mise run verify:lean` directly. The task
checks the included smoke proof by default and treats warnings, including
incomplete proofs using `sorry`, as errors. The smoke proof uses only the Lean
standard library. If your proofs use external Lean libraries, declare those
dependencies in a Lake package and build it with
`mise exec github:leanprover/lean4 -- lake build --wfail`.

Lean checks properties expressed in your proof files. To connect a proof to an
implementation, model its contract in Lean and test that contract through the
template's native toolchain.

| Template | Native dependencies and checks |
|----------|-------------------------------|
| `bun-ts-v1` | Bun, TypeScript, and Vitest via `bun install`, then `mise run typecheck` and `mise run test` |
| `general-v1` | Standalone Lean proofs require no Node.js or browser dependencies |
| `go-v1` | Go and the project's Go modules via `mise run test` |
| `ios-app-v1` | Xcode and the iOS SDK for `mise run build:app` and simulator checks |
| `odin-v1` | Xcode command line tools on macOS, Odin, Quint, Java and Lean via `mise run test` |
| `python-v1` | Python, uv, and pytest via `mise run test` |
| `rust-v1` | Rust and Cargo via `mise run test-cargo`, or cargo-nextest via `mise run test` |
| `swift-v1` | Swift and SwiftPM via `mise run test` |
| `tauri-v1` | Bun, Rust, Cargo, and platform Tauri libraries via `mise run verify` |

To test the optional Swift signing helper from this repository, run
`python3 -B tests/test_swift_generated.py`. It checks out `swift-v1` with the
local `ign` command and tests the generated helper with a simulated `xcodebuild`.
No Apple account or signing credentials are needed for this test.

To test the generated Odin projects, run `mise run test-odin`.
`mise run test` builds the tested Raven revision into the ignored `.mise/cache` unless you set `RAVEN_BIN`.

## Development Environment

This repository includes a mise configuration for reproducible tooling and tasks:

```bash
# Install ign and the repository development tools
mise install
```

With `mise activate bash` enabled, entering this repository automatically
loads its scope-aware kinko environment when kinko 0.1.10 or newer is installed.
Without a compatible kinko, the hook is a no-op. Kinko tracks the exported
variable names and unsets them when leaving the repository. Never commit secret
values.

## Issue Reporting

**ign is not yet stable and may have unexpected behavior.** If you encounter any issues:

1. **Do NOT try to work around or fix manually**
2. **Create an issue at https://github.com/tacogips/ign/issues**
3. Include:
   - Command that caused the problem
   - Expected vs actual behavior
   - Error messages or output
   - ign version (`ign version`)

## License

See LICENSE file for details.
