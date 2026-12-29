"""Exercise both sides of the migration boundary in a disposable checkout."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Migration(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        for name in ["Makefile", ".gitignore"]:
            shutil.copyfile(ROOT / name, self.root / name)
        self.cmd("git", "init", "-q")

    def cmd(self, *args, check=True):
        return subprocess.run(args, cwd=self.root, capture_output=True,
                              text=True, check=check)

    def put(self, path, data):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(data, encoding="utf-8")

    def test_web_prefers_migrated_client(self):
        self.put("index.html", "<!doctype html>")
        for folder, marker in [("", "OLD_WEB"), ("web/", "NEW_WEB")]:
            self.put(folder + "package.json", json.dumps({"scripts": {
                "build": f'node -e "console.log(\'{marker}\')"' }}))
            run = self.cmd("make", "web")
            self.assertIn(marker, run.stdout)
            if folder:
                self.assertNotIn("OLD_WEB", run.stdout)

    def test_missing_client_does_not_recurse_into_root_wrapper(self):
        self.put("package.json", json.dumps({"scripts": {"build": "make web"}}))
        missing = self.cmd("make", "web", check=False)
        self.assertNotEqual(missing.returncode, 0)
        self.assertIn("No Web client found", missing.stderr)

    def test_native_routes_only_to_native(self):
        missing = self.cmd("make", "native", check=False)
        self.assertNotEqual(missing.returncode, 0)
        self.assertIn("a11b5bb", missing.stderr)
        self.put("ios9-native/Makefile", "package:\n\t@echo PACKAGE=$(FINALPACKAGE)\n")
        self.assertIn("PACKAGE=1", self.cmd("make", "native").stdout)

    def test_synthetic_git_boundaries(self):
        groups = {
            True: ["web/node_modules/pkg/package.json", "web/dist/index.html",
                   "tools/data/raw.bin", "web/public/owner.png",
                   "tools/local_private/seed.png", "private/test.epub", "sample.dict.dz",
                   "tools/temp/reader.sqlite-wal", "owner/export.json",
                   "ios9-native/Resources/owner.sqlite", "tools/sdks/dev.bin",
                   "x/iPhoneOS9.sdk/lib/a", "ios9-native/.theos/test.o",
                   "ios9-native/packages/new-file", "tools/build/result", "dist-ipad/app.html",
                   "release/test.deb", "release/test.ipa"],
            False: ["shared/fixtures/valid/synthetic.json", "shared/schema/exchange.json",
                    "shared/exchange.schema.json", "web/package-lock.json",
                    "web/package.json", "web/metadata.json", "web/tsconfig.json",
                    "ios9-native/Resources/sample_content.sqlite",
                    "ios9-native/Resources/Info.plist", ".github/workflows/web-ci.yml"]
        }
        for ignored, paths in groups.items():
            for path in paths:
                with self.subTest(path=path):
                    self.put(path, "synthetic only")
                    r = self.cmd("git", "check-ignore", "--no-index", "-q", "--", path,
                                 check=False)
                    self.assertEqual(r.returncode, 0 if ignored else 1)


if __name__ == "__main__":
    unittest.main()
