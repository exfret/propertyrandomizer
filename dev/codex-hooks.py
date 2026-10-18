#!/usr/bin/env python3
"""Run the project's Claude command hooks with Codex lifecycle inputs.

Source: .claude/settings.json. Codex supplies Bash commands and apply_patch text
in tool_input.command (https://learn.chatgpt.com/docs/hooks). Its unsupported
PreToolUse 'ask' decision must fail closed, never silently execute an approval.
"""
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
EVENTS = ("UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop")
GAME_FACT_REVIEW = (
    "Before finishing, review your reply under CLAUDE.md's game-fact rule. "
    "Every specific game fact needs its verification source, or a question to the user. "
    "Codex cannot run the Claude prompt-type reviewer; perform this review yourself."
)


def patch_calls(payload):
    """Expand patch operations, including both ends of a move, for file guards."""
    value = payload.get("tool_input", {})
    patch = value.get("command", "") if isinstance(value, dict) else value
    if not isinstance(patch, str) or not patch.startswith("*** Begin Patch\n"):
        raise ValueError("Unrecognized apply_patch input; cannot check protected paths")
    paths = []
    for line in patch.splitlines():
        match = re.fullmatch(r"\*\*\* (Add File|Update File|Delete File|Move to): (.+)", line)
        if match:
            kind, path = match.groups()
            resolved = Path(path)
            if not resolved.is_absolute():
                resolved = Path(payload.get("cwd", str(ROOT))) / resolved
            call = dict(payload, tool_name="Write" if kind == "Add File" else "Edit",
                        tool_input={"file_path": str(resolved.resolve())})
            paths.append(call)
    if not paths:
        raise ValueError("Patch contains no recognized file operations")
    return paths


def calls_for(payload):
    name = payload.get("tool_name", "")
    if name == "apply_patch":
        return patch_calls(payload)
    if name in ("exec_command", "shell", "shell_command", "Bash"):
        value = payload.get("tool_input", {})
        command = value.get("command", value.get("cmd", ""))
        if isinstance(command, list):
            command = shlex.join(command)
        # The changelog hook snapshots per session. Isolate concurrent calls,
        # retaining the same key for their matching pre/post events.
        session = payload.get("session_id", "unknown")
        invocation = payload.get("tool_use_id", "")
        return [dict(payload, tool_name="Bash", session_id=session + "-" + invocation,
                     tool_input={**value, "command": command})]
    return [payload]


def handlers(config, payload):
    event = payload["hook_event_name"]
    calls = calls_for(payload) if event in ("PreToolUse", "PostToolUse") else [payload]
    for group in config["hooks"].get(event, []):
        matcher = group.get("matcher", "")
        for call in calls:
            if matcher and re.search(matcher, call.get("tool_name", "")) is None:
                continue
            for handler in group["hooks"]:
                yield handler, call


def run(payload, config=None):
    if config is None:
        config = json.loads((ROOT / ".claude/settings.json").read_text())
    event = payload["hook_event_name"]
    failures = []
    context = []
    environment = dict(os.environ, CLAUDE_PROJECT_DIR=str(ROOT))
    for handler, call in handlers(config, payload):
        if (handler["type"] == "prompt" and event == "Stop" and
                "Unverified game facts" in handler.get("prompt", "")):
            # The supported equivalent is a self-review reminder, not an
            # independent model evaluation. Avoid an endless Stop continuation.
            if not payload.get("stop_hook_active"):
                failures.append(GAME_FACT_REVIEW)
            continue
        if handler["type"] != "command":
            raise ValueError("Unsupported Claude hook handler: " + handler["type"])
        result = subprocess.run(handler["command"], shell=True, cwd=ROOT, env=environment,
                                input=json.dumps(call), text=True, capture_output=True,
                                timeout=handler.get("timeout", 60))
        raw = result.stdout.strip()
        output = json.loads(raw) if raw else {}
        if not isinstance(output, dict):
            raise ValueError("Hook output must be a JSON object: " + handler["command"])
        detail = output.get("hookSpecificOutput", {})
        decision = detail.get("permissionDecision")
        if decision in ("deny", "ask"):
            reason = detail.get("permissionDecisionReason", "Hook requires human review")
            if decision == "ask":
                reason += ("\nCodex does not support hook approval prompts. Show the user "
                           "the exact review request and ask them to run this command "
                           "outside the agent tool path. Do not bypass this guard.")
            failures.append(reason)
        elif decision not in (None, "allow"):
            raise ValueError("Unsupported hook decision: " + str(decision))
        if output.get("decision") == "block":
            failures.append(output.get("reason", "Blocked by project hook"))
        if result.returncode:
            failures.append(result.stderr.strip() or raw or
                            "Hook failed: " + handler["command"])
        elif result.stderr.strip():
            context.append(result.stderr.strip())
        if output.get("systemMessage"):
            context.append(output["systemMessage"])
        if detail.get("additionalContext"):
            context.append(detail["additionalContext"])
    if event == "UserPromptSubmit":
        context.append("Follow CLAUDE.md and AGENTS.md, including changelog protection, "
                       "human approval and commit ownership rules. " + GAME_FACT_REVIEW)
    response = {}
    if failures:
        reason = "\n\n".join(failures)
        if event == "PreToolUse":
            response["hookSpecificOutput"] = {"hookEventName": event,
                "permissionDecision": "deny", "permissionDecisionReason": reason}
        else:
            response.update(decision="block", reason=reason)
    if context:
        if event in ("UserPromptSubmit", "PreToolUse", "PostToolUse"):
            response.setdefault("hookSpecificOutput", {"hookEventName": event})[
                "additionalContext"] = "\n\n".join(context)
        else:
            response["systemMessage"] = "\n\n".join(context)
    return response


def main():
    try:
        payload = json.load(sys.stdin)
        if payload.get("hook_event_name") not in EVENTS:
            raise ValueError("Unsupported hook event: " + str(payload.get("hook_event_name")))
        print(json.dumps(run(payload)))
        return 0
    except Exception as error:
        # Any unexpected adapter failure must block too; exit 1 would let some
        # lifecycle hooks fail open. Never turn a broken guard into permission.
        print("codex-hooks: " + str(error), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
