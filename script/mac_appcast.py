"""Sign one Mac release locally and announce it after its GitHub upload is public."""

import base64
from email.utils import formatdate
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[1]
REPO = "pandemicsyn/orbit-of-my-own"
TITLE = "An Orbit of My Own"
BUNDLE_ID = "com.pandemicsyn.SpaceTrader"
BRANCH = "gh-pages"
FEED = "appcast.xml"
SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)
SU = "{%s}" % SPARKLE


def github(endpoint, payload=None):
    command = ["gh", "api", "--hostname", "github.com", f"repos/{REPO}/{endpoint}"]
    if payload is not None:
        command += ["--method", "PUT", "--input", "-"]
    return json.loads(subprocess.check_output(command, input=json.dumps(payload).encode() if payload else None))


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def release_url(version):
    return f"https://github.com/{REPO}/releases/tag/v{version}"


def download_url(version, dmg):
    return f"https://github.com/{REPO}/releases/download/v{version}/{dmg.name}"


def new_feed():
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = TITLE
    ET.SubElement(channel, "link").text = f"https://github.com/{REPO}/releases"
    ET.SubElement(channel, SU + "bundleIdentifier").text = BUNDLE_ID
    return rss


def release_item(version, build, minimum, dmg, signature, notes):
    item = ET.Element("item")
    ET.SubElement(item, "title").text = f"{TITLE} {version}"
    ET.SubElement(item, SU + "version").text = str(build)
    ET.SubElement(item, SU + "shortVersionString").text = version
    if "-" in version:
        ET.SubElement(item, SU + "channel").text = "beta"
    ET.SubElement(item, SU + "minimumSystemVersion").text = minimum
    ET.SubElement(item, SU + "hardwareRequirements").text = "arm64"
    ET.SubElement(item, "pubDate").text = formatdate(usegmt=True)
    ET.SubElement(item, SU + "fullReleaseNotesLink").text = release_url(version)
    # Inline notes keep the sandboxed updater independent of a web view or web assets.
    ET.SubElement(item, "description", {SU + "format": "markdown"}).text = (
        notes.strip() or f"{TITLE} {version} is ready to install."
    )
    ET.SubElement(item, "enclosure", {
        "url": download_url(version, dmg), "type": "application/octet-stream",
        "length": str(dmg.stat().st_size), SU + "edSignature": signature,
    })
    return item


def check_upload(release, version, dmg):
    require(not release["draft"] and release["tag_name"] == "v" + version,
            "The GitHub release must be public before announcing the update.")
    require(release["prerelease"] == ("-" in version), "Unexpected GitHub release channel.")
    asset = next((a for a in release["assets"] if a["name"] == dmg.name), None)
    require(asset and asset["state"] == "uploaded" and asset["browser_download_url"] == download_url(version, dmg),
            "The expected Mac disk image is not available on this release.")
    digest = hashlib.sha256()
    with dmg.open("rb") as data:
        for block in iter(lambda: data.read(1024 * 1024), b""):
            digest.update(block)
    require(asset["size"] == dmg.stat().st_size and asset.get("digest") == "sha256:" + digest.hexdigest(),
            "GitHub asset metadata does not match the signed disk image.")


def add_release(rss, item):
    channel = rss.find("channel")
    build = int(item.findtext(SU + "version"))
    version = item.findtext(SU + "shortVersionString")
    for previous in channel.findall("item"):
        if previous.findtext(SU + "shortVersionString") == version:
            require(previous.findtext(SU + "version") == str(build)
                    and previous.find("enclosure").attrib == item.find("enclosure").attrib,
                    f"Another build already uses version {version}.")
            return False
    require(all(int(entry.text) < build for entry in channel.findall("item/" + SU + "version")),
            "Build numbers must increase. Publish a newer commit.")
    channel.insert(3, item)
    return True


class MacFeed:
    def __init__(self, work):
        self.work = work
        self.tools = work / "DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin"
        self.config = plistlib.loads((ROOT / "SpaceTrader/App/MacUpdates.plist").read_bytes())
        public = subprocess.check_output([self.tools / "generate_keys", "--account", BUNDLE_ID, "-p"], text=True)
        require(public.strip() == self.config["SUPublicEDKey"], "The Orbit update key in Keychain does not match this app.")

    def check_build(self, info):
        for key in ("SUPublicEDKey", "SUFeedURL", "SUEnableInstallerLauncherService", "SUEnableDownloaderService",
                    "SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed", "SURequireFeedBundleIdentifier",
                    "SUEnableAutomaticChecks", "SUAllowsAutomaticUpdates", "SUEnableSystemProfiling"):
            require(info.get(key) == self.config[key], f"Unexpected {key} in the exported application.")
        rss, _ = self.current()
        require(all(int(v.text) < int(info["CFBundleVersion"]) for v in rss.findall("channel/item/" + SU + "version")),
                "This commit is no newer than the published app. Use a newer commit.")

    def sign_update(self, *args):
        return subprocess.check_output([self.tools / "sign_update", "--account", BUNDLE_ID, *args], text=True).strip()

    def write(self, rss, path):
        ET.indent(rss, space="    ")
        ET.ElementTree(rss).write(path, encoding="utf-8", xml_declaration=True)
        self.sign_update(path)
        self.read(path)

    def read(self, path):
        self.sign_update("--verify", path)
        rss = ET.parse(path).getroot()
        require(rss.findtext("channel/" + SU + "bundleIdentifier") == BUNDLE_ID, "Wrong bundle in update feed.")
        return rss

    def current(self):
        # Use the branch rather than the potentially cached public Pages response.
        blob = github(f"contents/{FEED}?ref={BRANCH}")
        path = self.work / FEED
        path.write_bytes(base64.b64decode(blob["content"]))
        return self.read(path), blob["sha"]

    def prepare(self, dmg, version, build, minimum, notes):
        # Only sign the final, stapled DMG. Retain a signed single-item feed for
        # publishing a draft or retrying after a network failure, without rebuilding.
        signature = self.sign_update("-p", dmg)
        item = release_item(version, build, minimum, dmg, signature, notes)
        current, _ = self.current()
        add_release(current, item)
        candidate = new_feed()
        candidate.find("channel").append(item)
        self.write(candidate, dmg.with_suffix(".xml"))

    def publish(self, dmg, version):
        entry = self.read(dmg.with_suffix(".xml")).find("channel/item")
        require(entry is not None and entry.findtext(SU + "shortVersionString") == version,
                "The signed update entry does not match this version.")
        enclosure = entry.find("enclosure")
        require(enclosure.get("url") == download_url(version, dmg), "Unexpected update download URL.")
        self.sign_update("--verify", dmg, enclosure.get(SU + "edSignature"))
        check_upload(github(f"releases/tags/v{version}"), version, dmg)
        rss, sha = self.current()
        if not add_release(rss, entry):
            print(f"Update {version} is already announced.")
            return
        path = self.work / FEED
        self.write(rss, path)
        # The blob SHA prevents overwriting another publisher's concurrent change.
        github("contents/" + FEED, {
            "message": f"Offer Orbit {version} to Mac players",
            "branch": BRANCH, "sha": sha, "content": base64.b64encode(path.read_bytes()).decode(),
        })
        print(f"Published the signed Mac update feed for {version}.", flush=True)
