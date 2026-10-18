#!/usr/bin/env python3
"""Proof capture must preserve the sort and produce a causal proof at every rank."""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location("rebuild_proof_sort", ROOT / "dev/experiments/rebuild-proof-sort.py")
PATCHER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PATCHER)

WRAPPER = '''
package.loaded["src/lib/sort/context-sort"] = top
local original_sort = top.sort
top.sort = function(graph, state, new_conn, extra)
    if state ~= nil then
        return original_sort(graph, state, new_conn, extra)
    end
    local options = {}
    for name, value in pairs(extra or {}) do
        options[name] = value
    end
    options.capture_proofs = true
    local result = original_sort(graph, state, new_conn, options)
    assert(result.proof_preinds ~= nil, "missing proof arrays")
    for rank in top.each_rank(result) do
        local proof = result.proof_preinds[rank]
        assert(proof ~= nil, "missing proof for rank " .. rank)
        for _, pre in pairs(proof) do
            assert(pre < rank, "proof must precede dependent rank")
            assert(result.pebble_keys[pre] ~= nil, "proof predecessor does not exist")
        end
    end
    for node_key, contexts in pairs(result.node_to_context_inds) do
        for context, rank in pairs(contexts) do
            assert(result.proof_preinds[rank] ~= nil, "implied context missing proof")
        end
    end
    return result
end
'''


class ProofSortTests(unittest.TestCase):
    def test_patch_fails_closed_if_sort_changes(self):
        with self.assertRaises(ValueError):
            PATCHER.instrument_source("return {}")

    def test_existing_context_semantics_with_causal_proofs(self):
        lua = shutil.which("lua")
        if lua is None:
            self.skipTest("Lua interpreter unavailable")
        source = (ROOT / "src/lib/sort/context-sort.lua").read_text()
        patched = PATCHER.instrument_source(source)
        with tempfile.TemporaryDirectory(prefix="rebuild-proof-sort-") as tmp:
            patch_file = Path(tmp) / "context-sort.lua"
            patch_file.write_text(patched)
            for name in ["test-implied-ability-contexts.lua", "test-home-contexts.lua", "test-research-home-contexts.lua"]:
                with self.subTest(suite=name):
                    suite = (ROOT / "tests/unit/lib/sort" / name).read_text()
                    anchor = 'local top = require("src/lib/sort/context-sort")'
                    self.assertEqual(1, suite.count(anchor))
                    suite = suite.replace(anchor, 'local top = dofile("' + str(patch_file) + '")\n' + WRAPPER, 1)
                    suite_file = Path(tmp) / name
                    suite_file.write_text(suite)
                    result = subprocess.run([lua, str(suite_file)], cwd=ROOT, capture_output=True, text=True, timeout=120)
                    self.assertEqual(0, result.returncode, result.stdout + result.stderr)
        self.assertEqual(source, (ROOT / "src/lib/sort/context-sort.lua").read_text(), "live sorter changed")


if __name__ == "__main__":
    unittest.main()
