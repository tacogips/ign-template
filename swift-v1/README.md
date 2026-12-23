# @ign-var:PROJECT_NAME={current_dir}@

@ign-var:DESCRIPTION=A Swift command line tool@

## Development

```bash
mise install
mise run build
mise run test
swift run @ign-var:EXECUTABLE_NAME={current_dir}@ --help
```

The package uses Swift Package Manager with:

- Library target: `@ign-var:SWIFT_LIBRARY_TARGET=AppCore@`
- Executable target: `@ign-var:SWIFT_EXECUTABLE_TARGET=AppCLI@`
- Installed executable: `@ign-var:EXECUTABLE_NAME={current_dir}@`

Swift target names and type names must be valid Swift identifiers. If the project
name contains hyphens, keep `PROJECT_NAME` and `EXECUTABLE_NAME` hyphenated as
needed, but use identifier-safe values such as `AppCore`, `AppCLI`, and
`AppCommand` for Swift module/type variables.

## Optional Xcode app signing

The generated SwiftPM CLI needs no Apple account. If you add an iOS or macOS app,
use `mise run build:xcode -- --help` to build its project or workspace from Terminal.
The default uses installed profiles. The [signing guide](verification/cli-signing.md)
explains team API keys, the Xcode account option and separate device registration.

## Homebrew Formula

Build local formula archives:

```bash
mise run build:homebrew -- darwin-arm64 darwin-x64
```

Render a formula after both platform archives exist:

```bash
mise run homebrew:formula -- @ign-var:VERSION=0.1.0@
```

Render directly into the default sibling tap checkout:

```bash
mise run homebrew:tap-formula -- @ign-var:VERSION=0.1.0@
```

Install from the tap after the formula is published:

```bash
brew tap @ign-var:HOMEBREW_TAP=user/tap@
brew install @ign-var:HOMEBREW_CASK_TOKEN={current_dir}@
```

## Homebrew Cask

The Cask workflow builds signed, notarized, and stapled macOS DMG artifacts.
Apple signing credentials must stay local and must not be committed.

Check the build plan:

```bash
mise run build:homebrew-cask -- --dry-run darwin-arm64 darwin-x64
```

Build with local signing credentials:

```bash
kinko exec --env APPLE_SIGNING_IDENTITY,APPLE_ID,APPLE_PASSWORD,APPLE_TEAM_ID -- \
  mise run build:homebrew-cask -- darwin-arm64 darwin-x64
```

Render a Cask:

```bash
mise run homebrew:cask -- @ign-var:VERSION=0.1.0@
```

For a tagged release, build, upload, and render the tap Cask:

```bash
kinko exec --env APPLE_SIGNING_IDENTITY,APPLE_ID,APPLE_PASSWORD,APPLE_TEAM_ID -- \
  mise run release:homebrew-cask-local -- v@ign-var:VERSION=0.1.0@
```

See `packaging/homebrew/README.md` and `.claude/skills/` (Claude Code) or `.codex/skills/` (Codex) for release workflows.
