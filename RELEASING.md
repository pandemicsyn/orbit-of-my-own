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
Open the draft, add your playtest notes and click **Publish release** when
ready. Share the [Releases page](https://github.com/pandemicsyn/orbit-of-my-own/releases)
or the DMG link. Published prereleases are public.

You can supply playtest notes and known issues before uploading. Save them
in `build/playtest.md` (ignored by Git) and add `--notes-file build/playtest.md`
to the draft or publish command. The script appends the installation
instructions and license links.

Keep the `.dSYM.zip` next to the signed build. It contains Xcode's debug
symbols for interpreting crash reports from that build and stays on your Mac.

Each command builds a new disk image. Choose one mode per release.

| Option | Result |
| --- | --- |
| `--local` (default) | Local preview with no Apple or GitHub upload |
| `--notarize` | Signed, notarized DMG to share directly, with no GitHub upload |
| `--draft` | Signed, notarized DMG uploaded to a GitHub draft for review |
| `--publish` | Signed, notarized DMG published immediately in a new public GitHub release |

Use a version such as `0.1.0` for a stable release. Suffixes like `-alpha.1`,
`-beta.2` and `-rc.1` mark a GitHub prerelease. GitHub tags include the
`v` prefix. The app uses the numeric version and the commit count as its
build number. The script does not edit the Xcode project or push commits.

See [Apple's direct distribution guide](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)
and [GitHub's release command](https://cli.github.com/manual/gh_release_create)
for the underlying tools.
