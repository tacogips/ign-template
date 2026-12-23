"""Exercise the Swift CLI signing workflow after an actual local ign checkout."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


TEMPLATE = Path(__file__).resolve().parents[1] / "swift-v1"


class GeneratedSwiftTest(unittest.TestCase):
    def test_optional_xcode_signing(self):
        with tempfile.TemporaryDirectory(prefix="swift fixture ") as tmp:
            project = Path(tmp) / "swift-provision"
            command = ["ign", "checkout", str(TEMPLATE), str(project)]
            variables = json.loads((TEMPLATE / "ign-template.json").read_text())["variables"]
            for name, spec in variables.items():
                value = spec["default"].replace("{current_dir}", project.name)
                command.extend(["--var", f"{name}={value}"])
            subprocess.run(command, check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)

            for name in ("scripts/build-xcode.py", "scripts/test_build_xcode.py", "verification/cli-signing.md"):
                self.assertEqual((project / name).read_bytes(), (TEMPLATE / name).read_bytes(), name)
            self.assertIn('[tasks."build:xcode"]', (project / "mise.toml").read_text())
            for path in ("README.md", "AGENTS.md", ".codex/skills/ios-ipados-app-deploy/SKILL.md",
                         ".claude/skills/ios-ipados-app-deploy/SKILL.md"):
                self.assertIn("verification/cli-signing.md", (project / path).read_text(), path)
            ignores = (project / ".gitignore").read_text().splitlines()
            for pattern in ("Local.xcconfig", "*.p8", "*.p12", "*.mobileprovision", "*.provisionprofile"):
                self.assertIn(pattern, ignores)
            # The generated tests provide their own mock tool and credentials.
            subprocess.run([sys.executable, "-B", "scripts/test_build_xcode.py"], cwd=project, check=True)


if __name__ == "__main__":
    unittest.main()
