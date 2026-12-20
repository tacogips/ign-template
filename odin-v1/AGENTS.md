# Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem,
implement the smallest change that satisfies it, then run `mise run test`.
Keep generated traces and binaries under .raven. Check in a minimized failing
trace under tests when it becomes a regression test.

Use the homebrew-release skill for Odin CLI archives, GitHub Releases for
Homebrew, tap formula updates and installation checks.

For Odin package boundaries and dependency checks, use the
[odin-package-design skill](.agents/skills/odin-package-design/SKILL.md).
Run `mise run verify:packages` after changing imports. Update its checks
when replacing the sample packages with your own.

## Temporary files

Resolve `root=$(python3 -B scripts/odin_paths.py)` before changing HOME.
This creates `$ODIN_BUILD_ROOT/<checkout>-<hash>`, where ODIN_BUILD_ROOT
defaults to `$HOME/.builds/odin`. The hash is the first 12 hexadecimal digits
of SHA-256 of the canonical absolute checkout path. Never hardcode a checkout
name in the build root. For isolated runs use `mktemp -d "$root/run.XXXXXXXX"`.
Point TMPDIR, TMP and TEMP at that private run directory and clean up only
that run on exit. Keep Raven traces and verification binaries under `.raven`.

Use the raven-builds skill for Raven outputs and isolated runs.
Prepare the checkout before changing HOME, including when links exist.

```sh
root=$(python3 -B scripts/odin_paths.py) || exit $?
python -IB cli/build_paths.py --project . || exit $?
output=$(python -IB cli/build_paths.py --project . --print-home) || exit $?
```

After bootstrap, use `raven builds prepare` and `raven home` from the
checkout root. Check `raven builds path` for the configured destination.
Stop on placement errors. Never replace an existing directory or link
during normal setup. Use the captured paths after switching HOME.
For disposable foreground test binaries use `raven builds run` and the
child's `RAVEN_RUN_DIR`. Keep durable evidence outside that directory.
