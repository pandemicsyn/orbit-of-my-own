# Mac releases

Use [the release script](script/release_macos.py) on an Apple silicon Mac with Xcode 26 or
newer and Python 3.9 or newer. Run the commands below from the repository root.

## Make a local disk image

```sh
./script/release_macos.py 0.1.0-beta.1
```

The default builds the current working tree, including uncommitted changes.
Open the `-local.dmg` under `build/releases/v0.1.0-beta.1-local/` to see the
game, Applications shortcut and licenses. The app has an ad hoc signature for
local use. This command needs no accounts and makes no uploads.

## Set up distribution once

1. In Xcode's account settings, select your Apple Developer Program team
   and open **Manage Certificates**. Create a [Developer ID Application
   certificate](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/),
   or import an existing one with its private key
   into the Mac's keychain. If you have certificates for multiple teams, set
   `ORBIT_TEAM_ID` to the ten-character team ID you want to use.
2. Save credentials for Apple's notary service in Keychain using the command
   below. Enter your Apple Account email, team ID and an
   [app-specific password](https://support.apple.com/en-us/102654) at the
   prompts. To use an existing profile, set `ORBIT_NOTARY_PROFILE` to its name.
3. For GitHub uploads, sign in with `gh auth login` using an account with
   write access to `pandemicsyn/orbit-of-my-own`.
4. For public updates, use the Orbit [Sparkle signing key](#mac-update-signing).
   The key already exists on the original publishing Mac.

```sh
xcrun notarytool store-credentials orbit-of-my-own
```

### Optional 1Password credentials

An App Store Connect API key stored in 1Password can replace step 2. Save the
original `.p8` file as an attachment, sign in to the 1Password CLI and set
these values in your shell. Substitute your own reference and IDs.

```sh
export ORBIT_NOTARY_KEY_REF='op://Development/Orbit Notary/AuthKey.p8'
export ORBIT_NOTARY_KEY_ID='YOUR_KEY_ID'
export ORBIT_NOTARY_ISSUER='YOUR_ISSUER_UUID'
```

Omit the issuer for an individual key. Team keys require it. The script reads
the attachment into a private temporary directory only for notarization and
removes it afterward. Unset `ORBIT_NOTARY_KEY_REF` to use Keychain again.
The Developer ID signing certificate and private key still belong in Keychain.

## Share a build

For the first playtest, commit and push the version you want to share.
From a clean checkout, run the following command.

```sh
./script/release_macos.py 0.1.0-beta.1 --draft
```

The script checks that the app contains only the arm64 slice, verifies the
signature on the Mac app, signs the DMG, submits the DMG to Apple,
attaches the accepted notarization ticket and checks it with Gatekeeper.
It saves the DMG and its SHA-256 checksum in `build/releases/v0.1.0-beta.1/`
and uploads both to an unpublished GitHub release for the exact commit.
The [signed update entry](script/mac_appcast.py) stays next to the DMG on the
publishing Mac. A draft never notifies installed games. After publishing a
draft in GitHub, run `./script/release_macos.py 0.1.0-beta.1 --publish-feed`
with the same version to notify players. Share the
[Releases page](https://github.com/pandemicsyn/orbit-of-my-own/releases)
or the DMG link. Published prereleases are public.

You can supply playtest notes and known issues before uploading. Save them
in `build/playtest.md` (ignored by Git) and add `--notes-file build/playtest.md`
to the draft or publish command. The script appends the installation
instructions and license links. The notes supplied at build time are also
embedded in the signed update. Later edits on GitHub affect the release page only.

Keep the `.dSYM.zip` next to the signed build. It contains Xcode's debug
symbols for interpreting crash reports from that build and stays on your Mac.

For a normal release, run the following with the new version and your notes.

```sh
./script/release_macos.py 0.1.0-beta.16 --publish --notes-file build/playtest.md
```

| Option | Result |
| --- | --- |
| `--local` (default) | Local preview with no Apple or GitHub upload |
| `--notarize` | Signed, notarized DMG to share directly, with no GitHub upload |
| `--draft` | Signed, notarized DMG uploaded to a GitHub draft for review |
| `--publish` | Publish the signed and notarized DMG to GitHub, then announce it to installed Macs |
| `--publish-feed` | Announce a published draft or retry the feed step using the existing DMG and signed XML. No rebuild or notarization |

Use a version such as `0.1.0` for a stable release. Suffixes like `-alpha.1`,
`-beta.2` and `-rc.1` mark a GitHub prerelease. A maintenance build between
playtests may append one more number, as in `0.1.0-beta.15.1`. GitHub tags include the
`v` prefix. The app uses the numeric version and the commit count as its
build number. Each release needs a new commit and a higher build number.
The release script only writes to the release and the feed branch. It leaves
the source branch and Xcode project alone.

See [Apple's direct distribution guide](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)
and [GitHub's release command](https://cli.github.com/manual/gh_release_create)
for the underlying tools.

## Mac update signing

Xcode resolves [Sparkle 2](https://sparkle-project.org/documentation/)
from the app project's pinned Swift package. The Mac target uses its installer
and downloader services. The iOS target has no Sparkle dependency at runtime.
The release build exports a Developer ID archive and checks the signature,
timestamp and hardened runtime of each nested executable. Only distribution
builds set `OrbitReleaseVersion`. Development apps, local DMGs and the
`--orbit-mcp` entry point never start an updater.

The separate Ed25519 key belongs to Keychain account
`com.pandemicsyn.SpaceTrader` under `https://sparkle-project.org`.
[MacUpdates.plist](SpaceTrader/App/MacUpdates.plist) pins its public half.
Keep an encrypted backup of the signing key in a secure location. When changing
publisher Macs, follow [Sparkle's key transfer instructions](https://sparkle-project.org/documentation/)
with the same `--account com.pandemicsyn.SpaceTrader` for export and import.
Never commit the private key. A newly generated key cannot sign updates for
the installed base.

The app requires a signed feed bound to its bundle ID and verifies the disk
image before extraction. The publishing script signs the final stapled image
and retains its signed XML entry in `build/releases/v<VERSION>/`. Keep both
files until the feed update succeeds. It checks the public release's asset
metadata before publishing and uses the current feed revision to guard against
concurrent releases. If the release succeeds but the feed update fails,
retry with `--publish-feed` and the original version.

GitHub Pages serves [appcast.xml](https://pandemicsyn.github.io/orbit-of-my-own/appcast.xml)
from the root of the dedicated `gh-pages` branch. Leave `.nojekyll` in place.
Only the release script should modify the signed XML. A new Pages deployment
may take a few minutes to appear. Prereleases use the `beta` channel. Stable
releases have no channel tag, so both audiences see them.

Run these checks from the repository root. The publication test uses a
disposable signing key and simulated GitHub responses, without accessing your
Keychain or publishing a build.

```sh
xcodebuild -resolvePackageDependencies -project SpaceTrader.xcodeproj \
  -scheme SpaceTrader -derivedDataPath build/UpdateTests
SPARKLE_TEST_TOOLS="$PWD/build/UpdateTests/SourcePackages/artifacts/sparkle/Sparkle/bin" \
  python3 -m unittest -v script.test_mac_appcast
```
