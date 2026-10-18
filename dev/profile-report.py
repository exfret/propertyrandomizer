#!/usr/bin/env python3
# Ranks instruction samples and optional memory windows from dev/run-tests.py --profile.
#
# The profiler logs "PRPROF <stack id>" every so many Lua instructions; each sample gets the wall time since the sample before, from the log's timestamps
# Secondary elapsed times include C functions, GC and profiler overhead, approximately attributed to the interval's endpoint stack.
# Times are wall time on a machine that may be busy with other runs, so compare shares more than seconds
#
# Usage:
#   dev/profile-report.py LOG [--source DIR] [--top N] [--tree-min PERCENT]
#     LOG            a run's create.log
#     --source DIR   the mod folder the run used, for function names (default: this repo)

import argparse
import collections
import csv
import json
import os
import re
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GAME_DATA = "/Applications/factorio.app/Contents/data"
LINE = re.compile(r"^\s*(\d+\.\d+) (.*)$")
SAMPLE = re.compile(r"PRPROF (\d+)(?: (\d+))?(?: pc=(-?\d+))?(?: kb=([\d.eE+-]+))?$")
ALLOC = re.compile(r"PRPROFALLOC kb=([\d.eE+-]+)$")
LIVE = re.compile(r"PRPROFGC live=([\d.eE+-]+)$")
START = re.compile(r"PRPROF start interval=(\d+)")
STOP = re.compile(r"PRPROF stop samples=(\d+)")
DEFINITIONS = re.compile(r"(PRPROFFN|PRPROFST) (.*)$")
# The data stage's phases, from the randomizer's own log lines; a phase lasts until the next one starts
PHASES = [
    ("data stage before the randomizer's data-final-fixes", re.compile(r"PRPROF start")),
    ("randomizer: reformat, shared references", re.compile(r"Loading mod propertyrandomizer .*\(data-final-fixes\.lua\)")),
    ("randomizer: config, duplicates, planetary stages", re.compile(r"data-final-fixes\.lua:\d+: Gathering config")),
    ("randomizer: planetary repairs, deposits, graph setup", re.compile(r"data-final-fixes\.lua:\d+: Loading in new dependency graph file")),
    ("randomizer: initial logic, sorts and costs", re.compile(r"data-final-fixes\.lua:\d+: Initial reachability check")),
    ("unified: graph prep", re.compile(r"execute\.lua:\d+: GRAPH PREP")),
    ("unified: claiming", re.compile(r"execute\.lua:\d+: CLAIMING")),
    ("unified: pools", re.compile(r"execute\.lua:\d+: CALCULATE POOLS")),
    ("unified: first pass", re.compile(r"execute\.lua:\d+: FIRST PASS")),
    ("unified: context reachability", re.compile(r"execute\.lua:\d+: CONTEXT REACHABILITY")),
    ("unified: shuffle", re.compile(r"execute\.lua:\d+: SHUFFLE")),
    ("unified: reflect, recycling, UNIFIEDCHECK", re.compile(r"execute\.lua:\d+: REFLECT")),
    ("randomizer: old logic graph", re.compile(r"data-final-fixes\.lua:\d+: Building dependency graph")),
    ("randomizer: old graph randomizations", re.compile(r"data-final-fixes\.lua:\d+: Applying graph-based randomizations")),
    ("randomizer: tech tree rebuild", re.compile(r"data-final-fixes\.lua:\d+: PROFILE tech tree rebuild")),
    ("randomizer: other graph work, final checks", re.compile(r"data-final-fixes\.lua:\d+: PROFILE after tech tree rebuild")),
    ("randomizer: numerical", re.compile(r"data-final-fixes\.lua:\d+: Applying numerical/misc randomizations")),
    ("randomizer: recycling, extra randomizations", re.compile(r"data-final-fixes\.lua:\d+: Done applying numerical/misc randomizations")),
    ("randomizer: fixes, final checks", re.compile(r"data-final-fixes\.lua:\d+: Applying fixes")),
    ("randomizer: control stage info", re.compile(r"data-final-fixes\.lua:\d+: Smuggling control info")),
    ("randomizer: result summary", re.compile(r"data-final-fixes\.lua:\d+: Logging what the randomization did")),
    ("randomizer: prototype log dump", re.compile(r"data-final-fixes\.lua:\d+: Writing data.raw to the log")),
    ("after the randomizer", re.compile(r"data-final-fixes\.lua:\d+: Done!")),
]
NAME_PATTERNS = [
    re.compile(r"function\s+([\w.:\[\]\"'-]+)\s*\("),
    re.compile(r"([\w.\[\]\"'-]+)\s*=\s*function\s*\("),
]


class Profile:
    def __init__(self, log_path):
        self.functions = {}
        self.stacks = {}
        # (stack id, seconds, phase) per sample
        self.samples = []
        # Parallel records preserve the public three-tuple samples used by older analysis scripts.
        self.details = []
        self.live = []
        self.probes = []
        self.gc_warnings = []
        self.memory_summary = ""
        self.complete = False
        self.attempts = []
        self.phase_seconds = collections.OrderedDict()
        self.interval = None
        self.total = 0.0
        self.end = 0.0
        last_sample = None
        phase = None
        phase_start = None
        with open(log_path, errors="replace") as f:
            for raw in f:
                match = LINE.match(raw.rstrip("\n"))
                if match is None:
                    continue
                time = float(match.group(1))
                text = match.group(2)
                self.end = time if not self.complete else self.end
                sample = SAMPLE.search(text)
                if sample is not None and last_sample is not None:
                    sid = int(sample.group(1))
                    self.samples.append((sid, time - last_sample, phase))
                    self.details.append({"time": time, "pc": sample.group(3), "kb": float(sample.group(4) or sample.group(2)) if sample.group(4) or sample.group(2) else None,
                                         "alloc": None})
                    last_sample = time
                    continue
                alloc = ALLOC.search(text)
                if alloc is not None and self.details:
                    self.details[-1]["alloc"] = float(alloc.group(1))
                    continue
                live = LIVE.search(text)
                if live is not None:
                    self.live.append((time, float(live.group(1)), phase))
                    continue
                if "PRPROFPROBE " in text:
                    self.probes.append(text.split("PRPROFPROBE ", 1)[1])
                if "PRPROFMEM " in text:
                    self.memory_summary = text.split("PRPROFMEM ", 1)[1]
                if "PRPROFGC invalid-window" in text:
                    self.gc_warnings.append((time, text.split("PRPROFGC ", 1)[1]))
                attempt = re.search(r"PROFILE unified attempt (\d+)$", text)
                if attempt:
                    self.attempts.append((int(attempt.group(1)), time, len(self.samples)))
                start = START.search(text)
                if start is not None:
                    self.interval = int(start.group(1))
                    last_sample = time
                if STOP.search(text) is not None:
                    last_sample = None
                    self.complete = True
                    if phase is not None:
                        self.phase_seconds[phase] = self.phase_seconds.get(phase, 0.0) + time - phase_start
                        phase = None
                definitions = DEFINITIONS.search(text)
                if definitions is not None:
                    target = self.functions if definitions.group(1) == "PRPROFFN" else self.stacks
                    for part in definitions.group(2).split("\t"):
                        number, _, value = part.partition("=")
                        target[int(number)] = value
                    continue
                if self.complete:
                    continue
                for name, pattern in PHASES:
                    if pattern.search(text):
                        if phase is not None:
                            self.phase_seconds[phase] = self.phase_seconds.get(phase, 0.0) + time - phase_start
                        phase = name
                        phase_start = time
                        break
        if phase is not None:
            self.phase_seconds[phase] = self.phase_seconds.get(phase, 0.0) + self.end - phase_start
        self.total = sum(seconds for _, seconds, _ in self.samples)
        # Stack id -> (function ids from the outermost call inwards, running line)
        self.parsed = {}
        for stack_id, text in self.stacks.items():
            frames, _, line = text.partition(";")
            ids = [int(part) for part in frames.split(",") if part != ""]
            ids.reverse()
            self.parsed[stack_id] = (ids, line)


class Names:
    # Readable names for function ids, from the source files the run loaded
    def __init__(self, functions, source):
        self.functions = functions
        self.roots = {
            "propertyrandomizer": source,
            "propertyrandomizer-test-helper": os.path.join(REPO, "dev", "test-helper-mod"),
            "propertyrandomizer-profiler": os.path.join(REPO, "dev", "profiler-mod"),
        }
        self.files = {}
        self.cache = {}

    def lines(self, path):
        if path not in self.files:
            try:
                with open(path, errors="replace") as f:
                    self.files[path] = f.read().splitlines()
            except OSError:
                self.files[path] = None
        return self.files[path]

    def location(self, function_id):
        key = self.functions.get(function_id, "?")
        if key.startswith("=[C]:"):
            return None, None, "[C] " + key[len("=[C]:"):]
        source, _, line = key.rpartition(":")
        match = re.match(r"@__(.+?)__/(.*)$", source)
        if match is None:
            return None, None, key
        mod, relative = match.groups()
        root = self.roots.get(mod, os.path.join(GAME_DATA, mod))
        short = relative if mod == "propertyrandomizer" else "__" + mod + "__/" + relative
        return os.path.join(root, relative), int(line), short

    def name(self, function_id):
        if function_id in self.cache:
            return self.cache[function_id]
        path, line, short = self.location(function_id)
        if path is None:
            result = short
        elif line == 0:
            result = short + " (main chunk)"
        else:
            label = "(anonymous)"
            lines = self.lines(path)
            if lines is not None and 0 < line <= len(lines):
                text = lines[line - 1].strip()
                for pattern in NAME_PATTERNS:
                    match = pattern.search(text)
                    if match is not None:
                        label = match.group(1)
                        break
                else:
                    label = "(anonymous: " + text[:60] + ")"
            result = short + ":" + str(line) + " " + label
        self.cache[function_id] = result
        return result


def percent(seconds, total):
    return (100 * seconds / total) if total > 0 else 0.0


def line_label(names, item):
    fid, line = item
    path, _, short = names.location(fid)
    lines = names.lines(path) if path else None
    code = lines[int(line) - 1].strip()[:110] if lines and line.isdigit() and 0 < int(line) <= len(lines) else ""
    return short + ":" + line + "  " + code


def instruction_counters(profile):
    counters = {name: collections.Counter() for name in ("self", "inclusive", "line", "pc", "phase", "path")}
    for (sid, _, phase), detail in zip(profile.samples, profile.details):
        counters["phase"][phase] += 1
        ids, line = profile.parsed.get(sid, ([], "?"))
        if not ids:
            continue
        counters["self"][ids[-1]] += 1
        counters["line"][(ids[-1], line)] += 1
        if detail["pc"] is not None and int(detail["pc"]) >= 0:
            counters["pc"][(ids[-1], line, detail["pc"])] += 1
        counters["path"][tuple(ids)] += 1
        for fid in set(ids):
            counters["inclusive"][fid] += 1
    return counters


def instruction_report(profile, names, top):
    count = len(profile.samples)
    out = ["Instruction sampling: %d samples x %s instructions = approximately %.3f billion Lua VM instructions"
           % (count, profile.interval, count * (profile.interval or 0) / 1e9),
           "Function/line/PC attribution is statistical; PC is an instruction index within its function, not an opcode.",
           "Inclusive percentages overlap across functions; unavailable program counters are omitted.",
           "Native work and automatic GC are not represented proportionally by instruction counts.",
           "Profile " + ("complete" if profile.complete else "INCOMPLETE: no stop record"), ""]
    counters = instruction_counters(profile)
    for title, key, label in (
        ("Phases by instruction samples", "phase", str),
        ("Self instruction samples", "self", names.name),
        ("Inclusive instruction samples (recursive functions counted once per sample)", "inclusive", names.name),
        ("Source line instruction samples", "line", lambda x: line_label(names, x)),
        ("Instruction positions", "pc", lambda x: line_label(names, x[:2]) + " [PC " + x[2] + "]"),
        ("Sampled call paths (outermost to innermost)", "path", lambda ids: " -> ".join(names.name(fid) for fid in ids)),
    ):
        out.append(title)
        for item, n in counters[key].most_common(top):
            out.append("  %9d %5.1f%% %8.3f G instructions  %s" % (n, percent(n, count), n * (profile.interval or 0) / 1e9, label(item)))
        out.append("")
    if profile.attempts:
        out.append("Unified attempt boundaries (sample index; phases remain separate)")
        for attempt, time, index in profile.attempts:
            out.append("  attempt %d at %.3f s, sample %d" % (attempt, time, index))
        out.append("")
    return out


def memory_report(profile, names, top):
    measured = [(sample, detail) for sample, detail in zip(profile.samples, profile.details) if detail["kb"] is not None]
    if not measured:
        return []
    out = ["Memory diagnostic (GC timing changed; peaks are not ordinary-run peaks)",
           "Allocation is net Lua growth between hook exit and next hook entry with automatic GC stopped.",
           "Hook allocations are excluded; native memory is excluded. Negative intervals are reported and excluded.",
           "Attribution to an interval's endpoint stack is approximate; window totals are not extrapolated to the whole load.",
           "Live figures include the profiler's retained symbol tables."]
    peak_sample, peak = max(measured, key=lambda row: row[1]["kb"])
    out.append("Lua sampled peak %.1f MiB at %.3f s (%s)" % (peak["kb"] / 1024, peak["time"], peak_sample[2]))
    peak_ids, _ = profile.parsed.get(peak_sample[0], ([], "?"))
    out.append("Peak sampled stack: " + " -> ".join(names.name(fid) for fid in peak_ids))
    if profile.live:
        t, kb, ph = max(profile.live, key=lambda row: row[1])
        out.append("Largest post-collection live memory %.1f MiB at %.3f s (%s)" % (kb / 1024, t, ph))
    out.append("Probe/window diagnostics: " + profile.memory_summary)
    out.append("Unexpected collector restarts: %d (affected intervals omitted)" % len(profile.gc_warnings))
    out.extend("  " + probe for probe in profile.probes)
    out.append("")
    alloc = [(sample, d) for sample, d in measured if d["alloc"] is not None and d["alloc"] >= 0]
    negative = [d["alloc"] for _, d in measured if d["alloc"] is not None and d["alloc"] < 0]
    total_kb = sum(d["alloc"] for _, d in alloc)
    out.append("Measured allocation windows: %.1f MiB across %d intervals (%.1f%% coverage); %d negative intervals, %.1f MiB" %
               (total_kb / 1024, len(alloc), percent(len(alloc), len(measured)), len(negative), sum(negative) / 1024))
    out.append("Positive net growth %.1f MiB; shrink %.1f MiB; combined net change %.1f MiB. These are not exact gross allocations." %
               (total_kb / 1024, -sum(negative) / 1024, (total_kb + sum(negative)) / 1024))
    by_self, by_incl, by_line, by_phase = (collections.Counter() for _ in range(4))
    phase_samples = collections.Counter(sample[2] for sample, _ in measured)
    window_samples = collections.Counter(sample[2] for sample, _ in alloc)
    for (sid, _, ph), d in alloc:
        kb = d["alloc"]
        by_phase[ph] += kb
        ids, line = profile.parsed.get(sid, ([], "?"))
        if not ids:
            continue
        by_self[ids[-1]] += kb
        by_line[(ids[-1], line)] += kb
        for fid in set(ids):
            by_incl[fid] += kb
    out.append("Allocation window coverage by phase: intervals, coverage, MiB per billion measured instructions")
    for ph, intervals in window_samples.items():
        out.append("  %8d %5.1f%% %10.1f MiB/G instructions  %s" %
                   (intervals, percent(intervals, phase_samples[ph]), by_phase[ph] / 1024 / (intervals * profile.interval / 1e9), ph))
    out.append("")
    for title, counter, label in (("Sampled allocation by phase", by_phase, str),
                                   ("Sampled allocation by self function", by_self, names.name),
                                   ("Sampled allocation by inclusive function", by_incl, names.name),
                                   ("Sampled allocation by source line", by_line, lambda x: line_label(names, x))):
        out.append(title)
        for item, kb in counter.most_common(top):
            out.append("  %9.1f MiB %5.1f%%  %s" % (kb / 1024, percent(kb, total_kb), label(item)))
        out.append("")
    out.append("Live-memory timeline after full collections: seconds, MiB, phase")
    out.extend("  %9.3f %9.1f  %s" % (t, kb / 1024, ph) for t, kb, ph in profile.live)
    out.append("")
    return out


def report(profile, names, top, tree_min):
    out = []
    total = profile.total
    count = len(profile.samples)
    if count == 0:
        return "No PRPROF samples in this log (was the profiler mod loaded with --instrument-mod and --enable-unsafe-lua-debug-api?)\n"
    out.extend(instruction_report(profile, names, top))
    out.extend(memory_report(profile, names, top))
    out.append("Secondary wall-time diagnostics")
    longest = max(seconds for _, seconds, _ in profile.samples)
    out.append("Sampled %.1f s of Lua in %d samples (every %s instructions; %.2f ms per sample on average, longest %.0f ms)" % (total, count, profile.interval, 1000 * total / count, 1000 * longest))
    out.append("Times are wall time, including C functions and garbage collection around the sampled Lua, and the profiler's own overhead")
    out.append("")

    out.append("Phases (wall time from the log, including time outside Lua)")
    load_total = sum(profile.phase_seconds.values())
    for phase, seconds in profile.phase_seconds.items():
        out.append("  %7.2f s %5.1f%%  %s" % (seconds, percent(seconds, load_total), phase))
    out.append("")

    self_time = collections.Counter()
    inclusive = collections.Counter()
    line_time = collections.Counter()
    for stack_id, seconds, _ in profile.samples:
        ids, line = profile.parsed.get(stack_id, ([], "?"))
        if len(ids) == 0:
            continue
        self_time[ids[-1]] += seconds
        line_time[(ids[-1], line)] += seconds
        for function_id in set(ids):
            inclusive[function_id] += seconds

    def table(title, counter, label):
        out.append(title)
        for item, seconds in counter.most_common(top):
            out.append("  %7.2f s %5.1f%%  %s" % (seconds, percent(seconds, total), label(item)))
        out.append("")

    table("Self time: the function that was running", self_time, names.name)
    table("Inclusive time: the function was running or on the stack", inclusive, names.name)

    def line_label(item):
        function_id, line = item
        path, _, short = names.location(function_id)
        text = ""
        lines = names.lines(path) if path is not None else None
        if lines is not None and line.isdigit() and 0 < int(line) <= len(lines):
            text = "  " + lines[int(line) - 1].strip()[:90]
        return short.split(":")[0] + ":" + line + text

    table("Lines: the line that was running", line_time, line_label)

    # Call tree: inclusive time along each call path, outermost first; direct recursion is folded into one node
    root = {"seconds": 0.0, "children": {}}
    for stack_id, seconds, _ in profile.samples:
        ids, _ = profile.parsed.get(stack_id, ([], "?"))
        node = root
        node["seconds"] += seconds
        previous = None
        for function_id in ids:
            if function_id == previous:
                continue
            previous = function_id
            children = node["children"]
            if function_id not in children:
                children[function_id] = {"seconds": 0.0, "children": {}}
            node = children[function_id]
            node["seconds"] += seconds
    out.append("Call tree (inclusive time, paths with at least %g%% of the sampled time)" % tree_min)

    def walk(node, depth):
        for function_id, child in sorted(node["children"].items(), key=lambda item: -item[1]["seconds"]):
            if percent(child["seconds"], total) < tree_min:
                continue
            out.append("  %7.2f s %5.1f%%  %s%s" % (child["seconds"], percent(child["seconds"], total), "  " * depth, names.name(function_id)))
            walk(child, depth + 1)

    walk(root, 0)
    out.append("")
    return "\n".join(out) + "\n"


def write_report(log_path, out_path, source=REPO, top=40, tree_min=1.0):
    profile = Profile(log_path)
    text = report(profile, Names(profile.functions, source), top, tree_min)
    with open(out_path, "w") as f:
        f.write(text)
    counters = instruction_counters(profile)
    names = Names(profile.functions, source)
    with open(os.path.splitext(out_path)[0] + ".json", "w") as f:
        json.dump({"interval": profile.interval, "samples": len(profile.samples), "complete": profile.complete,
                   "attempts": profile.attempts,
                   "self": [(names.name(fid), n) for fid, n in counters["self"].most_common()],
                   "inclusive": [(names.name(fid), n) for fid, n in counters["inclusive"].most_common()],
                   "phases": list(counters["phase"].items())}, f, indent=2)
    if any(d["kb"] is not None for d in profile.details):
        with open(os.path.splitext(out_path)[0] + "-memory.csv", "w") as f:
            writer = csv.writer(f)
            writer.writerow(["seconds", "lua_kb", "sampled_allocation_kb", "stack_id", "pc", "phase"])
            for (sid, _, ph), d in zip(profile.samples, profile.details):
                writer.writerow([d["time"], d["kb"], d["alloc"], sid, d["pc"], ph])
    return text


def main(argv):
    parser = argparse.ArgumentParser(description="Where a profiled load's data stage spent its time (see the comment at the top of this file)")
    parser.add_argument("log", help="a run's create.log from dev/run-tests.py --profile")
    parser.add_argument("--source", default=REPO, help="the mod folder the run used, for function names")
    parser.add_argument("--top", type=int, default=40, help="rows in each table")
    parser.add_argument("--tree-min", type=float, default=1.0, help="leave call paths under this percent of the time out of the tree")
    args = parser.parse_args(argv)
    profile = Profile(args.log)
    sys.stdout.write(report(profile, Names(profile.functions, args.source), args.top, args.tree_min))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
