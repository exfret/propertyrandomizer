#!/usr/bin/env python3
"""Paired cost-window experiments, using dev/run-tests.py in frozen source copies.

Only the cheap-identity/expensive-position log window changes. Probe code logs
realized assignments, original and first-pass dependency ranks, and recipe
result amounts. Original ranks are first occurrences of reachable material slots;
final ranks are first occurrences of their travelers. These are ordering proxies,
not estimates of actual player progression time. Generated recycling is excluded
from result-amount metrics. All ordinary runner checks remain enabled.
"""
import argparse
from collections import Counter
import importlib.util
import json
import math
from pathlib import Path
import re
import shutil
import statistics
import sys
import tempfile

REPO = Path(__file__).resolve().parents[2]


def replace_once(path, old, new):
    source = path.read_text()
    if source.count(old) != 1:
        raise RuntimeError(f"Expected exactly one instrumentation anchor in {path}: {old!r}")
    path.write_text(source.replace(old, new))


def instrument(source):
    module = 'local cost_window_probe = require("dev/experiments/test-item-cost-window-probe")\n'
    for name in ("src/randomizations/unified/first-pass.lua", "src/randomizations/unified/handlers/item.lua", "src/pipeline/data-final-fixes.lua"):
        path = source / name
        path.write_text(module + path.read_text())
    replace_once(source / "src/randomizations/unified/first-pass.lua",
                 "    local mechanics_sets_to_nodes = {}",
                 "    cost_window_probe.order(split_graph, init_sort, ordered_sort)\n    local mechanics_sets_to_nodes = {}")
    replace_once(source / "src/randomizations/unified/handlers/item.lua",
                 "                for _, recipe in pairs(data.raw.recipe) do\n",
                 "                cost_window_probe.mapping(position, identity, exact_multiplier)\n"
                 "                local price_reference = to_use_for_trav_cost ~= nil and item_fluid.material_of_node(split_graph, to_use_for_trav_cost) or nil\n"
                 "                if to_use_for_trav_cost == nil and (trav_mechanics_key == nil or trav_mechanics_key == \"\") then price_reference = identity end\n"
                 "                cost_window_probe.price(position, identity, trav_mechanics_key, trav_rank, price_reference, slot_cost, material_to_cost[item_fluid.material_key(identity)], trav_cost, exact_multiplier)\n\n"
                 "                for _, recipe in pairs(data.raw.recipe) do\n")
    # The first quantity loop is for recipe entries; the other is for mining results.
    path = source / "src/randomizations/unified/handlers/item.lua"
    text = path.read_text()
    anchor = '                                            for _, amount_key in pairs({"amount", "amount_min", "amount_max"}) do'
    if text.count(anchor) != 2:
        raise RuntimeError("Expected recipe and mining quantity loops")
    path.write_text(text.replace(anchor,
        '                                            if material_property == "results" then cost_window_probe.scaled_result(recipe.name, ing_or_prod, exact_multiplier) end\n' + anchor, 1))
    replace_once(source / "src/pipeline/data-final-fixes.lua",
                 'log("Applying extra randomizations")',
                 'cost_window_probe.results(data.raw, recycling.looks_generated)\n\nlog("Applying extra randomizations")')
    replace_once(source / "src/pipeline/data-final-fixes.lua",
                 "local final_check_ok = unified_check.run",
                 "cost_window_probe.final_order(new_logic.graph, final_complex_sort_info)\nlocal final_check_ok = unified_check.run")


def parse_run(folder):
    text = (folder / "create.log").read_text()
    attempts = re.split(r"PROFILE unified attempt \d+", text)
    mappings = []
    prices = []
    scales = []
    for line in attempts[-1].splitlines():
        if "COSTWINDOW_MAP\t" in line:
            fields = line.split("COSTWINDOW_MAP\t", 1)[1].split("\t")
            mappings.append(dict(zip(("position", "identity", "original_rank", "position_rank", "original_count", "final_rank", "final_count", "multiplier"),
                                     fields[:2] + [float(x) for x in fields[2:]])))
        if "COSTWINDOW_PRICE\t" in line:
            fields = line.split("COSTWINDOW_PRICE\t", 1)[1].split("\t")
            keys = ("position", "identity", "group", "rank", "reference", "position_cost", "identity_cost", "target_cost", "multiplier")
            prices.append({key: (float(value) if value else None) if index in (3, 5, 6, 7, 8) else value
                           for index, (key, value) in enumerate(zip(keys, fields))})
        if "COSTWINDOW_SCALE\t" in line:
            recipe, position, before, multiplier, raw_after = line.split("COSTWINDOW_SCALE\t", 1)[1].split("\t")
            scales.append({"recipe": recipe, "position": position, "before": float(before), "multiplier": float(multiplier), "raw_after": float(raw_after)})
    results = []
    final_ranks = {}
    for line in text.splitlines():
        if "COSTWINDOW_RESULT\t" in line:
            name, form, result, amount = line.split("COSTWINDOW_RESULT\t", 1)[1].split("\t")
            results.append({"recipe": name, "form": form, "result": result, "amount": float(amount)})
        if "COSTWINDOW_FINALRANK\t" in line:
            identity, rank, count = line.split("COSTWINDOW_FINALRANK\t", 1)[1].split("\t")
            final_ranks[identity] = float(rank) / float(count)
    items = [m for m in mappings if m["identity"].startswith("item: ")]
    comparable = [m for m in items if m["original_rank"] and m["final_rank"]]
    advances = [m["original_rank"] / m["original_count"] - m["final_rank"] / m["final_count"] for m in comparable]
    amounts = sorted(r["amount"] for r in results if r["form"] == "item")
    fluid_amounts = [r["amount"] for r in results if r["form"] == "fluid"]
    verdicts = re.findall(r"UNIFIEDCHECK verdict: (ok|FAILED)", text)
    rounds = re.findall(r"Monotone matching: round \d+ done with (\d+) refinements, (kept the previous matching|kept a new matching)", text)
    metrics = {
        "attempts": len(attempts) - 1,
        "rejected_built_attempts": verdicts.count("FAILED"),
        "final_verdict_ok": bool(re.search(r"MECHCHECK verdict: ok", text)),
        "map_created": "Done." in text,
        "matching_flags": text.count("MATCHINGFLAG"),
        "matching_rounds": len(rounds),
        "failed_matching_rounds": sum(status == "kept the previous matching" for _, status in rounds),
        "matching_refinements": sum(int(count) for count, _ in rounds),
        "material_positions": len(mappings),
        "changed_material_positions": sum(m["position"] != m["identity"] for m in mappings),
        "item_identities": len(items),
        "changed_item_identities": sum(m["position"] != m["identity"] for m in items),
        "rank_comparable_items": len(comparable),
        "late_quartile_to_early_quartile": sum(m["original_rank"] / m["original_count"] >= .75 and m["final_rank"] / m["final_count"] <= .25 for m in comparable),
        "late_quartile_to_first_half": sum(m["original_rank"] / m["original_count"] >= .75 and m["final_rank"] / m["final_count"] <= .5 for m in comparable),
        "advanced_at_least_quarter": sum(x >= .25 for x in advances),
        "mean_absolute_rank_movement": statistics.mean(abs(x) for x in advances) if advances else None,
        "max_item_result": max(amounts, default=0),
        "item_results_gt100": sum(x > 100 for x in amounts),
        "item_results_gt1000": sum(x > 1000 for x in amounts),
        "item_results_at_cap": sum(x >= 65535 for x in amounts),
        "results_measured": len(amounts),
        "max_fluid_result": max(fluid_amounts, default=0),
        "fluid_results_gt1000": sum(x > 1000 for x in fluid_amounts),
        "fluid_results_at_cap": sum(x >= 65535 for x in fluid_amounts),
        "built_late_quartile_to_early_quartile": sum(m["original_rank"] / m["original_count"] >= .75 and final_ranks[m["identity"]] <= .25
                                                     for m in items if m["original_rank"] and m["identity"] in final_ranks) if final_ranks else None,
        "built_rank_comparable_items": sum(m["original_rank"] > 0 and m["identity"] in final_ranks for m in items) if final_ranks else None,
    }
    return {"metrics": metrics, "mappings": mappings, "prices": prices, "scales": scales,
            "largest_results": sorted(results, key=lambda x: -x["amount"])[:20], "log": str(folder / "create.log")}


def summarize(report):
    groups = {}
    universes = {}
    for run in report["runs"]:
        modset = run["name"].split("--", 1)[0]
        groups.setdefault((run["window"], modset), []).append(run)
        universes.setdefault(modset, set()).update(
            row[field] for row in run["mappings"] for field in ("identity", "position")
            if row[field].startswith("item: "))
    summaries = []
    baseline = max(report["windows"])
    for (window, modset), runs in sorted(groups.items()):
        summaries.append(summary := {"window": window, "ratio_limit": math.exp(window), "modset": modset, "runs": len(runs)})
        keys = runs[0]["metrics"].keys()
        summary["mean"] = {key: statistics.mean(run["metrics"][key] for run in runs)
                           for key in keys if all(isinstance(run["metrics"][key], (float, int)) for run in runs)}
        summary["ranges"] = {key: [min(run["metrics"][key] for run in runs), max(run["metrics"][key] for run in runs)]
                             for key in summary["mean"]}
        placements = [{row["identity"]: row["position"] for row in run["mappings"]} for run in runs]
        diversity = []
        for identity in sorted(universes[modset]):
            counts = Counter(placement.get(identity, identity) for placement in placements)
            diversity.append({"identity": identity, "distinct_positions": len(counts),
                              "always_unchanged": counts == Counter({identity: len(runs)}),
                              "entropy_bits": -sum((n / len(runs)) * math.log2(n / len(runs)) for n in counts.values())})
        summary["identity_universe"] = len(diversity)
        summary["mean_distinct_positions"] = statistics.mean(x["distinct_positions"] for x in diversity)
        summary["mean_position_entropy_bits"] = statistics.mean(x["entropy_bits"] for x in diversity)
        summary["never_changed_in_sample"] = sum(x["always_unchanged"] for x in diversity)
        summary["least_diverse_identities"] = sorted(diversity, key=lambda x: (x["distinct_positions"], x["identity"]))[:30]
        controls = {run["name"]: run for run in groups.get((baseline, modset), [])}
        paired = {}
        for key in summary["mean"]:
            deltas = [run["metrics"][key] - controls[run["name"]]["metrics"][key] for run in runs
                      if run["name"] in controls and isinstance(controls[run["name"]]["metrics"][key], (int, float))]
            if deltas:
                paired[key] = {"mean_delta": statistics.mean(deltas), "min_delta": min(deltas), "max_delta": max(deltas),
                               "lower_seeds": sum(x < 0 for x in deltas), "higher_seeds": sum(x > 0 for x in deltas)}
        summary["paired_against_baseline"] = paired
    return summaries


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--windows", default="8,4,2")
    parser.add_argument("--seeds", default="1,2,3,4,5,6,7,8")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--source", type=Path, help="an uninstrumented frozen source; otherwise freeze the working tree")
    parser.add_argument("--preview", action="store_true")
    args = parser.parse_args()
    windows = [float(x) for x in args.windows.split(",")]
    args.output.mkdir(parents=True, exist_ok=True)
    spec = importlib.util.spec_from_file_location("cost_window_run_tests", REPO / "dev/run-tests.py")
    runner = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = runner
    spec.loader.exec_module(runner)
    work = Path(tempfile.mkdtemp(prefix="item-cost-window-"))
    frozen = work / "frozen"
    runner.snapshot(str(frozen), None, False, str(args.source) if args.source else None)
    instrument(frozen)
    config = work / "configs.txt"
    flags = "unified-preview=true dev-unified=false" if args.preview else "dev-unified=true"
    config.write_text(Path(runner.CONFIGS).read_text() + f"\nconfig cost-window-experiment unified seeds={args.seeds} {flags} dupes=false logistic=none production=none military=none misc=none\n")
    runner.CONFIGS = str(config)
    report = {"seeds": args.seeds, "windows": windows, "preview": args.preview, "frozen_source": str(frozen), "runs": [], "runner_exit_codes": {}}
    for window in windows:
        label = f"cheap-log-{window:g}"
        source = work / label
        shutil.copytree(frozen, source)
        replace_once(source / "src/config/constants.lua",
                     "first_pass_max_cost_log_difference_cheap = 8,",
                     f"first_pass_max_cost_log_difference_cheap = {window:g},")
        runner.CACHE_DIR = str(work / (label + "-runs"))
        print(f"WINDOW {window:g}, ratio limit {math.exp(window):.3f}, source {source}", flush=True)
        argv = ["unified", "--dir", str(source), "--modset", "sa", "--only", "cost-window-experiment", "--jobs", "2"]
        if not args.preview:
            argv += ["--modset", "base"]
        report["runner_exit_codes"][label] = runner.main(argv)
        run_root = (Path(runner.CACHE_DIR) / "latest").resolve()
        summary_copy = args.output / label / "summary.txt"
        summary_copy.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(run_root / "summary.txt", summary_copy)
        for folder in sorted((run_root / "runs").iterdir()):
            parsed = parse_run(folder)
            parsed.update(window=window, name=folder.name)
            # Keep small evidence logs independent of runner cache pruning.
            log_copy = args.output / label / folder.name / "create.log"
            log_copy.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(folder / "create.log", log_copy)
            parsed["log"] = str(log_copy)
            report["runs"].append(parsed)
        report["summaries"] = summarize(report)
        (args.output / "results.json").write_text(json.dumps(report, indent=2) + "\n")
        print(f"Saved {len(report['runs'])} observations to {args.output / 'results.json'}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
