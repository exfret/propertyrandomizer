#!/usr/bin/env python3
"""dev/protect-changelog.py undoes changelog writes by Claude's commands, never the user's own saves.

Its snapshot is taken before any permission prompt, so the user can save the changelog while a command waits or runs.
On 2026-10-17 the old restore undid a save the user made while a text review approval was running.
"""
from contextlib import redirect_stdout
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("protect_changelog", ROOT / "dev/protect-changelog.py")
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)

COMMITTED = b"Version: 0.5.6\n"
USER_EDIT = b"Version: 0.5.7\n  Changes:\n    - The user's entry\n"
SAVED_DURING = USER_EDIT + b"    - Saved while the command ran\n"


def run_hook(hook, payload):
    output = io.StringIO()
    with redirect_stdout(output):
        hook(payload)
    return json.loads(output.getvalue()) if output.getvalue() else None


class PostBashTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.changelog = self.root / "changelog.txt"
        # Under a git hook, GIT_DIR and GIT_INDEX_FILE point at the real repository; the fixture's git commands must not follow them
        fixture_environment = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
        for patch in (mock.patch.dict(os.environ, fixture_environment, clear=True),
                      mock.patch.object(guard, "REPO", str(self.root)),
                      mock.patch.object(guard, "PATH", str(self.changelog)),
                      mock.patch.object(tempfile, "tempdir", str(self.root))):
            patch.start()
            self.addCleanup(patch.stop)
        self.changelog.write_bytes(USER_EDIT)

    def git(self, *args):
        subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "core.hooksPath=/dev/null", *args],
                       cwd=self.root, check=True, capture_output=True)

    def commit(self):
        """Commits COMMITTED, with the user's edit uncommitted on top"""
        self.changelog.write_bytes(COMMITTED)
        self.git("init", "-q")
        self.git("add", "changelog.txt")
        self.git("commit", "-q", "-m", "test fixture")
        self.changelog.write_bytes(USER_EDIT)

    def run_command(self, command, change):
        """The hooks' result for a command during which change() happens"""
        payload = {"session_id": "test", "tool_input": {"command": command}}
        self.assertIsNone(run_hook(guard.pre_bash, payload))
        change()
        return run_hook(guard.post_bash, payload)

    def saved(self, kind):
        [path] = self.root.glob("propertyrandomizer-changelog-test-*-" + kind + ".txt")
        return path

    def test_save_during_an_unrelated_command_is_kept(self):
        result = self.run_command("python3 dev/run-tests.py", lambda: self.changelog.write_bytes(SAVED_DURING))
        self.assertEqual(SAVED_DURING, self.changelog.read_bytes())
        self.assertNotIn("decision", result)
        self.assertEqual(USER_EDIT, self.saved("before").read_bytes())
        self.assertIn(str(self.saved("before")), result["hookSpecificOutput"]["additionalContext"])

    def test_save_during_a_git_command_on_other_files_is_kept(self):
        self.commit()
        result = self.run_command("git checkout -- src", lambda: self.changelog.write_bytes(SAVED_DURING))
        self.assertEqual(SAVED_DURING, self.changelog.read_bytes())
        self.assertNotIn("decision", result)

    def test_command_naming_the_changelog_is_undone(self):
        written = b"Written by the command\n"
        result = self.run_command("""python3 -c "import shutil; shutil.copy('draft', 'changelog.txt')" """,
                                  lambda: self.changelog.write_bytes(written))
        self.assertEqual("block", result["decision"])
        self.assertEqual(USER_EDIT, self.changelog.read_bytes())
        self.assertEqual(written, self.saved("replaced").read_bytes())
        self.assertIn(str(self.saved("replaced")), result["reason"])

    def test_bulk_copy_is_undone(self):
        result = self.run_command("rsync -a ../scratch-copy/ .", lambda: self.changelog.write_bytes(COMMITTED))
        self.assertEqual("block", result["decision"])
        self.assertEqual(USER_EDIT, self.changelog.read_bytes())

    def test_git_reset_inside_a_script_is_undone(self):
        self.commit()
        result = self.run_command("python3 scratch/try-head.py", lambda: self.git("stash", "-q"))
        self.assertEqual("block", result["decision"])
        self.assertEqual(USER_EDIT, self.changelog.read_bytes())

    def test_deleted_changelog_is_put_back(self):
        result = self.run_command("python3 scratch/clean.py", self.changelog.unlink)
        self.assertEqual("block", result["decision"])
        self.assertEqual(USER_EDIT, self.changelog.read_bytes())

    def test_unchanged_changelog_says_nothing(self):
        self.assertIsNone(self.run_command("rsync -a ../scratch-copy/ .", lambda: None))


if __name__ == "__main__":
    unittest.main()
