"""Check that generated projects keep build output under the shared builds root."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
OUTPUTS = {
    "rust-v1": [("cargo-target", "target")],
    "tauri-v1": [("cargo-target", "target"), ("cargo-target", "src-tauri/target")],
    "swift-v1": [("swift", ".build")],
    "ios-app-v1": [("swift", ".build"), ("swift", "DerivedData")],
}


class GeneratedBuildsDirTest(unittest.TestCase):
    def test_output_placement(self):
        for template, outputs in OUTPUTS.items():
            with self.subTest(template=template), tempfile.TemporaryDirectory(prefix="builds fixture ") as tmp:
                project, root = Path(tmp) / "sample-app", Path(tmp) / "external builds"
                # Local, untracked build output is not part of the template.
                source = Path(tmp) / "template"
                shutil.copytree(ROOT / template, source, symlinks=True, ignore=shutil.ignore_patterns(".build", "target"))
                command = ["ign", "checkout", str(source), str(project)]
                variables = json.loads((source / "ign-template.json").read_text())["variables"]
                for name, spec in variables.items():
                    value = spec.get("default", False if spec["type"] == "bool" else "sample")
                    text = str(value).lower() if isinstance(value, bool) else str(value)
                    command.extend(["--var", f"{name}={text.replace('{current_dir}', project.name)}"])
                subprocess.run(command, cwd=tmp, check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
                subprocess.run(["git", "init", "-q"], cwd=project, check=True)

                def run(mode, kind, output, builds_root=root):
                    return subprocess.run(["bash", "scripts/builds-dir.sh", mode, kind, output], cwd=project,
                                          env={**os.environ, "BUILDS_ROOT": str(builds_root)},
                                          capture_output=True, text=True)

                destinations = set()
                for kind, output in outputs:
                    path = project / output
                    for _ in range(2):
                        result = run("prepare", kind, output)
                        self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertTrue(path.is_symlink())
                    self.assertEqual(path.resolve().parent, (root / kind).resolve())
                    marker = Path(f"{path.resolve()}.source")
                    self.assertEqual(marker.read_text().strip(), str(project.resolve()))
                    destinations.add(path.resolve())
                    subprocess.run(["git", "check-ignore", "-q", output], cwd=project, check=True)
                self.assertEqual(len(destinations), len(outputs))

                kind, output = outputs[0]
                path, destination = project / output, (project / output).resolve()
                (path / "artifact").write_text("x")
                self.assertEqual(run("clean", kind, output).returncode, 0)
                self.assertFalse(os.path.lexists(path) or destination.exists())
                self.assertFalse(Path(f"{destination}.source").exists())

                # A link to somewhere else is reported, and clean never empties its target.
                other = Path(tmp) / "other"
                other.mkdir()
                (other / "keep").write_text("x")
                path.symlink_to(other)
                self.assertNotEqual(run("prepare", kind, output).returncode, 0)
                self.assertEqual(run("clean", kind, output).returncode, 0)
                self.assertTrue((other / "keep").exists())

                # An existing local directory is preserved.
                path.mkdir()
                (path / "keep").write_text("x")
                self.assertEqual(run("prepare", kind, output).returncode, 0)
                self.assertTrue((path / "keep").exists() and not path.is_symlink())
                shutil.rmtree(path)

                # An unmounted volume (dangling root link) fails instead of using local disk.
                dangling = Path(tmp) / "unmounted"
                dangling.symlink_to(Path(tmp) / "missing" / "volume")
                self.assertNotEqual(run("prepare", kind, output, dangling).returncode, 0)
                self.assertFalse(os.path.lexists(path))


if __name__ == "__main__":
    unittest.main()
