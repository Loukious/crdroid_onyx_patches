"""Regenerate a security amendment from pinned objects, never local edits."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
PATCH_NAME = "0005-secure-space-credential-router.patch"
POLICY = "services/core/java/com/android/server/locksettings/LockSettingsService.java"
REGRESSION = "services/tests/servicestests/src/OwnerCredentialRemovalTest.java"


class SecureSpacePolicyGeneration(unittest.TestCase):
    patch_name = PATCH_NAME
    amendment_name = "secure-space-owner-policy.patch"

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.rom = self.root / "rom"
        (self.rom / ".repo").mkdir(parents=True)
        self.project = self.rom / "frameworks/base"
        self.project.mkdir(parents=True)
        self.git("init", "-q")
        self.policy = self.project / POLICY
        self.policy.parent.mkdir(parents=True)
        self.policy.write_text("owner = unguarded\n")
        (self.project / "unrelated.txt").write_text("original\n")
        self.git("add", ".")
        self.commit("base")
        self.base = self.git("rev-parse", "HEAD").stdout.strip()
        self.policy.write_text("owner = old_guard\n")
        self.git("add", ".")
        self.commit("audited feature end")
        self.end = self.git("rev-parse", "HEAD").stdout.strip()

        self.helpers = self.root / "generator"
        (self.helpers / "tools").mkdir(parents=True)
        self.amendment = self.helpers / "tools" / self.amendment_name
        self.amendment.write_text(
            f"diff --git a/{POLICY} b/{POLICY}\n"
            f"--- a/{POLICY}\n+++ b/{POLICY}\n"
            "@@ -1 +1 @@\n-owner = old_guard\n+owner = secure_guard\n"
            f"diff --git a/{REGRESSION} b/{REGRESSION}\n"
            "new file mode 100644\n--- /dev/null\n"
            f"+++ b/{REGRESSION}\n@@ -0,0 +1 @@\n+regression coverage\n"
        )
        prefix = (ROOT / "gen-patches.sh").read_text().split('\nPROJECTS="', 1)[0]
        self.script = self.helpers / "gen-helpers.sh"
        self.script.write_text(
            prefix + f'\nemit_committed frameworks/base {self.patch_name} '
            f'{POLICY} {REGRESSION}\n'
        )
        self.output = self.root / "generated"
        self.patch = self.output / "patches/frameworks_base" / self.patch_name
        self.env = dict(os.environ, ROM=str(self.rom), OUT=str(self.output),
                        FRAMEWORK_SECURE_BASE=self.base, FRAMEWORK_SECURE_END=self.end)

    def git(self, *args, env=None):
        return subprocess.run(["git", "-C", str(self.project), *args],
                              check=True, capture_output=True, text=True, env=env)

    def commit(self, message):
        self.git("-c", "user.name=Patch tests", "-c", "user.email=tests@localhost",
                 "-c", "commit.gpgsign=false", "commit", "-qm", message)

    def generate(self):
        return subprocess.run(["bash", str(self.script)], env=self.env,
                              capture_output=True, text=True)

    def test_pinned_amendment_ignores_dirty_source_and_preserves_real_index(self):
        self.policy.write_text("unrelated local policy edit\n")
        (self.project / "unrelated.txt").write_text("staged local edit\n")
        self.git("add", "unrelated.txt")
        index = self.project / ".git/index"
        before = index.read_bytes()

        result = self.generate()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(index.read_bytes(), before)
        self.assertEqual(self.policy.read_text(), "unrelated local policy edit\n")
        generated = self.patch.read_text()
        self.assertIn("-owner = unguarded", generated)
        self.assertIn("+owner = secure_guard", generated)
        self.assertIn(REGRESSION, generated)
        self.assertNotIn("unrelated", generated)
        validation_env = dict(os.environ, GIT_INDEX_FILE=str(self.root / "check.index"))
        self.git("read-tree", self.base, env=validation_env)
        self.git("apply", "--cached", str(self.patch), env=validation_env)
        self.assertEqual(self.git("show", f":{POLICY}", env=validation_env).stdout,
                         "owner = secure_guard\n")
        self.assertEqual(self.git("show", f":{REGRESSION}", env=validation_env).stdout,
                         "regression coverage\n")

    def test_conflicting_amendment_keeps_previous_output(self):
        self.patch.parent.mkdir(parents=True)
        self.patch.write_text("previous reviewed patch\n")
        self.amendment.write_text(self.amendment.read_text().replace(
            "-owner = old_guard", "-owner = different_guard"))
        result = self.generate()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.patch.read_text(), "previous reviewed patch\n")
        self.assertEqual(list(self.patch.parent.iterdir()), [self.patch])


class FingerprintRemovalGeneration(SecureSpacePolicyGeneration):
    patch_name = "0010-secure-space-fingerprint-routing.patch"
    amendment_name = "secure-space-fingerprint-removal.patch"


if __name__ == "__main__":
    unittest.main()
