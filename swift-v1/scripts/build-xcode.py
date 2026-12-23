#!/usr/bin/env python3
"""Build an optional Xcode app using installed profiles or explicit provisioning."""

import argparse
from contextlib import contextmanager
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def required(name):
    value = os.environ.get(name, "").strip()
    if not value:
        raise ValueError(f"Set {name} in the signing environment.")
    return value


@contextmanager
def signing_key():
    """Keep inline key material out of the command line, checkout and build settings."""
    if required("APP_STORE_CONNECT_API_KEY_TYPE") != "team":
        raise ValueError("Provisioning requires a team API key. Individual API keys cannot provision apps.")
    key_id = required("APP_STORE_CONNECT_API_KEY_ID")
    issuer = required("APP_STORE_CONNECT_ISSUER_ID")
    path = os.environ.get("APP_STORE_CONNECT_API_KEY_PATH", "").strip()
    inline = os.environ.get("APP_STORE_CONNECT_API_PRIVATE_KEY", "").strip()
    if bool(path) == bool(inline):
        raise ValueError("Set exactly one of APP_STORE_CONNECT_API_KEY_PATH or APP_STORE_CONNECT_API_PRIVATE_KEY.")
    options = ["-authenticationKeyID", key_id, "-authenticationKeyIssuerID", issuer, "-authenticationKeyPath"]
    if path:
        key = Path(path).expanduser().resolve()
        if not key.is_file() or not os.access(key, os.R_OK):
            raise ValueError("APP_STORE_CONNECT_API_KEY_PATH must point to a readable key file.")
        yield options + [str(key)]
        return
    with tempfile.TemporaryDirectory(prefix="xcode-sign-") as directory:
        key = Path(directory) / "AuthKey.p8"
        with os.fdopen(os.open(key, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as stream:
            stream.write(inline.replace("\\n", "\n") + "\n")
        yield options + [str(key)]


def registration_destination(destination):
    """Allow the local Mac or an explicitly selected physical Apple device."""
    fields = {}
    for part in destination.split(","):
        key, sep, value = part.strip().partition("=")
        if not sep or not value.strip() or key in fields or key not in {"platform", "name", "id", "arch", "variant"}:
            return False
        fields[key] = value.strip()
    platform = fields.get("platform")
    if platform not in {"macOS", "iOS"} or ("name" in fields and "id" in fields):
        return False
    selector = fields.get("name", fields.get("id", "")).casefold()
    if not selector:
        return platform == "macOS"
    return not (selector == "any" or selector.startswith("any ") or "placeholder" in selector)


def arguments():
    parser = argparse.ArgumentParser(description=__doc__)
    inputs = parser.add_mutually_exclusive_group(required=True)
    inputs.add_argument("--project", type=Path, help="Path to an .xcodeproj")
    inputs.add_argument("--workspace", type=Path, help="Path to an .xcworkspace")
    parser.add_argument("--scheme", required=True)
    parser.add_argument("--destination", required=True, help="platform=macOS or generic/platform=iOS")
    parser.add_argument("--configuration", default="Debug")
    parser.add_argument("--derived-data", default=".build/xcode-development")
    parser.add_argument("--provision", choices=("account", "team-key"),
                        help="Allow Xcode to update Apple signing assets using this authentication method.")
    parser.add_argument("--register-device", action="store_true",
                        help="Also allow registration of the selected development device with Apple.")
    args = parser.parse_args()
    path = args.project or args.workspace
    suffix = ".xcodeproj" if args.project else ".xcworkspace"
    if path.suffix != suffix or not path.is_dir():
        parser.error(f"Specify an existing {suffix} directory.")
    if not all(v.strip() for v in (args.scheme, args.configuration, args.destination, args.derived_data)):
        parser.error("Scheme, configuration, destination and derived data path must be nonempty.")
    if args.register_device:
        if not args.provision:
            parser.error("--register-device requires --provision.")
        if not registration_destination(args.destination):
            parser.error("Registration requires a specific Mac or iPhone/iPad destination.")
    return args


def invoke(command):
    # Build phases must not inherit the App Store Connect key or Apple passwords.
    env = {k: v for k, v in os.environ.items()
           if not k.startswith("APP_STORE_CONNECT_") and k not in {"APPLE_ID", "APPLE_PASSWORD", "APPLE_TEAM_ID"}}
    result = subprocess.run(command + ["build"], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if result.returncode:
        # Xcode diagnostics can include account, signing and device identifiers.
        output = result.stdout.lower()
        hints = (
            (b"no accounts", "Use a signed-in Xcode account or --provision team-key."),
            (b"must be registered", "Apple requires device registration. Review the team quota before enabling it."),
            (b"no profiles for", "Install a matching profile or choose an authorized provisioning method."),
            (b"requires a development team", "Select the development team in the project or local configuration."),
            (b"no signing certificate", "Check the local signing certificate and private key."),
            (b"authentication", "Check the selected account or team key and its provisioning access."),
        )
        hint = next((msg for fragment, msg in hints if fragment in output),
                    "Inspect the build in Xcode's local report navigator. Keep signing logs private.")
        print(f"Xcode build failed (exit {result.returncode}). {hint}", file=sys.stderr)
        return result.returncode
    print("Xcode build succeeded.")
    return 0


def main():
    args = arguments()
    source = ["-project", str(args.project)] if args.project else ["-workspace", str(args.workspace)]
    command = ["xcodebuild", "-quiet", *source, "-scheme", args.scheme, "-configuration", args.configuration,
               "-destination", args.destination, "-derivedDataPath", args.derived_data]
    if args.provision:
        command += ["-allowProvisioningUpdates"]
        team = os.environ.get("APPLE_TEAM_ID", "").strip()
        if team:
            command += ["DEVELOPMENT_TEAM=" + team]
    if args.register_device:
        command += ["-allowProvisioningDeviceRegistration"]
    if args.provision == "team-key":
        with signing_key() as flags:
            return invoke(command + flags)
    return invoke(command)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ValueError as exc:
        sys.exit(str(exc))
    except OSError:
        sys.exit("Check the Xcode command-line tools and local signing file permissions.")
