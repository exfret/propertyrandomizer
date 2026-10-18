#!/usr/bin/env python3
"""Snapshot the working tree and run a read-only two-copy transport footprint probe.

Uses dev/run-tests.py and its Factorio process limiter. No production file changes.
The source snapshot and test logs are retained at the printed locations.
"""
import importlib.util
import pathlib
import sys
import tempfile
root = pathlib.Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('transport_run_tests', root / 'dev/run-tests.py')
runner = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = runner
spec.loader.exec_module(runner)
folder = pathlib.Path(tempfile.mkdtemp(prefix='transport-prototype-'))
snapshot = folder / 'source'
runner.snapshot(str(snapshot), None, False, None)
p = snapshot / 'data-final-fixes.lua'
p.write_text('local transport_probe = require("dev/experiments/transport-probe")\ntransport_probe.install()\n' + p.read_text())
configs = folder / 'configs.txt'
configs.write_text(pathlib.Path(runner.CONFIGS).read_text() + '\nconfig transport-probe unified seeds=1 unified-preview=true dev-unified=false dupes=true dupe-count=2\n')
runner.CONFIGS = str(configs)
sys.argv = ['dev/run-tests.py', 'unified', '--modset', 'sa', '--only', 'transport-probe', '--jobs', '1', '--dir', str(snapshot)]
print('Isolated source:', snapshot, flush=True)
sys.exit(runner.main(sys.argv[1:]))
