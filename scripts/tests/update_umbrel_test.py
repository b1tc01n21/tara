"""Simulate Umbrel's duplicate-ID precedence without using an installed app."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "update_umbrel.sh"
CLIENT = """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
root = Path(os.environ["UMBREL_ROOT"])
old = root / "app-stores/getumbrel-umbrel-apps-github-53f74447/tara-wallet/umbrel-app.yml"
installed = root / "app-data/tara-wallet/umbrel-app.yml"
marker = root / "registered"
url = "https://github.com/b1tc01n21/tara"
def store(name, version):
    return {"meta":{"id":name},"url":url,"apps":[{"id":"tara-wallet","version":version}]}
command = sys.argv[2]
if command == "appStore.registry.query":
    print(json.dumps(([store("umbrel-app-store","0.1.81")] if old.exists() else [])
        + ([store("tara","1.0.2")] if marker.exists() else [])))
elif command == "appStore.repositories.query":
    print(json.dumps([{"meta":{"id":"tara"},"url":url}]))
elif command == "appStore.addRepository.mutate":
    assert sys.argv[3:] == ["--url",url]
    marker.touch()
elif command == "apps.update.mutate":
    assert sys.argv[3:] == ["--appId","tara-wallet"] and not old.exists()
    installed.write_text('id: tara-wallet\\nversion: "1.0.2"\\n')
else:
    raise RuntimeError(command)
"""


class TestCatalogUpdate(unittest.TestCase):
    def setUp(self):
        tree = tempfile.TemporaryDirectory()
        self.addCleanup(tree.cleanup)
        self.root = Path(tree.name)
        self.catalog = self.root / "app-stores/getumbrel-umbrel-apps-github-53f74447"
        self.catalog.mkdir(parents=True)
        subprocess.run(["git", "init", "-q", self.catalog], check=True)

        def commit():
            subprocess.run(["git", "-C", self.catalog, "-c", "user.name=Test",
                            "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture", "--allow-empty"], check=True)
        self.commit = commit
        self.commit()
        self.manifest = self.catalog / "tara-wallet/umbrel-app.yml"
        self.installed = self.root / "app-data/tara-wallet/umbrel-app.yml"
        for p in (self.manifest, self.installed):
            p.parent.mkdir(parents=True)
            p.write_text('id: tara-wallet\nversion: "0.1.81"\n')
        self.wallet = self.installed.parent / "data/vault/wallet.bin"
        self.wallet.parent.mkdir(parents=True)
        self.wallet.write_bytes(b"untouched test vault")
        for name, source in {"umbreld": CLIENT, "dpkg": """#!/usr/bin/env python3
import sys
a, op, b = sys.argv[2:]
assert op == "ge"
sys.exit(0 if tuple(map(int,a.split("."))) >= tuple(map(int,b.split("."))) else 1)
"""}.items():
            f = self.root / name
            f.write_text(source)
            f.chmod(0o755)
        self.env = {**os.environ, "PATH": str(self.root) + ":" + os.environ["PATH"], "UMBREL_ROOT": str(self.root)}

    def update(self):
        return subprocess.run(["bash", SCRIPT, "--on-umbrel", "1.0.2"], env=self.env, capture_output=True, text=True)

    def test_existing_untracked_listing_is_archived_and_update_is_repeatable(self):
        for _ in range(2):
            result = self.update()
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('1.0.2', self.installed.read_text())
        self.assertFalse(self.manifest.exists())
        self.assertEqual(len(list(self.root.glob("tara-test-listing.*/tara-wallet/umbrel-app.yml"))), 1)
        self.assertEqual(self.wallet.read_bytes(), b"untouched test vault")

    def test_tracked_listing_is_preserved(self):
        subprocess.run(["git", "-C", self.catalog, "add", "tara-wallet"], check=True)
        self.commit()
        self.assertNotEqual(self.update().returncode, 0)
        self.assertTrue(self.manifest.exists())
        self.assertIn("0.1.81", self.installed.read_text())
        self.assertEqual(self.wallet.read_bytes(), b"untouched test vault")

if __name__ == "__main__":
    unittest.main()
