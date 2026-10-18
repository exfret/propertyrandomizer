#!/usr/bin/env python3
"""Run connector experiments in an isolated two-dupe matching snapshot.

The intentional stop is not a game-validation pass. No production graph edits.
"""
import argparse
import importlib.util
import pathlib
import sys
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--source', type=pathlib.Path, required=True, help='frozen source to investigate')
args = parser.parse_args()
root = pathlib.Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('connector_audit_run_tests', root / 'dev/run-tests.py')
runner = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = runner
spec.loader.exec_module(runner)
folder = pathlib.Path(tempfile.mkdtemp(prefix='connector-audit-'))
runner.CACHE_DIR = str(folder / 'test-runs')
snapshot = folder / 'source'
runner.snapshot(str(snapshot), None, False, str(args.source))
runner.HELPER_MOD = str(snapshot / 'dev/test-helper-mod')
(snapshot / 'dev/experiments/connector-audit.lua').write_text((root / 'dev/experiments/connector-audit.lua').read_text())
entry = snapshot / 'data-final-fixes.lua'
source = entry.read_text()
if source.startswith('local node_probe = require("dev/experiments/node-footprint-probe")\n'):
    source = '\n'.join(source.split('\n')[2:])
entry.write_text('local connector_audit = require("dev/experiments/connector-audit")\nconnector_audit.install()\n' + source)
configs = folder / 'configs.txt'
configs.write_text(pathlib.Path(runner.CONFIGS).read_text() + '\nconfig connector-audit unified seeds=1 dupes=true dupe-count=2 unified-preview=true dev-unified=true\n')
runner.CONFIGS = str(configs)
print('Isolated source:', snapshot, flush=True)
sys.exit(runner.main(['unified', '--modset', 'sa', '--only', 'connector-audit', '--jobs', '1', '--dir', str(snapshot)]))
