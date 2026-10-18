# propertyrandomizer

This project's instructions for coding agents are in `CLAUDE.md`, next to this file. Read it before starting work and follow all of it; it applies to you as much as to Claude.

## Hook parity

At the start of each task, also read `.claude/settings.json` and the scripts it invokes. That configuration is the source of truth for the project's hook rules; new Claude hooks apply to Codex too. Do not assume that reading `CLAUDE.md` alone covers the hooks.

`.codex/hooks.json` connects Codex lifecycle events to `dev/codex-hooks.py`, which reuses the Claude command hooks and adapts Bash and multi-file `apply_patch` inputs. Project hooks require the user to review and trust them through Codex's `/hooks` interface. Until activation is verified, perform all the checks below manually. Instructions still apply to tools that hooks cannot observe (including other file-writing tools and interactive shell input).

- **Never edit, delete, rename, regenerate, or restore `changelog.txt`.** The user writes it. This includes patches, shell commands, formatters, scripts, and Git operations. Preserve the user's existing content, including uncommitted edits. Mention proposed changelog entries in your reply instead. This rule comes from `dev/protect-changelog.py`; a coding task does not authorize a changelog edit.
- **Respect file ownership when committing.** `dev/ai-files.py` permits commits without additional approval only for files it tracks as created and exclusively edited by the AI, with the exact content hashes still matching. Treat untracked ownership, pre-existing files, shell-written files, and files changed by a human or another tool as non-AI. Before committing those, show the exact proposed diff and file list and obtain explicit approval for that commit. Stage separately from committing; never combine staging or other Git mutations with `git commit`. Do not fabricate ownership records or bypass hooks.
- **Approval hooks must never silently allow a command.** Codex currently does not support Claude's `permissionDecision: "ask"`; the adapter converts it to a denial. Explain the hook's reason in chat and show the exact changes/IDs needing approval. The user must run that approval command or commit themselves outside the agent tool path. Do not disable the hook, alter receipts, or substitute automatic approval review for human consent.
- **Check edits immediately.** After each Lua edit (including shell-written changes), run `python3 dev/style-check.py <changed-paths>` and fix errors introduced by your changes before continuing. Review warnings and fix them unless intentional.
- **Protect approval state.** Never directly edit player-text receipts, hardcoded-name approvals, the AI ownership manifest, or `dev/node-types.json`. Use the established scripts only after the required human review. Existing pending drafts and approvals are not authorized by an unrelated coding task.
- **Review replies for game facts.** Codex skips Claude's prompt-type Stop hook, so before sending any reply, check every game fact against the rule in `CLAUDE.md`: cite where it was verified or ask the user. Do not claim an independent model reviewed the reply.

Before finishing, run all of the following even if native hooks are enabled. Fix issues introduced by your changes; report unrelated pre-existing findings without editing or approving them:

- Run `python3 dev/style-check.py` and fix its errors in your changes (it checks require placement, among other Lua style).
- Run `python3 dev/review-player-text.py`. If your changes affect player-facing wording, show the complete diffs and wait for explicit human approval of the exact review IDs before running `--approve ID...`. Claude's permission prompt does not run for Codex: ask in chat and wait for the answer. Existing pending drafts are not approved by a new coding task; report them without approving them. Never edit review receipts directly or bypass the pre-commit check.
- Run `python3 dev/hardcoded-names.py`. Files whose basenames contain "test" are exempt as testing fixtures. Each table it lists needs the user's approval: show them the table and why the names can't be derived, and run `--approve <ids>` only after they approve those ids.
- Run `python3 dev/node-types.py`. Each dependency graph node type it lists is new and needs the user's approval: show them where it's created, what it models and roughly how many nodes it adds, and run `--approve --note "<what it models>" <types>` only after they approve those types. Never edit `dev/node-types.json` yourself.
- Run `python3 dev/check-progression-architecture.py` as required by `CLAUDE.md`.
- Confirm `changelog.txt` has not been changed by your work; never use a checkout/restore to make this check pass.
- Preserve the Git pre-commit hook (`dev/git-hooks/pre-commit`, configured through `core.hooksPath`). It additionally checks staged localisation, node types and progression architecture, rejects generated `graphics/dupes/`, and runs the relevant test/performance comparison. Never skip it or change its baselines to make a commit pass.

When hooks or this adapter change, run `python3 dev/run-unit-tests.py --only test-codex-hooks`. Check the hook inventory against `.claude/settings.json`, and document unsupported handlers explicitly instead of silently dropping them.
