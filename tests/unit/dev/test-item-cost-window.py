"""Verify the observational experiment's parser and diversity calculations."""
import importlib.util
from pathlib import Path
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("item_cost_window", REPO / "dev/experiments/test-item-cost-window.py")
experiment = importlib.util.module_from_spec(spec)
spec.loader.exec_module(experiment)


class ProbeTests(unittest.TestCase):
    def test_parser_uses_last_attempt_and_keeps_item_amounts_separate(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)
            (path / "create.log").write_text(
                "PROFILE unified attempt 1\n"
                "COSTWINDOW_MAP\titem: rejected\titem: rejected\t1\t1\t4\t1\t4\t1\n"
                "UNIFIEDCHECK verdict: FAILED\n"
                "PROFILE unified attempt 2\n"
                "COSTWINDOW_MAP\titem: early\titem: late\t4\t1\t4\t1\t4\t5000\n"
                "COSTWINDOW_PRICE\titem: early\titem: late\tprotected\t1\tfluid: reference\t50\t20\t0.01\t5000\n"
                "COSTWINDOW_SCALE\tordinary\titem: early\t1\t5000\t5000\n"
                "COSTWINDOW_RESULT\tordinary\titem\tlate\t5000\n"
                "COSTWINDOW_RESULT\tfluid\tfluid\tfluid\t99999\n"
                "COSTWINDOW_FINALRANK\titem: late\t1\t4\n"
                "MECHCHECK verdict: ok\nDone.\n")
            result = experiment.parse_run(path)
        self.assertEqual(result["metrics"]["attempts"], 2)
        self.assertEqual(result["metrics"]["rejected_built_attempts"], 1)
        self.assertEqual(result["metrics"]["changed_item_identities"], 1)
        self.assertEqual(result["metrics"]["late_quartile_to_early_quartile"], 1)
        self.assertEqual(result["metrics"]["max_item_result"], 5000)
        self.assertEqual(result["metrics"]["results_measured"], 1)
        self.assertEqual(result["metrics"]["built_late_quartile_to_early_quartile"], 1)
        self.assertEqual(result["mappings"][0]["identity"], "item: late")
        self.assertEqual(result["prices"][0]["reference"], "fluid: reference")
        self.assertEqual(result["prices"][0]["target_cost"], 0.01)
        self.assertEqual(result["scales"][0]["raw_after"], 5000)

    def test_diversity_uses_a_common_universe_and_retained_identities(self):
        def run(window, seed, position=None):
            return {"window": window, "name": f"base--experiment@{seed}", "metrics": {"changed": int(position is not None)},
                    "mappings": [] if position is None else [{"position": position, "identity": "item: late"}]}
        report = {"windows": [8, 2], "runs": [run(8, 1, "item: early"), run(8, 2, "item: middle"), run(2, 1), run(2, 2)]}
        summaries = {row["window"]: row for row in experiment.summarize(report)}
        self.assertEqual(summaries[8]["identity_universe"], 3)
        self.assertEqual(summaries[2]["identity_universe"], 3)
        self.assertAlmostEqual(summaries[8]["mean_distinct_positions"], 4 / 3)
        self.assertEqual(summaries[2]["mean_distinct_positions"], 1)
        self.assertEqual(summaries[2]["never_changed_in_sample"], 3)
        self.assertEqual(summaries[2]["paired_against_baseline"]["changed"]["mean_delta"], -1)


if __name__ == "__main__":
    unittest.main()
