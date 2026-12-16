#!/usr/bin/env python3
"""Package An Orbit of My Own for macOS. See RELEASING.md for signing setup."""

import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

if __package__:
    from .mac_appcast import BUNDLE_ID, MacFeed, REPO, ROOT, TITLE
else:
    from mac_appcast import BUNDLE_ID, MacFeed, REPO, ROOT, TITLE

OUTPUT = ROOT / "build" / "releases"
VERSION = re.compile(
    r"(?:0|[1-9]\d*)(?:\.(?:0|[1-9]\d*)){2}(?:-(?:alpha|beta|rc)\.[1-9]\d*(?:\.[1-9]\d*)?)?",
    re.ASCII,
)


def run(*command, **options):
    return subprocess.run(command, cwd=ROOT, check=True, text=True, **options)


def read(*command):
    return run(*command, stdout=subprocess.PIPE).stdout.strip()


def signing_identity():
    identities = read("security", "find-identity", "-v", "-p", "codesigning")
    matches = re.findall(r'([0-9A-Fa-f]{40}) "Developer ID Application: .*? \(([A-Z0-9]{10})\)"', identities)
    team = os.environ.get("ORBIT_TEAM_ID")
    choices = {tid: fingerprint for fingerprint, tid in matches if not team or tid == team}
    if not choices:
        sys.exit("No matching Developer ID Application certificate with a private key. "
                 "See RELEASING.md or omit the distribution flag for a local build.")
    if len(choices) > 1:
        sys.exit("Multiple Developer ID teams found. Set ORBIT_TEAM_ID to select one.")
    return choices.popitem()


def build_app(work, version, team, identity):
    archive = work / "Game.xcarchive"
    build_number = read("git", "rev-list", "--count", "HEAD")
    numeric_version = version.split("-")[0]
    print(f"Archiving {TITLE} {version} (build {build_number}) for Apple silicon…", flush=True)
    run("xcodebuild", "-quiet", "-project", "SpaceTrader.xcodeproj", "-scheme", "SpaceTrader",
        "-configuration", "Release", "-destination", "generic/platform=macOS",
        "-derivedDataPath", work / "DerivedData", "-archivePath", archive,
        "-onlyUsePackageVersionsFromResolvedFile",
        "ARCHS=arm64", "ONLY_ACTIVE_ARCH=NO", f"MARKETING_VERSION={numeric_version}",
        f"ORBIT_RELEASE_VERSION={version if team else ''}",
        f"CURRENT_PROJECT_VERSION={build_number}", "ENABLE_HARDENED_RUNTIME=YES",
        "CODE_SIGN_STYLE=Manual", f"CODE_SIGN_IDENTITY={identity}", f"DEVELOPMENT_TEAM={team}",
        *(["OTHER_CODE_SIGN_FLAGS=--timestamp"] if team else []), "archive")

    # The scheme keeps its internal name even when the game's display name changes.
    folder = archive / "Products" / "Applications"
    if team:
        # Xcode signs nested Sparkle executables and preserves the XPC helpers'
        # entitlements during distribution export. Signing the outer app alone
        # leaves ad hoc signatures inside the framework.
        folder = work / "Export"
        options = work / "ExportOptions.plist"
        options.write_bytes(plistlib.dumps({
            "method": "developer-id", "signingStyle": "manual", "teamID": team,
            "signingCertificate": identity, "manageAppVersionAndBuildNumber": False,
        }))
        run("xcodebuild", "-quiet", "-exportArchive", "-archivePath", archive,
            "-exportOptionsPlist", options, "-exportPath", folder)
    apps = list(folder.glob("*.app"))
    if len(apps) != 1:
        sys.exit(f"Expected one archived Mac app, found {len(apps)}.")
    app = apps[0]
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if (info["CFBundleIdentifier"] != BUNDLE_ID or info["CFBundleShortVersionString"] != numeric_version
            or info["CFBundleVersion"] != build_number or info.get("OrbitReleaseVersion") != (version if team else "")):
        sys.exit("Unexpected app identifier or version in the archive.")
    executable = app / "Contents/MacOS" / info["CFBundleExecutable"]
    slices = read("lipo", "-archs", executable).split()
    if slices != ["arm64"]:
        sys.exit(f"Expected an Apple silicon (arm64) app, found {', '.join(slices)}.")
    print(f"Archived {app.name} ({', '.join(slices)}).", flush=True)
    run("codesign", "--verify", "--deep", "--strict", app)
    if team:
        framework = app / "Contents/Frameworks/Sparkle.framework"
        for component in (app, framework, framework / "Versions/Current/Autoupdate",
                          framework / "Versions/Current/Updater.app",
                          framework / "XPCServices/Installer.xpc", framework / "XPCServices/Downloader.xpc"):
            sign_info = run("codesign", "-dvvv", component, stderr=subprocess.PIPE).stderr
            if not all(field in sign_info for field in ("Authority=Developer ID Application:",
                                                        f"TeamIdentifier={team}", "Timestamp=", "runtime")):
                sys.exit(f"Expected timestamped Developer ID signing and hardened runtime on {component.name}.")
    return app, info["LSMinimumSystemVersion"], archive / "dSYMs"


def package(work, app, filename, identity):
    stage = work / "image"
    stage.mkdir()
    run("ditto", app, stage / app.name)
    (stage / "Applications").symlink_to("/Applications")
    licenses = stage / "Licenses"
    licenses.mkdir()
    for name in ("LICENSE.md", "ARTWORK-LICENSE.md"):
        shutil.copyfile(ROOT / name, licenses / name)
    shutil.copyfile(work / "DerivedData/SourcePackages/artifacts/sparkle/Sparkle/LICENSE",
                    licenses / "Sparkle-LICENSE.txt")
    dmg = work / filename
    print(f"Creating {filename}…", flush=True)
    run("hdiutil", "create", "-quiet", "-volname", TITLE, "-fs", "HFS+", "-format", "UDZO",
        "-srcfolder", stage, dmg)
    if identity != "-":
        run("codesign", "--sign", identity, "--timestamp", "--identifier", BUNDLE_ID + ".dmg", dmg)
        run("codesign", "--verify", "--strict", dmg)
    return dmg


@contextmanager
def notary_credentials():
    reference = os.environ.get("ORBIT_NOTARY_KEY_REF")
    if not reference:
        yield ["--keychain-profile", os.environ.get("ORBIT_NOTARY_PROFILE", "orbit-of-my-own")]
        return

    key_id = os.environ.get("ORBIT_NOTARY_KEY_ID")
    if not reference.startswith("op://") or not key_id:
        sys.exit("Set ORBIT_NOTARY_KEY_REF to an op:// reference and ORBIT_NOTARY_KEY_ID to its key ID.")
    # Keep the key out of the archive, disk image, logs and process arguments.
    with tempfile.TemporaryDirectory(prefix="orbit-notary-") as folder:
        key = Path(folder) / "AuthKey.p8"
        run("op", "read", "--out-file", key, "--file-mode", "0600", reference)
        auth = ["--key", key, "--key-id", key_id]
        if os.environ.get("ORBIT_NOTARY_ISSUER"):
            auth += ["--issuer", os.environ["ORBIT_NOTARY_ISSUER"]]
        yield auth


def notarize(dmg):
    print("Submitting the signed disk image to Apple and waiting for notarization…", flush=True)
    with notary_credentials() as auth:
        response = subprocess.run(
            ["xcrun", "notarytool", "submit", dmg, "--wait", "--output-format", "json", *auth],
            text=True, stdout=subprocess.PIPE,
        )
        try:
            result = json.loads(response.stdout)
        except json.JSONDecodeError:
            sys.exit("No notarization result. Check the credentials and network connection.")
        submission = result.get("id")
        status = result.get("status")
        print(f"Apple notarization {submission}: {status}", flush=True)
        if response.returncode or status != "Accepted":
            if submission:
                run("xcrun", "notarytool", "log", submission, *auth)
            sys.exit("Apple did not accept the disk image.")
    run("xcrun", "stapler", "staple", dmg)
    run("xcrun", "stapler", "validate", dmg)
    run("spctl", "--assess", "--type", "open", "--context", "context:primary-signature", dmg)


def check_source(commit, tag):
    if read("git", "rev-parse", "HEAD") != commit or read("git", "status", "--porcelain", "--untracked-files=normal"):
        sys.exit("GitHub releases need a clean checkout of the commit being shipped. "
                 "Use --local to package work in progress.")
    try:
        read("gh", "api", "--hostname", "github.com", f"repos/{REPO}/commits/{commit}", "--silent")
    except subprocess.CalledProcessError:
        sys.exit(f"Check gh auth status and make sure {commit} has been pushed to {REPO}.")
    # gh ignores --target if a tag already exists. Resolve annotated tags too.
    ref = f"refs/tags/{tag}"
    lines = read("git", "ls-remote", "--tags", f"https://github.com/{REPO}.git", ref, ref + "^{}")
    refs = {name: sha for sha, name in (line.split() for line in lines.splitlines())}
    if refs and refs.get(ref + "^{}", refs.get(ref)) != commit:
        sys.exit(f"GitHub tag {tag} already points to a different commit.")


def upload(action, commit, tag, dmg, checksum, minimum, work, playtest_notes):
    check_source(commit, tag)
    notes = work / "notes.md"
    notes.write_text(
        (playtest_notes + "\n\n" if playtest_notes else "") +
        f"**macOS {minimum} or later · Apple silicon**\n\n"
        f"Download `{dmg.name}`, open the disk image and drag the game into Applications.\n\n"
        "Once installed, choose **Check for Updates…** in the app menu. "
        "Use **Settings** to choose Stable or Beta.\n\n"
        f"[Software license](https://github.com/{REPO}/blob/{tag}/LICENSE.md) · "
        f"[Artwork license](https://github.com/{REPO}/blob/{tag}/ARTWORK-LICENSE.md)\n"
    )
    flags = ["--draft"] if action == "draft" else []
    if "-" in tag:
        flags += ["--prerelease", "--latest=false"]
    run("gh", "release", "create", tag, dmg, checksum, "--repo", f"github.com/{REPO}",
        "--target", commit, "--title", f"{TITLE} {tag}", "--notes-file", notes, *flags)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", help="version like 0.1.0 or 0.1.0-beta.1")
    parser.add_argument("--notes-file", type=Path, help="Markdown to include in the GitHub release")
    actions = parser.add_mutually_exclusive_group()
    for flag, description in (
        ("local", "build an ad hoc DMG from the working tree (default)"),
        ("notarize", "sign and notarize the DMG without uploading to GitHub"),
        ("draft", "sign, notarize and create an unpublished GitHub release"),
        ("publish", "sign, notarize, publish on GitHub and announce to installed Macs"),
        ("publish-feed", "announce an already published build using its local signed files"),
    ):
        actions.add_argument("--" + flag, dest="action", action="store_const", const=flag, help=description)
    parser.set_defaults(action="local")
    args = parser.parse_args()
    if not VERSION.fullmatch(args.version):
        parser.error("expected X.Y.Z, optionally followed by -alpha.N, -beta.N or -rc.N and a patch number")
    local = args.action == "local"
    tag = "v" + args.version
    label = "-local" if local else ""
    filename = f"An-Orbit-of-My-Own-{args.version}-macOS{label}.dmg"
    github = args.action in ("draft", "publish")
    if args.notes_file and not github:
        parser.error("--notes-file requires --draft or --publish")
    playtest_notes = args.notes_file.read_text(encoding="utf-8").strip() if args.notes_file else ""
    output = OUTPUT / (tag + label)
    if args.action == "publish-feed":
        if not (output / filename).is_file() or not (output / filename).with_suffix(".xml").is_file():
            parser.error(f"Expected the signed disk image and update XML in {output}.")
        with tempfile.TemporaryDirectory(prefix="orbit-feed-") as tmp:
            work = Path(tmp)
            run("xcodebuild", "-quiet", "-resolvePackageDependencies", "-onlyUsePackageVersionsFromResolvedFile",
                "-project", "SpaceTrader.xcodeproj", "-scheme", "SpaceTrader", "-derivedDataPath", work / "DerivedData")
            MacFeed(work).publish(output / filename, args.version)
        return
    commit = read("git", "rev-parse", "HEAD")
    if github:
        check_source(commit, tag)
    team, identity = ("", "-") if local else signing_identity()
    with tempfile.TemporaryDirectory(prefix="orbit-mac-") as tmp:
        work = Path(tmp)
        app, minimum, symbols = build_app(work, args.version, team, identity)
        if github:
            feed = MacFeed(work)
            info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            feed.check_build(info)
        dmg = package(work, app, filename, identity)
        if not local:
            notarize(dmg)
        output.mkdir(parents=True, exist_ok=True)
        checksum = output / (filename + ".sha256")
        digest = read("shasum", "-a", "256", dmg).split()[0]
        shutil.move(dmg, output / filename)
        checksum.write_text(f"{digest}  {filename}\n")
        print(f"macOS {minimum} or newer: {output / filename}", flush=True)
        if local:
            print("Local build only. Ad hoc signed, no Apple notarization or GitHub upload.")
            return
        if symbols.is_dir():
            run("ditto", "-c", "-k", "--keepParent", symbols, output / f"{tag}.dSYM.zip")
        if github:
            feed.prepare(output / filename, args.version, info["CFBundleVersion"], minimum, playtest_notes)
            upload(args.action, commit, tag, output / filename, checksum, minimum, work, playtest_notes)
            print(f"To announce this build after publication or retry a feed update, run "
                  f"./script/release_macos.py {args.version} --publish-feed", flush=True)
            if args.action == "publish":
                feed.publish(output / filename, args.version)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(f"{error.cmd[0]} failed (exit {error.returncode}).")
    except OSError as error:
        sys.exit(str(error))
