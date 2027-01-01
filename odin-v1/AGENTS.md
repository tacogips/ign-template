# Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem
and implement the smallest change that satisfies it. Verify in the stages below.
Use `raven verify --list` to review discovery and `raven verify` to check the project.
Run `mise run raven:init` before checking packages in a fresh checkout.
The Raven revision and tool versions are in `mise.toml`.
Keep generated traces and binaries under .raven. Check in a minimized failing
trace under tests when it becomes a regression test.

## When to verify

Check the idea early and the whole project once. Do not run the complete
`mise run test` after every change.

1. **Design.** For a new or changed state machine, write the Quint model and its
   invariant, simulate it, then model check it. For a verified algorithm, write
   the Lean theorem to be proved. Do this before writing the Odin code: a wrong
   model costs minutes here and a rewrite later.
2. **While coding.** Run `odin check` on the changed package, its own tests, and
   the safety or package check named below when it applies.
3. **When a part is finished.** Run only the models and proofs of that part, for
   example `raven verify specs/NAME.qnt`, and replay its traces against the real
   Odin code. `raven verify` without a file belongs to stage 4.
4. **Final version, before a merge or release.** Run the complete `mise run test`
   once. Repeat it if anything it checks changes afterwards; a change to prose
   alone needs no repeat.

An intermediate review runs the checks of the change, not the complete test. Name
the checks left for stage 4 in the report. If a change reaches shared code, also
run the tests of the packages that import it.

Use models and proofs where they pay off: several states, concurrency, recovery
after a crash, and calculations that must be exact. Plain commands, formatting
and configuration need ordinary tests only.

## Time budget

A slow check is a defect of the check. On an otherwise idle machine the complete
test takes at most 30 minutes, at most 10 when nothing changed, and one task at
most 5. When a check exceeds this, measure what its time is spent on and remove
work before running more of it in parallel. State the cause in the report.

- After a failure repeat only the checks that failed or whose inputs changed. A
  script or agent workflow that retries follows the same rule.
- Every model and proof runs through one `raven verify`, never one after another
  in a list of commands, and never again in a second task.
- Compile a package once for each set of compile-time flags and select its tests
  at run time.
- Injected faults prove that a check can fail. Run them when that check changed,
  on request, and before a release, not in the complete test.
- Count whole test runs, builds and agents of all checkouts together when choosing
  how many run at once. A large Odin build uses every core and several gigabytes.

- One whole test of a repository at a time on a machine. An agent never starts one
  to prove its own change, and it leaves no process behind.
- Before the whole test look for fault controls whose text the change removed. This
  takes seconds, and the whole test would find them an hour later.
- Take the number and names of tests from the source. Never write a fixed count
  that every new test has to change.
- Run the complete test of a joined branch before the next branch is joined.
- A whole test reports failures while it runs. Do not call a running test clean
  because its log shows none yet.
- The commit message of a repair has lines `Problem:`, `Cause:`, `Fix:` and
  `Checked:`, with numbers before and after and with what was not checked.
- A check never names the version of a tool. Read the version from `mise.toml`.
- A summary of a mise run counts the lines `exited with status`, which appear
  only at the end.

## Safety and builds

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
