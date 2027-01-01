"""Exercise Raven preparation and checkout isolation with local ign and Odin."""
import hashlib
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import tomllib
import unittest

ROOT = Path(__file__).resolve().parents[1]
DEPS = Path(".agents/skills/odin-package-design/scripts/deps.py")
ODIN_PATHS = Path("scripts/odin_paths.py")


class GeneratedRavenTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        binary = os.environ.get("RAVEN_BIN") or shutil.which("raven")
        help_result = None
        if binary:
            binary = Path(binary).resolve()
            try:
                help_result = subprocess.run([binary, "formal", "--help"], capture_output=True, text=True, errors="replace")
            except OSError:
                pass
        if (help_result is None or help_result.returncode != 0
                or not any(line.lstrip().startswith("raven formal require")
                           for line in (help_result.stdout + "\n" + help_result.stderr).splitlines())):
            raise RuntimeError(
                "Run mise run test-odin or set RAVEN_BIN to a Raven with formal coverage support (raven formal require)"
            )

        tmp = tempfile.TemporaryDirectory(prefix="odin fixture ")
        cls.addClassCleanup(tmp.cleanup)
        cls.base = Path(tmp.name).resolve()
        cls.home = cls.base / "home"
        cls.home.mkdir()
        cls.tools = cls.base / "bin"
        cls.tools.mkdir()
        for name in ("python", "python3"):
            (cls.tools / name).symlink_to(sys.executable)
        # mise shims look up tools through HOME, which the fixture replaces.
        # Resolve the compiler first, then keep the shims off the fixture PATH.
        found = shutil.which("odin")
        if found is None:
            raise RuntimeError("Odin must be on PATH")
        cls.compiler = str(Path(subprocess.run(
            [found, "root"], capture_output=True, text=True, check=True).stdout.strip()) / "odin")
        paths = [entry for entry in os.environ["PATH"].split(os.pathsep)
                 if (Path(entry) / "odin").resolve().name != "mise"]
        cls.env = dict(os.environ, HOME=str(cls.home),
                       PATH=os.pathsep.join([str(cls.tools), str(Path(cls.compiler).parent), *paths]))
        for name in ("ODIN_BUILD_ROOT", "RAVEN_BUILD_ROOT", "XDG_CONFIG_HOME"):
            cls.env.pop(name, None)
        upstream = "https://github.com/tacogips/raven.git"
        mirror = cls.base / "raven.git"
        subprocess.run(["git", "clone", "--quiet", "--bare", os.environ.get("RAVEN_TEST_SOURCE", upstream), str(mirror)],
                       env=cls.env, check=True)
        count = int(cls.env.get("GIT_CONFIG_COUNT", "0"))
        cls.env.update({
            "GIT_CONFIG_COUNT": str(count + 2),
            f"GIT_CONFIG_KEY_{count}": f"url.{mirror.as_uri()}.insteadOf",
            f"GIT_CONFIG_VALUE_{count}": upstream,
            f"GIT_CONFIG_KEY_{count + 1}": "protocol.file.allow",
            f"GIT_CONFIG_VALUE_{count + 1}": "always",
        })
        cls.raven = cls.tools / "raven"
        shutil.copy2(binary, cls.raven)

    @classmethod
    def generate(cls, name):
        project = cls.base / name / "same"
        project.parent.mkdir()
        subprocess.run(
            ["ign", "checkout", str(ROOT / "odin-v1"), str(project),
             "--var", "PROJECT_NAME=fixture", "--var", "GITHUB_REPOSITORY=user/repo",
             "--var", "HOMEBREW_TAP=user/tap"],
            env=cls.env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, check=True,
        )
        subprocess.run([sys.executable, "-B", "scripts/raven-setup.py"], cwd=project,
                       env=cls.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
        return project

    def test_raven_is_captured_as_a_submodule(self):
        project = self.generate("gitlink")
        self.assertFalse((project / "cli").exists())
        stage = self.invoke(project, "git", "ls-files", "--stage", "vendor/raven").stdout
        revision = self.invoke(project, "git", "-C", "vendor/raven", "rev-parse", "HEAD").stdout.strip()
        with (project / "mise.toml").open("rb") as config:
            self.assertEqual(revision, tomllib.load(config)["vars"]["raven_revision"])
        self.assertEqual(stage, f"160000 {revision} 0\tvendor/raven\n")
        self.invoke(project, "git", "check-ignore", "vendor/unrelated.odin")
        self.assertFalse((project / "ir").exists())
        self.assertFalse((project / "quint-odin").exists())
        self.invoke(project, self.raven, "init")
        self.assertTrue((project / "quint-odin/.raven-support").is_file())
        self.assertFalse((project / "quint-odin").is_symlink())
        self.invoke(project, self.raven, "init", "--check")
        packages = self.invoke(project, self.raven, "builds", "tests", "--list").stdout.splitlines()
        self.assertIn("counter: native", packages)
        self.assertIn("tests/safety: native", packages)

    def invoke(self, project, *command, env=None, status=0):
        result = subprocess.run(command, cwd=project, env=self.env if env is None else env,
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return result

    def python(self, project, script, *args, **kwargs):
        return self.invoke(project, sys.executable, "-B", str(script), *args, **kwargs)

    def expected(self, project, parent, length):
        digest = hashlib.sha256(os.fsencode(project.resolve())).hexdigest()
        return parent / f"same-{digest[:length]}"

    def assert_home(self, project, expected, env=None):
        result = self.invoke(project, self.raven, "home", "--project", ".", env=env)
        self.assertEqual(result.stdout.removesuffix("\n"), str(expected))

    def assert_compiles(self, project, work, env=None):
        wrappers = project.parent / "recording-compiler"
        wrappers.mkdir(exist_ok=True)
        compiler = wrappers / "odin"
        log = wrappers / "arguments.log"
        compiler.write_text('#!/bin/sh\nprintf "%s\\n" "$@" >> "$COMPILER_LOG"\n'
                            f'exec {shlex.quote(self.compiler)} "$@"\n')
        compiler.chmod(0o755)
        run_env = dict(self.env if env is None else env,
                       PATH=f"{wrappers}{os.pathsep}{(self.env if env is None else env)['PATH']}",
                       COMPILER_LOG=str(log))
        before = log.read_text().splitlines() if log.exists() else []
        result = self.python(project, DEPS, "counter", env=run_env)
        args = log.read_text().splitlines()[len(before):]
        for prefix in ("-out:", "-export-dependencies-file:"):
            paths = [Path(arg[len(prefix):]) for arg in args if arg.startswith(prefix)]
            self.assertEqual(len(paths), 1)
            self.assertEqual(paths[0].parent.parent, work)
        self.assertIn("counter", result.stdout.splitlines())
        self.assertEqual(list(work.glob("deps.*")), [])

    def test_same_name_checkouts_and_clean_first_use(self):
        roots = set()
        homes = set()
        for name in ("one", "two"):
            project = self.generate(name)
            root = self.expected(project, self.home / ".builds/odin", 12)
            home = self.expected(project, self.home / ".builds/raven", 16)
            alias = project.parent / "alias"
            alias.symlink_to(project)
            self.assertEqual(self.python(alias, ODIN_PATHS).stdout.strip(), str(root))
            self.assert_home(alias, home)
            self.assertFalse(home.exists())
            self.assertFalse(os.path.lexists(project / ".raven"))
            self.assert_compiles(project, home)
            self.assert_compiles(project, home)
            self.assertTrue((project / ".raven").is_symlink())
            self.assertEqual((project / ".raven").resolve(strict=True), home)
            roots.add(root)
            homes.add(home)
        self.assertEqual(len(roots), 2)
        self.assertEqual(len(homes), 2)

        env = dict(self.env, ODIN_BUILD_ROOT=str(self.base / "custom odin"),
                   RAVEN_BUILD_ROOT=str(self.base / "custom raven"))
        root = self.expected(project, self.base / "custom odin", 12)
        self.assertEqual(self.python(project, ODIN_PATHS, env=env).stdout.strip(), str(root))
        self.assert_home(project, home, env)
        destination = self.expected(project, self.base / "custom raven", 16)
        self.assertEqual(self.invoke(project, self.raven, "builds", "path", env=env).stdout.strip(),
                         str(destination))
        self.assertFalse(destination.exists())

    def test_memory_safety_rules_ship_and_run(self):
        project = self.generate("safety")
        safety = project / ".agents/odin-safety"
        texts = [(project / tree / "skills/odin-coding/SKILL.md").read_text() for tree in (".claude", ".codex")]
        self.assertEqual(texts[0], texts[1])
        self.assertIn(".agents/odin-safety/GUIDE.md", texts[0])
        self.assertIn("mise run verify:safety", (project / "AGENTS.md").read_text())
        self.invoke(project, sys.executable, "-B", str(safety / "check.py"))
        self.invoke(project, sys.executable, "-B", str(safety / "test_check.py"))
        flags = ("-vet", "-vet-nil-deref", "-vet-uninitialized", "-vet-atomic-access", "-o:none",
                 "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true")
        self.invoke(project, sys.executable, "scripts/odin-build.py", "test", "tests/safety", *flags)

    def test_partial_preparation_requires_separate_retry(self):
        project = self.generate("partial")
        home = self.expected(project, self.home / ".builds/raven", 16)
        apalache = project / "_apalache-out"
        apalache.symlink_to("missing")
        original = (apalache.lstat().st_ino, os.readlink(apalache))
        self.assert_home(project, home)

        wrappers = project.parent / "bin"
        wrappers.mkdir()
        compiler = wrappers / "odin"
        log = wrappers / "compiler.log"
        compiler.write_text(
            '#!/bin/sh\nprintf "%s\\n" "$@" >> "$COMPILER_LOG"\n'
            f'exec {shlex.quote(self.compiler)} "$@"\n'
        )
        compiler.chmod(0o755)
        env = dict(self.env, PATH=f"{wrappers}{os.pathsep}{self.env['PATH']}",
                   COMPILER_LOG=str(log))
        first = self.python(project, DEPS, "counter", env=env, status=1)
        self.assertIn("_apalache-out", first.stderr)
        self.assertFalse(log.exists())
        active = project / ".raven"
        self.assertFalse(os.path.lexists(active))
        second = self.python(project, DEPS, "counter", env=env, status=1)
        self.assertIn("_apalache-out", second.stderr)
        self.assertFalse(log.exists())
        self.assertFalse(os.path.lexists(active))
        self.assertEqual((apalache.lstat().st_ino, os.readlink(apalache)), original)
        apalache.rename(project / "fixture-conflict")
        self.python(project, DEPS, "counter", env=env)
        reports = [line for line in log.read_text().splitlines()
                   if line.startswith("-export-dependencies-file:")]
        self.assertEqual(len(reports), 1)
        self.assertEqual(Path(reports[0].split(":", 1)[1]).parent.parent, home)

    def test_documented_home_switch_after_partial_failure(self):
        project = self.generate("instructions")
        alternate = project.parent / "other home"
        alternate.mkdir()
        env = dict(self.env, FIXTURE_HOME=str(alternate))
        root = self.expected(project, self.home / ".builds/odin", 12)
        home = self.expected(project, self.home / ".builds/raven", 16)
        agent = (project / "AGENTS.md").read_text()
        skill = DEPS.parent.parent / "SKILL.md"
        self.assertIn(f"]({skill})", agent)
        self.assertIn("mise run verify:packages", agent)
        self.assertIn("mise run verify:packages", (project / skill).read_text())
        self.assertIn("raven home --project .", agent)
        apalache = project / "_apalache-out"
        apalache.symlink_to("missing")
        original = (apalache.lstat().st_ino, os.readlink(apalache))
        snippet = agent.split("```sh\n", 1)[1].split("```", 1)[0]
        command = '''trap 'printf "%s\\n" "$HOME"' EXIT
''' + snippet + '''
export HOME="$FIXTURE_HOME"
run=$(mktemp -d "$root/run.XXXXXXXX") || exit $?
trap 'rm -rf "$run"; printf "%s\\n" "$HOME"' EXIT
export TMPDIR="$run" TMP="$run" TEMP="$run"
printf '%s\\n' "$TMPDIR" > "$output/trace"
'''
        first = self.invoke(project, "bash", "-c", command, env=env, status=1)
        self.assertEqual(first.stdout.strip(), str(self.home))
        self.assertIn("_apalache-out", first.stderr)
        self.assertFalse((home / "trace").exists())
        self.assertEqual(list(root.glob("run.*")), [])
        active = project / ".raven"
        self.assertFalse(os.path.lexists(active))
        self.assertEqual((apalache.lstat().st_ino, os.readlink(apalache)), original)
        retry = self.invoke(project, "bash", "-c", command, env=env, status=1)
        self.assertIn("_apalache-out", retry.stderr)
        self.assertEqual(retry.stdout.strip(), str(self.home))
        self.assertFalse(os.path.lexists(active))
        self.assertEqual((apalache.lstat().st_ino, os.readlink(apalache)), original)
        apalache.rename(project / "fixture-conflict")
        second = self.invoke(project, "bash", "-c", command, env=env)
        self.assertEqual(second.stdout.strip(), str(alternate))
        trace = home / "trace"
        self.assertEqual((active / "trace").resolve(strict=True), trace)
        scratch = Path(trace.read_text().strip())
        self.assertEqual(scratch.parent, root)
        self.assertTrue(scratch.name.startswith("run."))
        self.assertFalse(scratch.exists())
        self.assertFalse((alternate / ".builds").exists())

        clean = self.generate("clean-instructions")
        fresh_home = clean.parent / "fresh home"
        fresh_home.mkdir()
        clean_root = self.expected(clean, fresh_home / ".builds/odin", 12)
        clean_home = self.expected(clean, fresh_home / ".builds/raven", 16)
        clean_active = clean / ".raven"
        self.assertFalse(os.path.lexists(clean_active))
        self.assertFalse(clean_home.exists())
        fresh = self.invoke(clean, "bash", "-c", command, env=dict(env, HOME=str(fresh_home)))
        self.assertEqual(fresh.stdout.strip(), str(alternate))
        self.assertTrue(clean_active.is_symlink())
        self.assertEqual(clean_active.resolve(strict=True), clean_home)
        clean_scratch = Path((clean_home / "trace").read_text().strip())
        self.assertEqual(clean_scratch.parent, clean_root)
        self.assertFalse(clean_scratch.exists())
        self.assertFalse((alternate / ".builds").exists())

    def test_documented_guard_rejects_existing_wrong_homes(self):
        for kind in ("link", "directory"):
            with self.subTest(kind=kind):
                project = self.generate("documented-" + kind)
                active = project / ".raven"
                target = project.parent / "wrong"
                target.mkdir()
                if kind == "link":
                    active.symlink_to(target)
                else:
                    active.mkdir()
                sentinel = active / "keep"
                sentinel.write_text("protected")
                snippet = (project / "AGENTS.md").read_text().split("```sh\n", 1)[1].split("```", 1)[0]
                result = self.invoke(project, "bash", "-c",
                                     "trap 'printf \"%s\\n\" \"$HOME\"' EXIT\n" + snippet,
                                     status=1)
                self.assertEqual(result.stdout.strip(), str(self.home))
                self.assertEqual(sentinel.read_text(), "protected")
                self.assertFalse(os.path.lexists(project / "_apalache-out"))
                self.assertEqual(list(active.iterdir()), [sentinel])

    def test_existing_homes_ignore_blocked_migration_target(self):
        for kind in ("directory", "link"):
            with self.subTest(kind=kind):
                project = self.generate(kind)
                destination = self.expected(project, self.home / ".builds/raven", 16)
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_text("occupied")
                active = project / ".raven"
                home = active if kind == "directory" else project.parent / "custom home "
                home.mkdir()
                if kind == "link":
                    active.symlink_to(home)
                    link_target = os.readlink(active)
                sentinel = home / "keep"
                sentinel.write_text("preserved")
                apalache = project / "_apalache-out"
                apalache.symlink_to("missing")
                original = [path.lstat().st_ino for path in (active, apalache, sentinel, destination)]
                self.python(project, DEPS, "counter", status=1)
                self.assert_home(project, home)
                self.assertEqual(os.readlink(apalache), "missing")
                self.assertEqual(sentinel.read_text(), "preserved")
                self.assertEqual(destination.read_text(), "occupied")
                if kind == "link":
                    self.assertEqual(os.readlink(active), link_target)
                self.assertEqual(
                    [path.lstat().st_ino for path in (active, apalache, sentinel, destination)],
                    original,
                )

    def test_isolated_wrong_placements_reject_writes(self):
        for kind in ("link", "directory", "redirected"):
            with self.subTest(kind=kind):
                project = self.generate("isolated-" + kind)
                expected = self.expected(project, self.home / ".builds/raven", 16)
                active = project / ".raven"
                wrong = project.parent / "protected"
                wrong.mkdir()
                sentinel = wrong / "keep"
                sentinel.write_text("protected")
                if kind == "link":
                    active.symlink_to(wrong)
                elif kind == "directory":
                    active.mkdir()
                    (active / "keep").write_text("local")
                else:
                    expected.parent.mkdir(parents=True, exist_ok=True)
                    expected.symlink_to(wrong)
                wrapper = project.parent / "wrapper"
                wrapper.mkdir()
                compiler = wrapper / "odin"
                log = wrapper / "called"
                compiler.write_text('#!/bin/sh\nprintf called > "$COMPILER_LOG"\nexit 99\n')
                compiler.chmod(0o755)
                env = dict(self.env, PATH=f"{wrapper}{os.pathsep}{self.env['PATH']}",
                           COMPILER_LOG=str(log))
                self.python(project, DEPS, "counter", env=env, status=1)
                self.assertFalse(log.exists())
                self.assertEqual(sentinel.read_text(), "protected")
                self.assertEqual(list(wrong.iterdir()), [sentinel])
                self.assertFalse(os.path.lexists(project / "_apalache-out"))
                if kind == "directory":
                    self.assertEqual((active / "keep").read_text(), "local")
                if kind == "redirected":
                    self.assertFalse(os.path.lexists(active))

    def test_real_policy_trailing_space(self):
        project = self.generate("trailing-policy")
        config = project.parent / "config/raven"
        config.mkdir(parents=True)
        pattern = str(project.parent / "{workspace-name}-{workspace-path-hash} ")
        (config / "config.toml").write_text(
            '[build]\nbuild-dir = ' + __import__('json').dumps(pattern) + '\n')
        env = dict(self.env, XDG_CONFIG_HOME=str(config.parent))
        home = self.expected(project, project.parent, 16).with_name(
            self.expected(project, project.parent, 16).name + " ")
        self.assert_compiles(project, home, env)
        self.assertEqual((project / ".raven").resolve(strict=True), home)

    def test_valid_active_link_rejects_protected_paired_output(self):
        project = self.generate("protected-output")
        home = self.expected(project, self.home / ".builds/raven", 16)
        home.mkdir(parents=True)
        active = project / ".raven"
        active.symlink_to(home)
        output = project / "_apalache-out"
        output.mkdir()
        sentinel = output / "keep"
        sentinel.write_text("protected")
        wrappers = project.parent / "compiler-wrapper"
        wrappers.mkdir()
        compiler = wrappers / "odin"
        log = wrappers / "compiler.log"
        compiler.write_text('#!/bin/sh\nprintf called > "$COMPILER_LOG"\nexit 99\n')
        compiler.chmod(0o755)
        env = dict(self.env, PATH=f"{wrappers}{os.pathsep}{self.env['PATH']}",
                   COMPILER_LOG=str(log))
        before = (active.lstat().st_ino, output.lstat().st_ino, sentinel.lstat().st_ino)
        for _ in range(2):
            result = self.python(project, DEPS, "counter", env=env, status=1)
            self.assertIn("_apalache-out", result.stderr)
            self.assertFalse(log.exists())
            self.assertEqual(active.resolve(strict=True), home)
            self.assertEqual(sentinel.read_text(), "protected")
            self.assertEqual(before, (active.lstat().st_ino, output.lstat().st_ino,
                                      sentinel.lstat().st_ino))

    def test_invalid_homes_fail_without_local_fallback(self):
        for kind in ("file", "dangling", "blocked"):
            with self.subTest(kind=kind):
                project = self.generate(kind)
                active = project / ".raven"
                entry = active
                if kind == "dangling":
                    active.symlink_to("missing")
                else:
                    if kind == "blocked":
                        entry = self.expected(project, self.home / ".builds/raven", 16)
                        entry.parent.mkdir(parents=True, exist_ok=True)
                    entry.write_text("occupied")
                original = entry.lstat()
                result = self.python(project, DEPS, "counter", status=1)
                self.assertTrue(result.stderr, "expected a placement error")
                self.assertEqual(entry.lstat().st_ino, original.st_ino)
                if kind == "dangling":
                    self.assertEqual(os.readlink(entry), "missing")
                else:
                    self.assertEqual(entry.read_text(), "occupied")
                if kind == "blocked":
                    self.assertFalse(os.path.lexists(active))

    def fake_raven(self, project, expected, reported=None):
        bin_dir = project / "bin"
        bin_dir.mkdir()
        executable = bin_dir / "raven"
        executable.write_text(
            '#!/bin/sh\n'
            'set -eu\n'
            f'expected={shlex.quote(str(expected))}\n'
            f'reported={shlex.quote(str(reported or expected))}\n'
            'case "$*" in\n'
            '  "builds path --project $PWD") printf "%s\\n" "$expected" ;;\n'
            '  "home --project $PWD") printf "%s\\n" "$reported" ;;\n'
            '  "builds prepare --project $PWD")\n'
            '    if [ ! -L .raven ]; then ln -s "$expected" .raven; fi ;;\n'
            '  *) exit 77 ;;\n'
            'esac\n'
        )
        executable.chmod(0o755)
        return bin_dir

    def test_project_raven_is_selected_and_preserves_trailing_space(self):
        project = self.base / "resolver-selection"
        (project / "counter").mkdir(parents=True)
        home = project / "managed home "
        home.mkdir()
        self.fake_raven(project, home)
        shutil.copyfile(ROOT / "odin-v1/counter/counter.odin", project / "counter/counter.odin")
        for _ in range(2):
            result = self.python(project, ROOT / "odin-v1" / DEPS, "counter")
            self.assertIn("counter", result.stdout.splitlines())
        self.assertTrue((project / ".raven").is_symlink())
        self.assertEqual((project / ".raven").resolve(), home)

    def test_declared_missing_raven_submodule_fails_closed(self):
        project = self.base / "missing-submodule"
        project.mkdir()
        (project / "counter").mkdir()
        (project / ".gitmodules").write_text(
            '[submodule "other-name"]\n    path = third_party/raven\n'
            '    url = https://github.com/tacogips/raven.git\n')
        (project / "cli").mkdir()
        (project / "cli/main.odin").touch()
        wrappers = project / "bin"
        wrappers.mkdir()
        compiler = wrappers / "odin"
        log = project / "compiler.log"
        compiler.write_text('#!/bin/sh\nprintf called > "$COMPILER_LOG"\nexit 99\n')
        compiler.chmod(0o755)
        env = dict(self.env, PATH=f"{wrappers}{os.pathsep}{self.env['PATH']}",
                   COMPILER_LOG=str(log))
        result = self.python(project, ROOT / "odin-v1" / DEPS, "counter", env=env, status=1)
        self.assertIn("submodule", result.stderr)
        self.assertIn("third_party/raven", result.stderr)
        self.assertFalse(os.path.lexists(project / ".raven"))
        self.assertFalse(log.exists())

    def test_quoted_missing_raven_submodule_fails_closed(self):
        project = self.base / "quoted-submodule"
        (project / "counter").mkdir(parents=True)
        (project / ".gitmodules").write_text(
            '[submodule "other-name"]\n    path = "third_party/raven"\n'
            '    url = "https://github.com/tacogips/raven.git"\n')
        wrappers = project / "bin"
        wrappers.mkdir()
        compiler = wrappers / "odin"
        log = project / "compiler.log"
        compiler.write_text('#!/bin/sh\nprintf called > "$COMPILER_LOG"\nexit 99\n')
        compiler.chmod(0o755)
        env = dict(self.env, PATH=f"{wrappers}{os.pathsep}{self.env['PATH']}",
                   COMPILER_LOG=str(log))
        result = self.python(project, ROOT / "odin-v1" / DEPS, "counter", env=env, status=1)
        self.assertIn("initialize third_party/raven", result.stderr)
        self.assertFalse(os.path.lexists(project / ".raven"))
        self.assertFalse(log.exists())

    def test_malformed_submodule_metadata_fails_closed(self):
        project = self.base / "malformed-submodule"
        (project / "counter").mkdir(parents=True)
        (project / ".gitmodules").write_text('[submodule "broken"\n')
        wrappers = project / "bin"
        wrappers.mkdir()
        compiler = wrappers / "odin"
        log = project / "compiler.log"
        compiler.write_text('#!/bin/sh\nprintf called > "$COMPILER_LOG"\nexit 99\n')
        compiler.chmod(0o755)
        env = dict(self.env, PATH=f"{wrappers}{os.pathsep}{self.env['PATH']}",
                   COMPILER_LOG=str(log))
        result = self.python(project, ROOT / "odin-v1" / DEPS, "counter", env=env, status=1)
        self.assertIn("Cannot read submodule declarations", result.stderr)
        self.assertFalse(os.path.lexists(project / ".raven"))
        self.assertFalse(log.exists())

    def test_initialized_declared_raven_submodule_is_selected(self):
        project = self.base / "initialized-submodule"
        package = project / "counter"
        package.mkdir(parents=True)
        shutil.copyfile(ROOT / "odin-v1/counter/counter.odin", package / "counter.odin")
        (project / ".gitmodules").write_text(
            '[submodule "unrelated"]\n    path = other\n    shallow\n'
            '[submodule "other-name"]\n    path = third_party/raven\n'
            '    url = https://github.com/tacogips/raven.git\n')
        resolver = project / "third_party/raven/cli"
        resolver.mkdir(parents=True)
        home = project / "managed"
        home.mkdir()
        (resolver / "main.odin").touch()
        self.fake_raven(project, home)
        result = self.python(project, ROOT / "odin-v1" / DEPS, "counter")
        self.assertIn("counter", result.stdout.splitlines())
        self.assertEqual((project / ".raven").resolve(strict=True), home)

    def test_reported_home_mismatch_stops_before_compiler(self):
        project = self.base / "reported-home-mismatch"
        (project / "counter").mkdir(parents=True)
        (project / "cli").mkdir()
        expected = project / "expected"
        wrong = project / "wrong"
        expected.mkdir()
        wrong.mkdir()
        (project / ".raven").symlink_to(expected)
        wrappers = self.fake_raven(project, expected, wrong)
        compiler = wrappers / "odin"
        log = project / "compiler.log"
        compiler.write_text('#!/bin/sh\nprintf called > "$COMPILER_LOG"\nexit 99\n')
        compiler.chmod(0o755)
        env = dict(self.env, PATH=f"{wrappers}{os.pathsep}{self.env['PATH']}",
                   COMPILER_LOG=str(log))
        result = self.python(project, ROOT / "odin-v1" / DEPS, "counter", env=env, status=1)
        self.assertIn("does not match", result.stderr)
        self.assertFalse(log.exists())
        self.assertEqual((project / ".raven").resolve(), expected)
        self.assertEqual(list(expected.iterdir()), [])

    def test_generic_helper_keeps_local_scratch(self):
        project = self.base / "generic"
        package = project / "counter"
        package.mkdir(parents=True)
        shutil.copyfile(ROOT / "odin-v1/counter/counter.odin", package / "counter.odin")
        env = dict(self.env, PATH=os.pathsep.join([str(Path(self.compiler).parent), "/usr/bin", "/bin"]))
        result = self.python(project, ROOT / "odin-v1" / DEPS, "counter", env=env)
        self.assertIn("counter", result.stdout.splitlines())
        active = project / ".raven"
        self.assertTrue(active.is_dir())
        self.assertFalse(active.is_symlink())
        self.assertEqual(list(active.iterdir()), [])

    def logical_env(self, name, **extra):
        home = self.base / f"{name} home"
        home.mkdir()
        env = dict(self.env, HOME=str(home), **extra)
        if "ODIN_BUILD_ROOT" not in extra:
            env.pop("ODIN_BUILD_ROOT", None)
        return home, env

    def assert_same_dir(self, first, second):
        a, b = os.stat(first), os.stat(second)
        self.assertTrue(os.path.samestat(a, b))
        self.assertEqual((a.st_dev, a.st_ino), (b.st_dev, b.st_ino))

    def test_logical_matches_default_in_ordinary_home(self):
        project = self.generate("logical-plain")
        home, env = self.logical_env("plain")
        expected = self.expected(project, home / ".builds/odin", 12)
        for override in (None, ""):
            run_env = env if override is None else dict(env, ODIN_BUILD_ROOT=override)
            for args in ((), ("--logical",)):
                result = self.python(project, ODIN_PATHS, *args, env=run_env)
                self.assertEqual(result.stdout, f"{expected}\n")
        self.assertTrue(expected.is_dir())

    def test_logical_keeps_symlinked_home_alias_with_spaces(self):
        project = self.generate("logical-home")
        home, env = self.logical_env("alias")
        target = self.base / "physical target dir"
        target.mkdir()
        (home / ".builds").symlink_to(target)
        alias = project.parent / "checkout alias"
        alias.symlink_to(project)
        logical = self.python(alias, ODIN_PATHS, "--logical", env=env).stdout
        leaf = self.expected(project, Path("."), 12).name
        self.assertEqual(logical, f"{home / '.builds/odin' / leaf}\n")
        self.assertNotIn(str(target), logical)
        default = self.python(project, ODIN_PATHS, env=env).stdout
        self.assertEqual(default, f"{target / 'odin' / leaf}\n")
        path = Path(logical.strip())
        self.assertTrue(path.is_dir())
        self.assert_same_dir(path, default.strip())
        self.assertEqual(sorted(p.name for p in target.iterdir()), ["odin"])
        self.assertEqual(sorted(p.name for p in (target / "odin").iterdir()), [leaf])

    def test_logical_custom_root_and_relative_dotdot(self):
        project = self.generate("logical-custom")
        home, env = self.logical_env("custom")
        target = self.base / "custom physical target"
        target.mkdir()
        link = self.base / "custom link"
        link.symlink_to(target)
        leaf = self.expected(project, Path("."), 12).name
        root = link / "root with space"
        run_env = dict(env, ODIN_BUILD_ROOT=str(root))
        logical = self.python(project, ODIN_PATHS, "--logical", env=run_env).stdout
        self.assertEqual(logical, f"{root / leaf}\n")
        self.assertNotIn(str(target), logical)
        default = self.python(project, ODIN_PATHS, env=run_env).stdout
        self.assertEqual(default, f"{target / 'root with space' / leaf}\n")
        self.assert_same_dir(logical.strip(), default.strip())
        self.assertFalse((home / ".builds").exists())

        # Relative root: "link/.." reaches the link target's parent, not the cwd.
        cwd = self.base / "relative cwd"
        cwd.mkdir()
        deep = self.base / "deep parent" / "inner"
        deep.mkdir(parents=True)
        (cwd / "hop").symlink_to(deep)
        relative = "hop/../out dir"
        run_env = dict(env, ODIN_BUILD_ROOT=relative)
        logical = self.python(cwd, project / ODIN_PATHS, "--logical", env=run_env).stdout
        self.assertEqual(logical, f"{cwd}/{relative}/{leaf}\n")
        physical = deep.parent / "out dir" / leaf
        self.assert_same_dir(logical.strip(), physical)
        self.assertEqual(self.python(cwd, project / ODIN_PATHS, env=run_env).stdout,
                         f"{physical}\n")
        self.assertFalse(os.path.lexists(cwd / "out dir"))

    def test_build_dir_api_names_and_hashes(self):
        project = self.generate("logical-api")
        home, env = self.logical_env("api", ODIN_BUILD_ROOT=str(self.base / "api root" / "nested"))
        code = (
            "import sys; sys.path.insert(0, sys.argv[1]); from odin_paths import build_dir; "
            "print(*(build_dir(p) for p in sys.argv[2:]), sep='\\n')"
        )
        package = project / "pkg"
        package.mkdir()
        single = project / "single.odin"
        single.write_text("package single\n")
        suffixed = project / "dir.odin"
        suffixed.mkdir()
        args = [package, single, suffixed]
        command = [sys.executable, "-I", "-B", "-c", code, str(project / "scripts"),
                   *map(str, args)]
        outputs = []
        for _ in range(2):
            outputs.append(self.invoke(project, *command, env=env).stdout.splitlines())
        self.assertEqual(outputs[0], outputs[1])
        for path, stem, source in zip(outputs[0], ("pkg", "single", "dir.odin"), args):
            digest = hashlib.sha256(os.fsencode(source.resolve())).hexdigest()[:12]
            self.assertEqual(path, str(self.base / "api root" / "nested" / f"{stem}-{digest}"))
            self.assertTrue(Path(path).is_dir())
            self.assertEqual(os.stat(path).st_mode & 0o077, 0)

    def test_logical_rejects_other_flags_without_creating_root(self):
        project = self.generate("logical-flags")
        home, env = self.logical_env("flags", ODIN_BUILD_ROOT=str(self.base / "fresh root"))
        for flag in ("--unknown", "--log", "--logical=1", "-l"):
            result = self.python(project, ODIN_PATHS, flag, env=env, status=2)
            self.assertEqual(result.stdout, "")
            self.assertFalse(os.path.lexists(self.base / "fresh root"))
        self.python(project, ODIN_PATHS, "--logical", "--logical", env=env, status=2)
        self.assertFalse(os.path.lexists(self.base / "fresh root"))

    def test_logical_expands_tilde_root_through_home_alias(self):
        project = self.generate("logical-tilde")
        real = self.base / "tilde real home"
        real.mkdir()
        alias = self.base / "tilde home alias"
        alias.symlink_to(real)
        env = dict(self.env, HOME=str(alias), ODIN_BUILD_ROOT="~/tilde root")
        leaf = self.expected(project, Path("."), 12).name
        logical = self.python(project, ODIN_PATHS, "--logical", env=env).stdout
        self.assertEqual(logical, f"{alias / 'tilde root' / leaf}\n")
        self.assertNotIn(str(real), logical)
        self.assertEqual(self.python(project, ODIN_PATHS, env=env).stdout,
                         f"{real / 'tilde root' / leaf}\n")
        self.assert_same_dir(logical.strip(), real / "tilde root" / leaf)

    def test_unusable_root_fails_cleanly_in_both_modes(self):
        project = self.generate("logical-blocked")
        blocker = self.base / "blocker file"
        blocker.write_text("not a directory\n")
        home, env = self.logical_env("blocked", ODIN_BUILD_ROOT=str(blocker / "root"))
        for args in ((), ("--logical",)):
            result = self.python(project, ODIN_PATHS, *args, env=env, status=1)
            self.assertEqual(result.stdout, "")
            self.assertNotIn("Traceback", result.stderr)
            self.assertTrue(result.stderr.startswith("odin_paths.py: "))
        self.assertEqual(blocker.read_text(), "not a directory\n")


if __name__ == "__main__":
    unittest.main()
