# Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem,
implement the smallest change that satisfies it, then run `mise run test`.
Use `raven verify --list` to review discovery and `raven verify` to check the project.
Use a Raven with project verification (2b50b16 or newer) and run `mise run raven:init`
before checking packages in a fresh checkout.
Keep generated traces and binaries under .raven. Check in a minimized failing
trace under tests when it becomes a regression test.

Threads, `defer` cleanup, allocations and foreign callbacks follow the memory
safety rules of the odin-coding skill, with details in `.agents/odin-safety/GUIDE.md`.
Run `mise run verify:safety` after changing Odin code.

Compile checks and tests with `-o:none`. Use `-o:speed` only for the release
check (`ODIN_CHECK_RELEASE=1`), benchmarks and shipped binaries.

Use the homebrew-release skill for Odin CLI archives, GitHub Releases for
Homebrew, tap formula updates and installation checks.

For Odin package boundaries and dependency checks, use the
[odin-package-design skill](.agents/skills/odin-package-design/SKILL.md).
Run `mise run verify:packages` after changing imports. Update its checks
when replacing the sample packages with your own.

## Temporary files

Run this sequence before changing HOME or writing output:

```sh
expected=$(raven builds path --project .) || exit $?
if [ -L "$expected" ]; then echo "Invalid configured Raven destination" >&2; exit 1; fi
if [ -e .raven ] || [ -L .raven ]; then
  active=$(raven home --project .) || exit $?
  if [ ! -L .raven ] || [ ! -d .raven ] || [ "$active" != "$expected" ]; then
    echo "Invalid Raven placement" >&2; exit 1
  fi
fi
raven builds prepare --project . || exit $?
output=$(raven home --project .) || exit $?
if [ -L "$expected" ] || [ ! -L .raven ] || [ ! -d .raven ] || [ "$output" != "$expected" ]; then
  echo "Invalid Raven placement" >&2; exit 1
fi
root=$(python3 -B scripts/odin_paths.py) || exit $?
```

To keep the configured spelling of the Odin output root (symlink aliases and
spaces, never the physical target), capture it the same way, after the Raven
checks and before changing HOME. `--logical` accepts no other flag and fails
instead of printing a physical fallback:

```sh
logical=$(python3 -B scripts/odin_paths.py --logical) || exit $?
```

Hand it to the foreground subprocess started by the existing background runner
as one quoted argument, and propagate its status:

```sh
HOME="$private_home" some-command "$logical" || exit $?
```

It names the same directory as the default output, so no separate output tree
exists. Do not start extra runners, terminals or watchers for it.

After bootstrap, use `raven builds prepare` and `raven home` from the
checkout root. Check `raven builds path` for the configured destination.
Apply the same checks before and after preparation with these commands. Stop on placement errors. Never replace an existing directory or link
during normal setup. Use the captured paths after switching HOME.
Create Git worktrees outside `.raven`; its contents expire. When a worktree is
finished, run `builds-gc --checkout <worktree> --apply` if that command is
installed, then remove the worktree.
For disposable foreground test binaries use `raven builds run` and the
child's `RAVEN_RUN_DIR`. Keep durable evidence outside that directory.
