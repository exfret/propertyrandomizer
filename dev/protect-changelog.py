#!/usr/bin/env python3
"""Keeps Claude from editing changelog.txt: the user writes the changelog themselves.

Claude Code hook modes (hook JSON on stdin):
  --hook pre-edit    PreToolUse for Write/Edit/MultiEdit/NotebookEdit: denies the call when it targets changelog.txt
  --hook pre-bash    PreToolUse for Bash: denies commands that look like they write changelog.txt, and snapshots the file
  --hook post-bash   PostToolUse for Bash: if the command changed changelog.txt anyway, restores the snapshot and tells Claude

The user can save the changelog between the snapshot and post-bash: the snapshot is taken before any permission prompt,
and some commands run for minutes. A hook can't see who wrote the file, so post-bash restores it only when the command
could have written it (changed_by_command) and keeps any other change as the user's. The version it doesn't keep is
saved next to the snapshot, so a wrong guess loses nothing.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

REPO = os.environ.get("CLAUDE_PROJECT_DIR") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROTECTED = "changelog.txt"
PATH = os.path.join(REPO, PROTECTED)
# Anything that mentions the file next to something that writes files
MENTION_RE = re.compile(r"changelog\.txt", re.IGNORECASE)
WRITE_RE = re.compile(r"(sed\s+-[a-zA-Z]*i|perl\s+-[a-zA-Z]*i|>>?|\btee\b|\bopen\(|\bmv\b|\bcp\b|\brm\b|git\s+(checkout|restore|stash)|\bpatch\b|\btruncate\b|\bapply\b)")
# Commands that could write the file: ones that name it (also through a glob), and tools that copy, unpack, patch or edit files in bulk
NAME_RE = re.compile(r"changelog(\.txt|\.?[*?\[])", re.IGNORECASE)
BULK_WRITE_RE = re.compile(r"\b(rsync|ditto|unzip|tar|patch)\b|\bcp\s+(-\S+\s+)*-[a-zA-Z]*[rRa]|\b(sed|perl)\s+-[a-zA-Z]*i|\bgit\b[^;&|\n]*\sapply\b")


def snapshot_path(payload):
    session = re.sub(r"[^A-Za-z0-9_-]", "", payload.get("session_id", "nosession"))
    return os.path.join(tempfile.gettempdir(), f"propertyrandomizer-changelog-{session}.snapshot")


def read(path):
    if not os.path.isfile(path):
        return None
    with open(path, "rb") as f:
        return f.read()


def save_copy(payload, content, kind):
    path = os.path.splitext(snapshot_path(payload))[0] + time.strftime("-%Y%m%d-%H%M%S-") + kind + ".txt"
    with open(path, "wb") as f:
        f.write(content)
    return path


def git_versions():
    """The file as HEAD and the index have it"""
    # Under a git hook, GIT_DIR and GIT_INDEX_FILE point at whichever repository runs it
    environment = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    versions = []
    for spec in ("HEAD:" + PROTECTED, ":" + PROTECTED):
        result = subprocess.run(["git", "cat-file", "blob", spec], cwd=REPO, env=environment, capture_output=True)
        if result.returncode == 0:
            versions.append(result.stdout)
    return versions


def changed_by_command(command, content):
    """Whether the command could have left the file with this content (None: deleted, which no edit of the user's does)"""
    if content is None or NAME_RE.search(command) or BULK_WRITE_RE.search(command):
        return True
    # A stash, checkout or reset leaves git's own version, even from inside a script; the user's edits almost never do
    return content in git_versions()


def decide(decision, reason):
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": decision,
        "permissionDecisionReason": reason,
    }}))


def targets_changelog(file_path):
    if not file_path:
        return False
    return os.path.realpath(file_path) == os.path.realpath(PATH)


def pre_edit(payload):
    if targets_changelog(payload.get("tool_input", {}).get("file_path", "")):
        decide("deny", "protect-changelog: changelog.txt is written by the user, not by Claude. Leave it alone and mention in your reply what would go in it.")


def pre_bash(payload):
    command = payload.get("tool_input", {}).get("command", "")
    if MENTION_RE.search(command) and WRITE_RE.search(command):
        decide("deny", "protect-changelog: this command looks like it writes changelog.txt, which the user writes themselves. Read it if you need to, but never change it.")
        return
    snap = snapshot_path(payload)
    if os.path.isfile(PATH):
        shutil.copyfile(PATH, snap)
    elif os.path.exists(snap):
        os.remove(snap)


def post_bash(payload):
    snap = snapshot_path(payload)
    before = read(snap)
    if before is None:
        return
    after = read(PATH)
    if after == before:
        return
    if changed_by_command(payload.get("tool_input", {}).get("command", ""), after):
        reason = "protect-changelog: your command changed changelog.txt, which the user writes themselves. It has been restored to its previous content; don't try again, and tell the user what you wanted to add."
        if after is not None:
            reason += " If the user was editing it at the same time, the version that was replaced is saved in " + save_copy(payload, after, "replaced") + "; tell them."
        shutil.copyfile(snap, PATH)
        print(json.dumps({"decision": "block", "reason": reason}))
    else:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PostToolUse",
            "additionalContext": "protect-changelog: changelog.txt changed while your command ran. Your command doesn't look like it writes it, so the change was kept as the user's own edit. The version from before is saved in " + save_copy(payload, before, "before") + "; if your command did write the changelog, tell the user.",
        }}))


def main(argv):
    if len(argv) != 2 or argv[0] != "--hook" or argv[1] not in ("pre-edit", "pre-bash", "post-bash"):
        print("usage: protect-changelog.py --hook pre-edit|pre-bash|post-bash", file=sys.stderr)
        return 2
    payload = json.load(sys.stdin)
    {"pre-edit": pre_edit, "pre-bash": pre_bash, "post-bash": post_bash}[argv[1]](payload)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
