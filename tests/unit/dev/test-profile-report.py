#!/usr/bin/env python3
"""Regression cases for sampling formats, interrupted loads, and saved-setting replay."""
import importlib.util
from pathlib import Path
from types import SimpleNamespace
import tempfile
import unittest


def module(name, file):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).resolve().parents[3] / "dev" / file)
    loaded = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(loaded)
    return loaded


report = module("profile_report_test", "profile-report.py")
runner = module("profile_runner_test", "run-tests.py")


class ProfileTests(unittest.TestCase):
    def parse(self, samples, stop=True):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "create.log"
            path.write_text("0.000 PRPROF start interval=100000\n"
                            "0.001 PRPROFFN 1=@__propertyrandomizer__/fixture.lua:1\t2=@__propertyrandomizer__/fixture.lua:20\n"
                            "0.001 PRPROFST 1=1,2,1;4\n" + samples +
                            ("3.000 PRPROF stop samples=2\n100.000 later control output\n" if stop else ""))
            return report.Profile(path)

    def test_legacy_format_and_recursive_inclusive_count(self):
        profile = self.parse("1.000 PRPROF 1\n2.000 PRPROF 1\n")
        self.assertEqual(len(profile.samples), 2)
        self.assertEqual(report.instruction_counters(profile)["inclusive"][1], 2)
        self.assertEqual(profile.end, 3)
        self.assertEqual(sum(profile.phase_seconds.values()), 3)

    def test_pc_samples_rank_work_independently_of_elapsed_time(self):
        profile = self.parse("0.010 PRPROF 1 pc=8\n2.900 PRPROF 1 pc=9\n")
        counts = report.instruction_counters(profile)
        self.assertEqual(counts["pc"][(1, "4", "8")], 1)
        self.assertEqual(counts["pc"][(1, "4", "9")], 1)

    def test_memory_format_and_negative_intervals(self):
        profile = self.parse("1.000 PRPROF 1 pc=8 kb=2048.5\n1.001 PRPROFALLOC kb=128.5\n"
                             "2.000 PRPROF 1 pc=9 kb=1024\n2.001 PRPROFALLOC kb=-1024\n"
                             "2.100 PRPROFGC live=512.25\n")
        self.assertEqual(profile.details[0]["alloc"], 128.5)
        self.assertEqual(profile.live[0][1], 512.25)
        text = "\n".join(report.memory_report(profile, report.Names(profile.functions, str(Path.cwd())), 5))
        self.assertIn("1 negative intervals", text)
        self.assertIn("across 1 intervals", text)

    def test_old_memory_format(self):
        profile = self.parse("1.000 PRPROF 1 12345\n2.000 PRPROF 1 23456\n")
        self.assertEqual(profile.details[0]["kb"], 12345)

    def test_interrupted_load_keeps_incremental_symbols(self):
        profile = self.parse("1.000 PRPROF 1 pc=8\n", stop=False)
        self.assertFalse(profile.complete)
        self.assertEqual(profile.parsed[1], ([1, 2, 1], "4"))
        text = report.report(profile, report.Names(profile.functions, str(Path.cwd())), 5, 1)
        self.assertIn("INCOMPLETE", text)

    def test_saved_settings_bypass_test_pins(self):
        settings = {name: runner.Setting([runner.PREFIX + name, kind, default, "false", "", "", ""])
                    for name, kind, default in (("seed", "int-setting", "100"), ("dupes", "bool-setting", "false"))}
        test_file = SimpleNamespace(skip=set(), old_logic=[], pins=[("dupes", "false", {"settings"})])
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "mod-settings.dat"
            runner.mod_settings.build(path, (2, 1, 20), [(runner.PREFIX + "seed", runner.mod_settings.SIGNED, 0),
                                                      (runner.PREFIX + "dupes", runner.mod_settings.BOOL, True)])
            plan = runner.Plan(settings, test_file, 0, path)
        self.assertEqual(len(plan.configs), 1)
        self.assertTrue(plan.configs[0].settings["dupes"])
        self.assertEqual(plan.configs[0].seed, 0)


if __name__ == "__main__":
    unittest.main()
