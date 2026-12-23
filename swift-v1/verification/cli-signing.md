# Building an optional Xcode app from Terminal

This template starts with a SwiftPM command-line tool. The signing helper is for
projects that add an Xcode app or workspace. Install Xcode and select its developer
tools. Replace the example paths, schemes and destinations with those of your app.
Take care to track your Xcode project sources if you add them. The default SwiftPM
`.gitignore` excludes generated projects and workspaces.

```bash
mise run build:xcode -- --project Apps/Example.xcodeproj --scheme ExampleMac \
  --destination 'platform=macOS'
python3 scripts/build-xcode.py --workspace Apps/Example.xcworkspace --scheme ExamplePhone \
  --destination 'generic/platform=iOS'
```

The default configuration is Debug and the output directory is
`.build/xcode-development`. Use `--configuration` and `--derived-data` to change them.
Confirm the product's signature with `codesign --verify --deep --strict`.
Signing and device launch are separate checks. To test the helper offline, run
`python3 -B scripts/test_build_xcode.py`. The tests substitute a local test
executable for `xcodebuild` and use simulated credentials.

## Choosing CLI authentication

Run `python3 scripts/build-xcode.py --help` for the same arguments as the
`build:xcode` mise task. Use an Apple Development identity with its private key
in the local keychain. Set the development team in the Xcode target or an ignored
`Local.xcconfig`. When provisioning, the helper can also read `APPLE_TEAM_ID`.
Use automatic signing on the app target for Xcode-managed profiles.

| Option | Effect |
| --- | --- |
| No provisioning options | Build using local signing assets. Leave the developer account unchanged. |
| `--provision team-key` | Allow profile updates through App Store Connect. No interactive Xcode login is required. |
| `--provision account` | Allow the same updates through a signed-in Xcode account. |
| `--register-device` | With either provisioning option, additionally allow Xcode to register the selected physical destination. |

Provisioning can create or change signing assets on the selected team.
Registration uses one of the team's [annual device slots](https://developer.apple.com/help/account/devices/devices-overview/).
Use `platform=macOS` for this Mac or `platform=iOS,id=DEVICE_ID` for a connected
iPhone or iPad when registering. Generic and Simulator destinations cannot be
registered. Keep device identifiers and profile contents out of shared output.

### Team API key

Use a team key with provisioning access. [Apple documents the Xcode CLI flags](https://developer.apple.com/videos/play/wwdc2021/10204/?time=866)
and [the limits of individual keys](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api).
Individual keys cannot use provisioning endpoints. An app-specific password for
uploads or notarization also cannot provision a device. A team API key authorizes
requests to Apple. The code-signing identity signs the app.

Configure the following names in a dedicated signing environment or Kinko profile.
Keep any individual upload key in its own profile. Never relabel an individual key
as a team key.

| Name | Source |
| --- | --- |
| `APP_STORE_CONNECT_API_KEY_TYPE` | Set to `team` for an actual team key |
| `APP_STORE_CONNECT_API_KEY_ID` | App Store Connect key ID |
| `APP_STORE_CONNECT_ISSUER_ID` | App Store Connect issuer ID |
| `APP_STORE_CONNECT_API_KEY_PATH` | Absolute path to the protected `.p8` file outside the checkout |
| `APP_STORE_CONNECT_API_PRIVATE_KEY` | Alternative to the file path, supplied directly by a secret manager |

Supply exactly one key source. The helper requires a declared team key and
complete inputs before calling Xcode. Apple verifies the key and its permissions.
The helper translates them to `-authenticationKeyPath`, `-authenticationKeyID` and
`-authenticationKeyIssuerID`. Inline key material is written to a private temporary
file with mode 0600 and removed when the command returns, including failed builds.
Build phases do not inherit those secret variables. Avoid shell tracing and do not
publish Xcode build logs.

The next example assumes a preconfigured Kinko profile called `signing`. Change
the profile or project paths to match your checkout. For an existing protected
key file, replace `APP_STORE_CONNECT_API_PRIVATE_KEY` with `APP_STORE_CONNECT_API_KEY_PATH`
in the allowlist.

```bash
kinko --profile signing exec \
  --env APP_STORE_CONNECT_API_KEY_TYPE,APP_STORE_CONNECT_API_KEY_ID,APP_STORE_CONNECT_ISSUER_ID,APP_STORE_CONNECT_API_PRIVATE_KEY \
  -- python3 scripts/build-xcode.py --project Apps/Example.xcodeproj --scheme ExampleMac \
     --destination 'platform=macOS' --provision team-key
```

For a registered Mac using an already signed-in account, omit the Kinko wrapper
and change `--provision team-key` to `--provision account`. If the CLI reports
that the destination must be registered, review the team and available device
slots before adding `--register-device`. Once the profiles are installed, omit
both options for normal rebuilds. This helper only invokes the build action.
Archiving, exporting, notarizing and publishing have separate workflows.
