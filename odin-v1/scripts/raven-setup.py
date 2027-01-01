"""Initialize the generated checkout's pinned Raven submodule."""
from pathlib import Path
import subprocess
import sys
import tomllib

ROOT = Path(__file__).resolve().parents[1]
RAVEN = Path("vendor/raven")


def revision():
    with (ROOT / "mise.toml").open("rb") as config:
        return tomllib.load(config)["vars"]["raven_revision"]


def git(*args, capture=False):
    result = subprocess.run(
        ["git", *args], cwd=ROOT, check=True, text=True,
        stdout=subprocess.PIPE if capture else None,
    )
    return result.stdout.strip() if capture else None


def setup():
    if not (ROOT / ".git").exists():
        git("init")

    entries = git("ls-files", "--stage", "--", str(RAVEN), capture=True)
    if not entries:
        git("add", "--", ".gitmodules")
        git("update-index", "--add", "--cacheinfo", f"160000,{revision()},{RAVEN}")
    elif len(entries.splitlines()) != 1 or not entries.startswith("160000 ") or not entries.endswith(f" 0\t{RAVEN}"):
        raise ValueError(f"{RAVEN} must be a Git submodule")

    git("submodule", "update", "--init", "--", str(RAVEN))


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["--revision"]:
            print(revision())
        else:
            setup()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Raven setup: {error}")
