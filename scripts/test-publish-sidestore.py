"""Offline regression tests for the embedded SideStore manifest generator."""

import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
import zipfile


SOURCE = "https://example.invalid/private"
BUNDLE = "dev.moonshot.mobile"
SCRIPT = Path(__file__).with_name("publish-sidestore.sh").read_text()
GENERATOR = SCRIPT.split("<<'PY'\n", 1)[1].split("\nPY\n", 1)[0]
PUBLISHER = SCRIPT.rsplit("<<'PY'\n", 1)[1].split("\nPY\n", 1)[0]


class ManifestTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.ipa = self.root / "Moonshot-1.1-8.ipa"
        info = {"CFBundleIdentifier": BUNDLE, "CFBundleShortVersionString": "1.1",
                "CFBundleVersion": "8", "MinimumOSVersion": "17.0"}
        with zipfile.ZipFile(self.ipa, "w") as archive:
            archive.writestr("Payload/Moonshot.app/Info.plist", plistlib.dumps(info))
        self.history = [{"version": "1.1" if n == 7 else "1.0", "buildVersion": str(n)}
                        for n in range(7, 0, -1)]
        self.other = {"bundleIdentifier": "dev.redlander.mobile", "name": "Redlander"}
        self.source = {
            "name": "Test", "identifier": "test.source", "iconURL": SOURCE + "/old.png",
            "apps": [{"bundleIdentifier": BUNDLE, "versions": self.history,
                      "iconURL": SOURCE + "/old.png", "custom": "app"}, self.other],
            "news": [{"identifier": "announcement"}], "custom": "source",
        }

    def generate(self, existing, icon=b"first", *, expect_error=False):
        (self.root / "existing.json").write_text(existing)
        (self.root / "icon.png").write_bytes(icon)
        result = subprocess.run(
            [sys.executable, "-", "apps.json", "existing.json", SOURCE,
             "Test", "test.source", self.ipa.name, "Release notes", "icon.png"],
            cwd=self.root, input=GENERATOR, text=True, capture_output=True,
        )
        if expect_error:
            self.assertNotEqual(result.returncode, 0)
            return
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads((self.root / "apps.json").read_text())

    def test_source_and_app_icons_follow_content(self):
        doc = self.source
        for data in (b"first", b"second"):
            doc = self.generate(json.dumps(doc), data)
            digest = hashlib.sha256(data).hexdigest()[:16]
            expected = f"{SOURCE}/moonshot-icon-{digest}.png"
            self.assertEqual(doc["iconURL"], expected)
            self.assertEqual(next(a["iconURL"] for a in doc["apps"]
                                  if a["bundleIdentifier"] == BUNDLE), expected)

    def test_republish_preserves_history_and_metadata(self):
        doc = self.generate(json.dumps(self.source))
        doc = self.generate(json.dumps(doc))
        self.assertEqual(doc["news"], self.source["news"])
        self.assertEqual(doc["custom"], "source")
        self.assertEqual(len(doc["apps"]), 2)
        self.assertIn(self.other, doc["apps"])
        app = next(a for a in doc["apps"] if a["bundleIdentifier"] == BUNDLE)
        self.assertEqual(app["custom"], "app")
        latest, *history = app["versions"]
        self.assertEqual((latest["version"], latest["buildVersion"]), ("1.1", "8"))
        self.assertEqual(history, self.history)

    def test_invalid_source_fails_without_writing_manifest(self):
        self.generate('{"apps": [', expect_error=True)
        self.assertFalse((self.root / "apps.json").exists())

    def test_staged_publish_and_conflicts(self):
        for case in ("normal", "corrupt", "concurrent", "collision"):
            with self.subTest(case=case):
                remote = self.root / case
                stage = remote / ".upload"
                stage.mkdir(parents=True)
                previous = json.dumps(self.source)
                doc = self.generate(previous)
                for name in ("apps.json", self.ipa.name, Path(doc["iconURL"]).name):
                    (stage / name).write_bytes((self.root / name).read_bytes())
                catalog = remote / "apps.json"
                catalog.write_text(previous)
                if case == "corrupt":
                    (stage / self.ipa.name).write_bytes(b"incomplete")
                elif case == "concurrent":
                    catalog.write_text(json.dumps({**self.source, "news": []}))
                elif case == "collision":
                    (remote / self.ipa.name).write_bytes(b"published")
                before = catalog.read_bytes()
                result = subprocess.run(
                    [sys.executable, "-", stage.name, hashlib.sha256(previous.encode()).hexdigest()],
                    input=PUBLISHER, cwd=remote, capture_output=True, text=True,
                )
                self.assertFalse(stage.exists())
                if case == "normal":
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(json.loads(catalog.read_bytes()), doc)
                    self.assertEqual((remote / self.ipa.name).read_bytes(), self.ipa.read_bytes())
                    self.assertEqual((remote / Path(doc["iconURL"]).name).read_bytes(), b"first")
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(catalog.read_bytes(), before)
                    if case == "collision":
                        self.assertEqual((remote / self.ipa.name).read_bytes(), b"published")


if __name__ == "__main__":
    unittest.main()
