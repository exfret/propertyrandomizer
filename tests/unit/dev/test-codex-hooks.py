#!/usr/bin/env python3
"""Codex must enforce the existing Claude guards, including multi-file patches."""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("codex_hooks", ROOT / "dev/codex-hooks.py")
hooks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hooks)


def payload(event="PreToolUse", name="apply_patch", command="", **extra):
    return {"hook_event_name": event, "tool_name": name, "cwd": str(ROOT),
            "session_id": "test", "tool_use_id": "call-1",
            "tool_input": {"command": command}, **extra}


def configuration(event, command, matcher=""):
    return {"hooks": {event: [{"matcher": matcher, "hooks": [
        {"type": "command", "command": command}]}]}}


class InventoryTests(unittest.TestCase):
    def test_every_claude_event_has_a_codex_entry(self):
        claude = json.loads((ROOT / ".claude/settings.json").read_text())["hooks"]
        codex = json.loads((ROOT / ".codex/hooks.json").read_text())["hooks"]
        self.assertEqual(set(claude), set(codex))
        self.assertEqual(set(claude), set(hooks.EVENTS))
        for event, groups in codex.items():
            self.assertEqual(len(groups), 1)
            self.assertEqual(len(groups[0]["hooks"]), 1)
            self.assertIn("dev/codex-hooks.py", groups[0]["hooks"][0]["command"])
            if event in ("PreToolUse", "PostToolUse"):
                for name in ("Bash", "apply_patch", "Write", "Edit", "MultiEdit", "NotebookEdit"):
                    self.assertRegex(name, groups[0]["matcher"])
        for event, groups in claude.items():
            for group in groups:
                for handler in group["hooks"]:
                    self.assertTrue(handler["type"] == "command" or
                                    (handler["type"] == "prompt" and event == "Stop" and
                                     "Unverified game facts" in handler.get("prompt", "")))


class TranslationTests(unittest.TestCase):
    def test_patch_checks_all_paths_and_both_ends_of_moves(self):
        patch = """*** Begin Patch
*** Add File: new.py
+pass
*** Update File: old.lua
*** Move to: nested/renamed.lua
@@
-old
+new
*** Delete File: gone.lua
*** End Patch
"""
        calls = hooks.calls_for(payload(command=patch))
        self.assertEqual(["new.py", "old.lua", "nested/renamed.lua", "gone.lua"],
                         [str(Path(call["tool_input"]["file_path"]).relative_to(ROOT)) for call in calls])
        self.assertEqual(["Write", "Edit", "Edit", "Edit"], [call["tool_name"] for call in calls])

    def test_relative_paths_use_the_hook_cwd(self):
        call = payload(command="*** Begin Patch\n*** Update File: ../changelog.txt\n*** End Patch\n",
                       cwd=str(ROOT / "src"))
        self.assertEqual(str(ROOT / "changelog.txt"), hooks.calls_for(call)[0]["tool_input"]["file_path"])

    def test_unknown_patch_is_rejected(self):
        with self.assertRaises(ValueError):
            hooks.calls_for(payload(command="unrecognized patch encoding"))

    def test_unified_exec_and_concurrent_shell_calls(self):
        first = payload(name="exec_command", tool_input={"cmd": "echo example"})
        second = dict(first, tool_use_id="call-2")
        before = hooks.calls_for(first)[0]
        after = hooks.calls_for(dict(first, hook_event_name="PostToolUse"))[0]
        self.assertEqual("Bash", before["tool_name"])
        self.assertEqual("echo example", before["tool_input"]["command"])
        self.assertEqual(before["session_id"], after["session_id"])
        self.assertNotEqual(before["session_id"], hooks.calls_for(second)[0]["session_id"])

    def test_unknown_handler_fails_closed(self):
        config = {"hooks": {"Stop": [{"hooks": [{"type": "agent"}]}]}}
        with self.assertRaises(ValueError):
            hooks.run(payload("Stop"), config)

    def test_approval_request_is_denied_instead_of_ignored(self):
        request = {"hookSpecificOutput": {"permissionDecision": "ask",
                   "permissionDecisionReason": "Review exact diff 1234"}}
        result = subprocess.CompletedProcess([], 0, json.dumps(request), "")
        with mock.patch.object(hooks.subprocess, "run", return_value=result):
            response = hooks.run(payload(name="Bash"), configuration("PreToolUse", "checker"))
        decision = response["hookSpecificOutput"]
        self.assertEqual("deny", decision["permissionDecision"])
        self.assertIn("Review exact diff 1234", decision["permissionDecisionReason"])
        self.assertIn("outside the agent tool path", decision["permissionDecisionReason"])

    def test_failed_check_is_not_silenced(self):
        result = subprocess.CompletedProcess([], 2, "", "Style error")
        with mock.patch.object(hooks.subprocess, "run", return_value=result):
            response = hooks.run(payload("Stop"), configuration("Stop", "checker"))
        self.assertEqual("block", response["decision"])
        self.assertEqual("Style error", response["reason"])

    def test_stop_review_does_not_loop(self):
        config = {"hooks": {"Stop": [{"hooks": [
            {"type": "prompt", "prompt": "Unverified game facts"}]}]}}
        self.assertIn("game-fact", hooks.run(payload("Stop"), config)["reason"])
        self.assertEqual({}, hooks.run(payload("Stop", stop_hook_active=True), config))

    def test_new_prompt_hooks_cannot_be_silently_replaced_with_fact_review(self):
        config = {"hooks": {"Stop": [{"hooks": [
            {"type": "prompt", "prompt": "Review something else"}]}]}}
        with self.assertRaises(ValueError):
            hooks.run(payload("Stop"), config)


class RealGuardTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        (self.root / "dev").mkdir()
        for name in ("protect-changelog.py", "ai-files.py"):
            shutil.copyfile(ROOT / "dev" / name, self.root / "dev" / name)
        self.patch = mock.patch.object(hooks, "ROOT", self.root)
        self.patch.start()
        self.addCleanup(self.patch.stop)
        # The changelog guard keeps its snapshots and backups in the temp folder
        temp_folder = mock.patch.dict(os.environ, {"TMPDIR": str(self.root)})
        temp_folder.start()
        self.addCleanup(temp_folder.stop)
        (self.root / "changelog.txt").write_text("User's uncommitted changelog\n")

    def guard(self, mode, call):
        command = 'python3 "$CLAUDE_PROJECT_DIR/dev/protect-changelog.py" --hook ' + mode
        return hooks.run(call, configuration(call["hook_event_name"], command))

    def test_changelog_patch_denied_in_multi_file_patch(self):
        patch = "*** Begin Patch\n*** Update File: other.lua\n*** Update File: changelog.txt\n*** End Patch\n"
        result = self.guard("pre-edit", payload(command=patch, cwd=str(self.root)))
        self.assertEqual("deny", result["hookSpecificOutput"]["permissionDecision"])

    def test_changelog_move_target_denied(self):
        patch = "*** Begin Patch\n*** Update File: other.txt\n*** Move to: changelog.txt\n*** End Patch\n"
        result = self.guard("pre-edit", payload(command=patch, cwd=str(self.root)))
        self.assertEqual("deny", result["hookSpecificOutput"]["permissionDecision"])

    def test_direct_shell_write_denied(self):
        result = self.guard("pre-bash", payload(name="Bash", command="echo change > changelog.txt"))
        self.assertEqual("deny", result["hookSpecificOutput"]["permissionDecision"])

    def test_bulk_copy_change_restores_only_the_call_snapshot(self):
        call = payload(name="Bash", command="rsync -a ../scratch-copy/ .")
        original = (self.root / "changelog.txt").read_bytes()
        self.assertEqual({}, self.guard("pre-bash", call))
        (self.root / "changelog.txt").write_text("Stale scratch copy\n")
        result = self.guard("post-bash", dict(call, hook_event_name="PostToolUse"))
        self.assertEqual("block", result["decision"])
        self.assertEqual(original, (self.root / "changelog.txt").read_bytes())

    def test_user_save_during_an_unrelated_command_is_kept(self):
        call = payload(name="Bash", command="python3 some-generator.py")
        self.assertEqual({}, self.guard("pre-bash", call))
        (self.root / "changelog.txt").write_text("The user's newer changelog\n")
        result = self.guard("post-bash", dict(call, hook_event_name="PostToolUse"))
        self.assertNotIn("decision", result)
        self.assertIn("kept as the user's own edit", result["hookSpecificOutput"]["additionalContext"])
        self.assertEqual("The user's newer changelog\n", (self.root / "changelog.txt").read_text())

    def test_reads_allowed(self):
        self.assertEqual({}, self.guard("pre-bash", payload(name="Bash", command="cat changelog.txt")))

    def test_commit_of_existing_file_needs_human(self):
        def git(*args):
            return subprocess.run(["git", "-C", str(self.root), *args], check=True,
                                  capture_output=True, text=True)
        git("init")
        git("config", "user.email", "test@example.com")
        git("config", "user.name", "Test")
        git("-c", "core.hooksPath=/dev/null", "commit", "--allow-empty", "-m", "test fixture")
        git("add", "changelog.txt")
        command = 'python3 "$CLAUDE_PROJECT_DIR/dev/ai-files.py" --hook pre-bash'
        result = hooks.run(payload(name="Bash", command="git commit -m change"),
                           configuration("PreToolUse", command))
        self.assertEqual("deny", result["hookSpecificOutput"]["permissionDecision"])
        self.assertIn("non-AI", result["hookSpecificOutput"]["permissionDecisionReason"])


if __name__ == "__main__":
    unittest.main()
