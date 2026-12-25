# AGENTS.md

## Language

Always think and respond in English, regardless of the user's language. Do not use emojis.

## Project Overview

This is @ign-var:PROJECT_NAME@ - a Tauri desktop application with a Bun, Vite, and TypeScript frontend and a Rust backend.

## Coding Standards

Keep frontend types strict. Use `CARGO_TERM_QUIET=true` for Cargo. Follow `tauri-lint-verify` once on the integrated changes. Use `mise run verify` for cross-stack changes, without repeating its component tasks.

## Temporary Verification Output

- When verification needs an isolated `CARGO_TARGET_DIR`, create a unique
  directory with `mktemp -d` under `${TMPDIR:-/tmp}` and put disposable outputs
  beneath it. Each parallel worker owns its directory.
- Register cleanup at creation. After the final check, wait for processes using
  the directory to exit, save required verification evidence, and remove that
  exact directory on success, failure, or cancellation. Preserve pre-existing
  directories, shared caches, and other workers' outputs.

## Git Email Privacy Gate

Before any commit, annotated tag, or push (including a release script that runs
Git), verify that the operation will not disclose a private email address.
Addresses on the domain matched by `tacogips[.]me`, including plus-address aliases,
are private. Honor any additional private addresses/domains identified by the
user. Do not copy the actual private addresses into tracked policy, examples,
tests, logs, commit messages, or reports. Third-party copyright notices and dummy
test addresses are not prohibited solely because they are email addresses.

1. **Before committing:** inspect the effective identities with `git var
   GIT_AUTHOR_IDENT` and `git var GIT_COMMITTER_IDENT`, including environment and
   command-line overrides. Use an empty email or the owner's verified GitHub
   noreply identity, never a private address. Keep configuration changes local to
   the repository. Check inherited authors when amending, rebasing, or cherry-picking.
2. **After final staging:** scan the actual staged snapshot, including newly added
   files, and the exact final commit message/trailers. For the owner's domain, use
   `private_email_pattern='[[:alnum:]._%+-]+@tacogips[.]me'` and
   `git grep --cached -I -l -i -E "$private_email_pattern" --` to locate files
   without printing matching values. Also review URL-encoded or obfuscated email
   spellings. A scanner error is not a passing result; inspect non-text assets
   separately when they could contain contact information.
3. **After creating a commit/tag:** inspect raw objects with `git cat-file commit
   <commit>` or `git cat-file tag <tag>`. Verify author, committer, tagger,
   messages, and trailers; `.mailmap` or a GitHub profile display does not remove
   an address from an object. Keep matching values out of user-facing output.
4. **Immediately before pushing:** resolve every intended branch/tag and the
   actual remote destination. Scan all outgoing commits and their file snapshots,
   messages, author/committer fields, and annotated-tag objects, including their
   ancestors that will become reachable at the destination. For a new branch or
   tag, check its reachable history rather than assuming no upstream means no
   history. Do not limit this check to HEAD, the latest diff, or `user.email`.
5. **Block on a match or incomplete check:** do not commit or push the offending
   material. Report only paths/object IDs and field names. Correct private data
   within the authorized scope, then rerun the gate. Do not rewrite published
   history, force-push, or remove third-party attribution without authorization.
   Report which refs/ranges were checked and whether the gate passed.

## Git Commit Policy

When asked to commit, stage the requested changes and commit without reconfirming. Show the staged diff stats, message and result. Keep commits focused and omit tool attribution and co-author trailers.

## Notes

Run secret-dependent commands through `kinko exec`. Never commit secret values.

## Worktree & Build Artifact Cleanup

- **Build output location**: `target` and `src-tauri/target` must link to `~/.builds` (override with `BUILDS_ROOT`). mise build tasks do this; run `mise run builds:prepare` before invoking build tools directly. Before removing a checkout, run `mise run clean`, because deleting the link leaves its output behind.
- **Worktree & build artifact cleanup**: When developing in `git worktree` checkouts, share `SCCACHE_DIR` across worktrees (keep the default `~/.cargo` as `CARGO_HOME`; never override it per project), and immediately after merging a worktree branch delete its build directories (`src-tauri/target/`, `target/`, `node_modules/`, `dist/`) and remove the worktree (`git worktree remove <worktree> && rm -rf <worktree>`).
