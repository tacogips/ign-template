#!/usr/bin/env python3
"""Exercise a synthetic xcodebuild in isolation. No Apple account or Xcode is required."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

HELPER = Path(__file__).resolve().with_name('build-xcode.py')


class BuildTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='mock project ')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / 'Project Space.xcodeproj').mkdir()
        self.record = self.root / 'record.json'
        stub = self.root / 'xcodebuild'
        stub.write_text('#!/bin/sh\nexec "$MOCK_PYTHON" "$MOCK_SCRIPT" "$@"\n')
        program = self.root / 'stub.py'
        program.write_text('''import json, os, pathlib, stat, sys
args = sys.argv[1:]
record = {"args": args, "env": sorted(os.environ)}
if "-authenticationKeyPath" in args:
    p = pathlib.Path(args[args.index("-authenticationKeyPath") + 1])
    record.update(key_path=str(p), key=p.read_text(), mode=stat.S_IMODE(p.stat().st_mode))
pathlib.Path(os.environ["MOCK_RECORD"]).write_text(json.dumps(record))
print("CHILD_SECRET_SENTINEL " + os.environ.get("MOCK_OUTPUT", ""))
sys.exit(int(os.environ.get("MOCK_EXIT", "0")))
''')
        stub.chmod(0o755)
        self.env = {'PATH': str(self.root), 'TMPDIR': str(self.root), 'MOCK_RECORD': str(self.record),
                    'MOCK_PYTHON': sys.executable, 'MOCK_SCRIPT': str(program)}
        self.base = ['--project', str(self.root / 'Project Space.xcodeproj'),
                     '--scheme', 'Scheme Space', '--destination', 'platform=macOS']

    def run_helper(self, *args, env=None):
        return subprocess.run([sys.executable, '-B', str(HELPER), *self.base, *args],
                              env={**self.env, **(env or {})}, capture_output=True, text=True)

    def record_data(self):
        return json.loads(self.record.read_text())

    def team(self, **extra):
        return {'APP_STORE_CONNECT_API_KEY_TYPE': 'team', 'APP_STORE_CONNECT_API_KEY_ID': 'KEY_SENTINEL',
                'APP_STORE_CONNECT_ISSUER_ID': 'ISSUER_SENTINEL', **extra}

    def test_default_and_account(self):
        result = self.run_helper(env={'APP_STORE_CONNECT_API_KEY_TYPE': 'individual', 'APPLE_TEAM_ID': 'TEAM_SENTINEL'})
        self.assertEqual(result.returncode, 0, result.stderr)
        args = self.record_data()['args']
        self.assertNotIn('-allowProvisioningUpdates', args)
        self.assertNotIn('DEVELOPMENT_TEAM=TEAM_SENTINEL', args)
        self.assertNotIn('CHILD_SECRET_SENTINEL', result.stdout + result.stderr)
        result = self.run_helper('--provision', 'account', env={'APPLE_TEAM_ID': ' TEAM_SENTINEL\n'})
        self.assertEqual(result.returncode, 0, result.stderr)
        args = self.record_data()['args']
        self.assertIn('-allowProvisioningUpdates', args)
        self.assertIn('DEVELOPMENT_TEAM=TEAM_SENTINEL', args)
        self.assertNotIn('-allowProvisioningDeviceRegistration', args)
        self.assertNotIn('-authenticationKeyPath', args)

    def test_team_inline_cleanup_and_child_environment(self):
        for code in (0, 7):
            with self.subTest(code=code):
                credentials = self.team(APP_STORE_CONNECT_API_PRIVATE_KEY='LINE1\\nLINE2' if code else 'LINE1\nLINE2',
                                        APPLE_PASSWORD='PASSWORD_SENTINEL', APPLE_ID='ID_SENTINEL',
                                        APPLE_TEAM_ID=' TEAM_SENTINEL ', MOCK_EXIT=str(code),
                                        MOCK_OUTPUT='authentication')
                result = self.run_helper('--provision', 'team-key', env=credentials)
                self.assertEqual(result.returncode, code)
                data = self.record_data()
                self.assertEqual(data['key'], 'LINE1\nLINE2\n')
                self.assertEqual(data['mode'], 0o600)
                self.assertFalse(Path(data['key_path']).exists())
                self.assertFalse(Path(data['key_path']).parent.exists())
                args = data['args']
                self.assertIn('DEVELOPMENT_TEAM=TEAM_SENTINEL', args)
                self.assertIn('-allowProvisioningUpdates', args)
                self.assertEqual(args[args.index('-authenticationKeyID') + 1], 'KEY_SENTINEL')
                self.assertEqual(args[args.index('-authenticationKeyIssuerID') + 1], 'ISSUER_SENTINEL')
                self.assertNotIn('LINE1', str(args))
                self.assertNotIn('LINE1', result.stdout + result.stderr)
                self.assertNotIn('SENTINEL', result.stdout + result.stderr)
                self.assertNotIn('-allowProvisioningDeviceRegistration', data['args'])
                self.assertFalse(any(k.startswith(('APP_STORE_CONNECT_', 'APPLE_')) for k in data['env']))
                self.assertNotIn('CHILD_SECRET_SENTINEL', result.stdout + result.stderr)
                if code:
                    self.assertIn('exit 7', result.stderr)
                    self.assertIn('provisioning access', result.stderr)

    def test_team_file_and_registration(self):
        key = self.root / 'key space.p8'
        key.write_text('FILE_SENTINEL')
        result = self.run_helper('--provision', 'team-key', '--register-device',
                                 env=self.team(APP_STORE_CONNECT_API_KEY_PATH='~/key space.p8', HOME=str(self.root)))
        self.assertEqual(result.returncode, 0, result.stderr)
        data = self.record_data()
        self.assertEqual(data['key_path'], str(key.resolve()))
        self.assertEqual(data['key'], 'FILE_SENTINEL')
        self.assertTrue(key.exists())
        self.assertIn('-allowProvisioningDeviceRegistration', data['args'])

    def test_workspace_and_specific_device(self):
        path = self.root / 'An App.xcworkspace'
        path.mkdir()
        self.base[:2] = ['--workspace', str(path)]
        self.base[-1] = 'platform=iOS,name=Fixture Phone'
        result = self.run_helper('--provision', 'account', '--register-device',
                                 '--derived-data', 'out dir', '--configuration', 'Release',
                                 env={'APPLE_TEAM_ID': '  '})
        self.assertEqual(result.returncode, 0, result.stderr)
        args = self.record_data()['args']
        self.assertEqual(args, ['-quiet', '-workspace', str(path), '-scheme', 'Scheme Space',
                                '-configuration', 'Release', '-destination', self.base[-1],
                                '-derivedDataPath', 'out dir', '-allowProvisioningUpdates',
                                '-allowProvisioningDeviceRegistration', 'build'])
        self.base[-1] = 'platform=iOS,id=fixture'
        self.assertEqual(self.run_helper('--provision', 'account', '--register-device').returncode, 0)
        self.assertIn(self.base[-1], self.record_data()['args'])

    def test_no_registration_for_generic_or_simulator(self):
        for dest in ['generic/platform=iOS', 'generic/platform=macOS', 'platform=iOS',
                     'platform=iOS Simulator,name=Simulator', 'platform=iOS,id=',
                     'platform=macOS,name=Any Mac', 'platform=iOS,name=Any iOS Device',
                     'platform=iOS,id=dvtdevice-DVTiOSDevicePlaceholder-iphoneos:placeholder',
                     'platform=macOS,platform=iOS Simulator', 'platform=iOS,name=Fixture,id=other']:
            with self.subTest(dest=dest):
                self.base[-1] = dest
                self.assertNotEqual(self.run_helper('--provision', 'account', '--register-device').returncode, 0)
                self.assertFalse(self.record.exists())

    def test_invalid_project_or_workspace(self):
        for inputs in (['--workspace', ''], ['--project', ''], ['--project', '.'],
                       ['--project', 'missing.xcodeproj'], ['--workspace', self.base[1]],
                       ['--project', self.base[1], '--workspace', 'Example.xcworkspace']):
            with self.subTest(inputs=inputs):
                self.base = [*inputs, '--scheme', 'App', '--destination', 'platform=macOS']
                self.assertEqual(self.run_helper().returncode, 2)
                self.assertFalse(self.record.exists())

    def test_error_hints_do_not_repeat_diagnostics(self):
        for message, hint in [('No Accounts', 'signed-in'), ('must be registered', 'team quota'),
                              ('No profiles for', 'matching profile'), ('requires a development team', 'team'),
                              ('No signing certificate', 'private key'), ('unrecognized', 'report navigator')]:
            with self.subTest(message=message):
                args = [] if message == 'unrecognized' else ['--provision', 'account']
                result = self.run_helper(*args, env={'MOCK_EXIT': '65', 'MOCK_OUTPUT': message})
                self.assertEqual(result.returncode, 65)
                self.assertIn(hint, result.stderr)
                self.assertNotIn('SENTINEL', result.stderr + result.stdout)

    def test_missing_tool_cleans_up_inline_key(self):
        (self.root / 'xcodebuild').unlink()
        result = self.run_helper('--provision', 'team-key',
                                 env=self.team(APP_STORE_CONNECT_API_PRIVATE_KEY='SENTINEL'))
        self.assertEqual(result.returncode, 1)
        self.assertIn('command-line tools', result.stderr)
        self.assertNotIn('SENTINEL', result.stdout + result.stderr)
        self.assertEqual(list(self.root.glob('xcode-sign-*')), [])

    def test_validation_precedes_invocation(self):
        team = ['--provision', 'team-key']
        cases = [
            (['--register-device'], {}),
            (team, {}),
            (team, self.team(APP_STORE_CONNECT_API_KEY_TYPE='individual', APP_STORE_CONNECT_API_PRIVATE_KEY='SENTINEL')),
            (team, self.team(APP_STORE_CONNECT_API_PRIVATE_KEY='SENTINEL', APP_STORE_CONNECT_API_KEY_PATH='missing')),
            (team, self.team(APP_STORE_CONNECT_API_KEY_PATH='missing')),
            (team, self.team(APP_STORE_CONNECT_API_KEY_PATH=str(self.root))),
            (team, self.team(APP_STORE_CONNECT_ISSUER_ID='', APP_STORE_CONNECT_API_PRIVATE_KEY='SENTINEL')),
            (team, self.team(APP_STORE_CONNECT_API_KEY_ID='', APP_STORE_CONNECT_API_PRIVATE_KEY='SENTINEL')),
            (team, self.team()),
        ]
        for args, env in cases:
            with self.subTest(args=args, env=env):
                self.record.unlink(missing_ok=True)
                result = self.run_helper(*args, env=env)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.record.exists())
                self.assertNotIn('SENTINEL', result.stderr)


if __name__ == '__main__':
    unittest.main()
