"""Exercise Raven preparation and checkout isolation with local ign and Odin."""
import hashlib
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
DEPS = Path(".agents/skills/odin-package-design/scripts/deps.py")
RESOLVER = Path("cli/build_paths.py")
ODIN_PATHS = Path("scripts/odin_paths.py")


class GeneratedRavenTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory(prefix="odin fixture ")
        cls.addClassCleanup(tmp.cleanup)
        cls.base = Path(tmp.name).resolve()
        cls.home = cls.base / "home"
        cls.home.mkdir()
        cls.tools = cls.base / "bin"
        cls.tools.mkdir()
        for name in ("python", "python3"):
            (cls.tools / name).symlink_to(sys.executable)
        cls.env = dict(os.environ, HOME=str(cls.home),
                       PATH=str(cls.tools) + os.pathsep + os.environ["PATH"])
        for name in ("ODIN_BUILD_ROOT", "RAVEN_BUILD_ROOT", "XDG_CONFIG_HOME"):
            cls.env.pop(name, None)
        cls.compiler = shutil.which("odin")
        if cls.compiler is None:
            raise RuntimeError("Odin must be on PATH")
        initial = cls.generate("native")
        cls.raven = cls.tools / "raven"
        subprocess.run([cls.compiler, "build", "cli", f"-out:{cls.raven}"],
                       cwd=initial, env=cls.env, check=True)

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
        return project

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
        for result in (self.python(project, RESOLVER, "--print-home", env=env),
                       self.invoke(project, self.raven, "home", env=env)):
            self.assertEqual(result.stdout.removesuffix("\n"), str(expected))

    def assert_compiles(self, project, work, env=None):
        result = self.python(project, DEPS, "counter", env=env)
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
        published = (active.lstat().st_ino, os.readlink(active))
        self.assertEqual(active.resolve(strict=True), home)
        self.assert_home(project, home)
        self.assertEqual(list(home.glob("deps.*")), [])
        self.assertEqual((apalache.lstat().st_ino, os.readlink(apalache)), original)

        self.assert_compiles(project, home, env)
        reports = [line.removeprefix("-export-dependencies-file:")
                   for line in log.read_text().splitlines()
                   if line.startswith("-export-dependencies-file:")]
        self.assertEqual(len(reports), 1)
        self.assertEqual(Path(reports[0]).parent.parent, home)
        self.assertEqual((active.lstat().st_ino, os.readlink(active)), published)
        self.assertEqual((apalache.lstat().st_ino, os.readlink(apalache)), original)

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
        self.assertIn("--print-home", agent)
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
        published = (active.lstat().st_ino, os.readlink(active))
        self.assert_home(project, home)
        self.assertEqual((apalache.lstat().st_ino, os.readlink(apalache)), original)

        second = self.invoke(project, "bash", "-c", command, env=env)
        self.assertEqual(second.stdout.strip(), str(alternate))
        trace = home / "trace"
        self.assertEqual((active / "trace").resolve(strict=True), trace)
        scratch = Path(trace.read_text().strip())
        self.assertEqual(scratch.parent, root)
        self.assertTrue(scratch.name.startswith("run."))
        self.assertFalse(scratch.exists())
        self.assertFalse((alternate / ".builds").exists())
        self.assertEqual((active.lstat().st_ino, os.readlink(active)), published)
        self.assertEqual((apalache.lstat().st_ino, os.readlink(apalache)), original)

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
                self.assert_compiles(project, home)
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
                self.assertIn("Raven output setup failed", result.stderr)
                self.assertEqual(entry.lstat().st_ino, original.st_ino)
                if kind == "dangling":
                    self.assertEqual(os.readlink(entry), "missing")
                else:
                    self.assertEqual(entry.read_text(), "occupied")
                if kind == "blocked":
                    self.assertFalse(os.path.lexists(active))

    def test_generic_helper_keeps_local_scratch(self):
        project = self.base / "generic"
        package = project / "counter"
        package.mkdir(parents=True)
        shutil.copyfile(ROOT / "odin-v1/counter/counter.odin", package / "counter.odin")
        result = self.python(project, ROOT / "odin-v1" / DEPS, "counter")
        self.assertIn("counter", result.stdout.splitlines())
        active = project / ".raven"
        self.assertTrue(active.is_dir())
        self.assertFalse(active.is_symlink())
        self.assertEqual(list(active.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
