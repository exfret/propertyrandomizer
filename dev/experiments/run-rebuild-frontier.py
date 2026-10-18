#!/usr/bin/env python3
"""Benchmark the rebuild frontier prototype in an isolated native Space Age load.

Only the retained snapshot loads the experiment. All game processes go through
dev/run-tests.py and its session limiter, with one process at a time. Native log
timestamps bracket prototype phases; --profile adds sampling overhead and is a
separate diagnostic, not the acceptance timing. A normal runner pass validates
the loaded game, not necessarily the experimental graph (see FRONTIER records).
"""

import argparse
import hashlib
import importlib.util
import json
import os
import pathlib
import platform
import re
import subprocess
import sys
import tempfile
import time


ROOT = pathlib.Path(__file__).resolve().parents[2]
PROTOTYPE = pathlib.Path("dev/experiments/rebuild-frontier.lua")
PREFIX = 'local frontier_prototype = require("dev/experiments/rebuild-frontier")\nfrontier_prototype.install()\n'
PHASE = re.compile(r"^\s*(\d+(?:\.\d+)?)\s+.*?\bFRONTIER (begin|end) (\S+)")


def source_hash(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def read_measurements(folder):
    measurements = []
    for path in sorted((folder / "test-runs").glob("*/runs/*/create.log")):
        if "latest" in path.parts:
            continue
        starts = {}
        elapsed = []
        records = []
        for line in path.read_text(errors="replace").splitlines():
            if "FRONTIER " in line:
                records.append(line)
            match = PHASE.search(line)
            if match is None:
                continue
            stamp, event, name = match.groups()
            if event == "begin":
                starts.setdefault(name, []).append(float(stamp))
            elif starts.get(name):
                elapsed.append({"phase": name, "seconds": round(float(stamp) - starts[name].pop(), 3)})
        measurements.append({"log": str(path), "phases": elapsed,
                             "unclosed_phases": {name: values for name, values in starts.items() if values},
                             "records": records})
    return measurements


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=pathlib.Path, help="use a retained source snapshot, overlaying the current prototype and sorter")
    parser.add_argument("--dupes", type=int, default=0, help="number of extra copies; zero tests native Space Age")
    parser.add_argument("--preview", action="store_true", help="also enable the unified preview randomizations")
    parser.add_argument("--repeat", type=int, default=1, help="repeat exactly the same seeded config serially")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--profile", action="store_true", help="sample Lua stacks; adds overhead, use separately from acceptance timings")
    parser.add_argument("--profile-interval", type=int, default=100000)
    parser.add_argument("--prepare-only", action="store_true", help="write snapshot/config/metadata without launching Factorio")
    args = parser.parse_args(argv)
    if args.repeat < 1 or not 0 <= args.dupes <= 8 or args.profile_interval < 1:
        parser.error("repeat and profile-interval must be positive; dupes must be 0 through 8")
    if not (ROOT / PROTOTYPE).is_file():
        parser.error("the prototype is not present yet: " + str(ROOT / PROTOTYPE))

    spec = importlib.util.spec_from_file_location("frontier_run_tests", ROOT / "dev/run-tests.py")
    runner = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = runner
    spec.loader.exec_module(runner)
    folder = pathlib.Path(tempfile.mkdtemp(prefix="rebuild-frontier-"))
    snapshot = folder / "source"
    runner.snapshot(str(snapshot), None, False, str(args.source) if args.source is not None else None)
    # Freeze all experiment dependencies even when --source is an older snapshot.
    proof_helper = pathlib.Path("dev/experiments/rebuild-proof-sort.py")
    overlays = [PROTOTYPE, proof_helper, pathlib.Path("src/lib/sort/context-sort.lua")]
    for relative in overlays:
        destination = snapshot / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes((ROOT / relative).read_bytes())
    proof_spec = importlib.util.spec_from_file_location("frontier_proof_sort", snapshot / proof_helper)
    proof_sort = importlib.util.module_from_spec(proof_spec)
    sys.modules[proof_spec.name] = proof_sort
    proof_spec.loader.exec_module(proof_sort)
    proof_sort.install(snapshot)
    entry = snapshot / "data-final-fixes.lua"
    original = entry.read_text()
    if original.startswith(PREFIX):
        original = original[len(PREFIX):]
    entry.write_text(PREFIX + original)

    options = ["logistic=none", "production=none", "military=none", "misc=none",
               "dev-unified=false", "tech-tree-rebuild=true",
               "unified-preview=" + ("true" if args.preview else "false"),
               "dupes=" + ("true" if args.dupes else "false")]
    if args.dupes:
        options.append("dupe-count=" + str(args.dupes))
    configs = folder / "configs.txt"
    configs.write_text((snapshot / "tests/configs.txt").read_text() + "\n" + "\n".join(
        "config rebuild-frontier-" + str(index + 1) + " settings seeds=" + str(args.seed) + " " + " ".join(options)
        for index in range(args.repeat)) + "\n")
    runner.CONFIGS = str(configs)
    runner.MOD_CONFIGS = str(snapshot / "tests/mod-configs")
    runner.HELPER_MOD = str(snapshot / "dev/test-helper-mod")
    runner.PROFILER_MOD = str(snapshot / "dev/profiler-mod")
    # Keep these logs out of other chats' shared cache pruning.
    runner.CACHE_DIR = str(folder / "test-runs")
    command = ["settings", "--modset", "sa", "--only", "rebuild-frontier-", "--jobs", "1", "--dir", str(snapshot)]
    if args.profile:
        command.extend(["--profile", "--profile-interval", str(args.profile_interval)])
    git = subprocess.run(["git", "rev-parse", "HEAD"], cwd=ROOT, capture_output=True, text=True, check=True)
    metadata = {
        "source": str(snapshot), "git_head": git.stdout.strip(), "command": command,
        "options": vars(args) | {"source": str(args.source) if args.source is not None else None},
        "source_sha256": {str(path): source_hash(snapshot / path) for path in overlays},
        "platform": platform.platform(), "logical_cpu_count": os.cpu_count(),
        "load_average_before": os.getloadavg(), "started_at_unix": time.time(),
        "measurement": "Native log timestamp deltas; wall time includes contention, garbage collection, and logging. Sampling is disabled unless --profile is supplied.",
    }
    output = folder / "benchmark.json"
    output.write_text(json.dumps(metadata, indent=2) + "\n")
    print("Isolated source:", snapshot, flush=True)
    print("Benchmark metadata:", output, flush=True)
    if args.prepare_only:
        return 0
    code = None
    try:
        code = runner.main(command)
        return code
    finally:
        metadata.update({"runner_exit_code": code, "finished_at_unix": time.time(),
                         "load_average_after": os.getloadavg(), "runs": read_measurements(folder)})
        output.write_text(json.dumps(metadata, indent=2) + "\n")
        for run in metadata["runs"]:
            print("Native phases:", run["log"], flush=True)
            for phase in run["phases"]:
                print("  " + phase["phase"] + ": " + format(phase["seconds"], ".3f") + " s", flush=True)
        print("Benchmark metadata:", output, flush=True)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
