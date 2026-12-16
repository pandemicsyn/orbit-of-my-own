"""Offline release tests. Set SPARKLE_TEST_TOOLS to the resolved bin directory for signing tests."""

import base64
from hashlib import sha256
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from script import mac_appcast as feed
from script.release_macos import VERSION


class AppcastTests(unittest.TestCase):
    version = "0.1.0-beta.16"

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.work = Path(folder.name)
        self.dmg = self.work / "Fixture.dmg"
        self.dmg.write_bytes(b"test update")
        self.release = {
            "tag_name": "v" + self.version, "draft": False, "prerelease": True,
            "assets": [{
                "name": self.dmg.name, "browser_download_url": feed.download_url(self.version, self.dmg),
                "state": "uploaded", "size": self.dmg.stat().st_size,
                "digest": "sha256:" + sha256(self.dmg.read_bytes()).hexdigest(),
            }],
        }

    def item(self, version, build):
        return feed.release_item(version, build, "15.0", self.dmg, "fixture", "A < B & C")

    def test_release_numbers_allow_a_patch_between_playtests(self):
        for version in ("1.0.0", "0.1.0-beta.15.1", "2.0.4-beta.16", "1.0.1-rc.3"):
            self.assertIsNotNone(VERSION.fullmatch(version))
        for version in ("1", "1.0.0-beta.3.0", "0.1.0-beta.01", "v1.2.3", "2.0.0-beta.1.2.3"):
            self.assertIsNone(VERSION.fullmatch(version))

    def test_stable_remains_visible_alongside_a_newer_beta(self):
        rss = feed.new_feed()
        feed.add_release(rss, self.item("0.1.0", 58))
        feed.add_release(rss, self.item("0.2.0-beta.1", 61))
        items = rss.findall("channel/item")
        self.assertEqual([item.findtext(feed.SU + "channel") for item in items], ["beta", None])
        self.assertEqual([item.findtext(feed.SU + "version") for item in items], ["61", "58"])
        self.assertEqual(items[0].findtext(feed.SU + "hardwareRequirements"), "arm64")
        self.assertEqual(items[0].findtext(feed.SU + "minimumSystemVersion"), "15.0")
        for suffix in ["alpha.1", "beta.2", "rc.3"]:
            self.assertEqual(self.item("1.0.0-" + suffix, 65).findtext(feed.SU + "channel"), "beta")

    def test_published_versions_are_immutable_and_builds_increase(self):
        rss = feed.new_feed()
        self.assertTrue(feed.add_release(rss, self.item(self.version, 61)))
        self.assertFalse(feed.add_release(rss, self.item(self.version, 61)))
        for version, build in [(self.version, 62), ("0.2.0", 61), ("0.2.0", 60)]:
            with self.subTest(version=version, build=build), self.assertRaises(SystemExit):
                feed.add_release(rss, self.item(version, build))
        self.assertEqual(len(rss.findall("channel/item")), 1)

    def test_announcement_requires_the_public_release_and_its_final_asset(self):
        feed.check_upload(self.release, self.version, self.dmg)
        for bad in [{"draft": True}, {"prerelease": False}, {"assets": []}, {"tag_name": "v2.0.0"}]:
            with self.subTest(keys=list(bad)), self.assertRaises(SystemExit):
                feed.check_upload({**self.release, **bad}, self.version, self.dmg)
        for bad in [{"state": "new"}, {"browser_download_url": "file:///wrong"},
                    {"size": 3}, {"digest": "sha256:wrong"}]:
            release = {**self.release, "assets": [{**self.release["assets"][0], **bad}]}
            with self.subTest(keys=list(bad)), self.assertRaises(SystemExit):
                feed.check_upload(release, self.version, self.dmg)

    @unittest.skipUnless(os.environ.get("SPARKLE_TEST_TOOLS"), "requires Sparkle CLI")
    def test_signed_draft_promotion_retry_and_tamper_rejection(self):
        class TestFeed(feed.MacFeed):
            def __init__(self, work):
                self.work = work
                self.signer = Path(os.environ["SPARKLE_TEST_TOOLS"]) / "sign_update"
                self.key = base64.b64encode(os.urandom(32)) + b"\n"

            def sign_update(self, *args):
                return subprocess.check_output([self.signer, "--ed-key-file", "-", *args],
                                               input=self.key, stderr=subprocess.PIPE).decode().strip()

        publisher = TestFeed(self.work)
        path = self.work / "live.xml"
        publisher.write(feed.new_feed(), path)
        writes = []

        def github(endpoint, payload=None):
            if endpoint == "releases/tags/v" + self.version:
                return self.release
            if payload is None:
                self.assertEqual(endpoint, "contents/appcast.xml?ref=gh-pages")
                return {"content": base64.b64encode(path.read_bytes()), "sha": "current-revision"}
            self.assertEqual(endpoint, "contents/appcast.xml")
            self.assertEqual(payload["sha"], "current-revision")
            self.assertEqual(payload["branch"], "gh-pages")
            writes.append(payload)
            path.write_bytes(base64.b64decode(payload["content"]))

        with patch.object(feed, "github", github):
            publisher.prepare(self.dmg, self.version, "61", "15.0", "A < B & C")
            self.release["draft"] = True
            with self.assertRaises(SystemExit):
                publisher.publish(self.dmg, self.version)
            self.assertEqual(writes, [])
            self.release["draft"] = False
            publisher.publish(self.dmg, self.version)
            publisher.publish(self.dmg, self.version)
            self.assertEqual(len(writes), 1)
            self.assertEqual(publisher.read(path).findtext("channel/item/description"), "A < B & C")
            self.dmg.write_bytes(b"fake update")
            with self.assertRaises(subprocess.CalledProcessError):
                publisher.publish(self.dmg, self.version)
            path.write_bytes(path.read_bytes().replace(b"beta.16", b"beta.19"))
            with self.assertRaises(subprocess.CalledProcessError):
                publisher.current()
            self.assertEqual(len(writes), 1)


if __name__ == "__main__":
    unittest.main()
