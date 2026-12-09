import fcntl
import os
from pathlib import Path
import runpy
import select
import signal
import subprocess
import sys
import tempfile
import time
import unittest


REPO = Path(__file__).resolve().parents[1]
SCRIPT = REPO / "Scripts/with-maccad-scratch.py"
runner = runpy.run_path(str(SCRIPT))


class MacCadScratchTests(unittest.TestCase):
    def setUp(self):
        build = REPO / ".build"
        build.mkdir(exist_ok=True)
        temp = tempfile.TemporaryDirectory(dir=build)
        self.addCleanup(temp.cleanup)
        self.build = Path(temp.name)
        self.root = self.build / "test-scratch"

    def test_removes_scratch_after_success_and_failure(self):
        child = """
import os, pathlib, sys
scratch = os.environ['MACCAD_TEST_SCRATCH']
assert scratch == os.environ['TMPDIR'] == os.environ['TEST_RUNNER_TMPDIR']
assert scratch == os.environ['TEST_RUNNER_MACCAD_TEST_SCRATCH']
assert pathlib.Path(scratch).parent == pathlib.Path(sys.argv[1])
(pathlib.Path(scratch) / 'test.step').write_text('test fixture')
sys.exit(int(sys.argv[2]))
"""
        for status in (0, 7):
            with self.subTest(status=status):
                command = [sys.executable, "-c", child, str(self.root), str(status)]
                self.assertEqual(runner["with_scratch"](self.build, command), status)
                self.assertEqual(list(self.root.iterdir()), [])

    def test_reaps_only_old_unlocked_managed_runs(self):
        def scratch(name, age=None):
            run = self.root / name
            run.mkdir(parents=True)
            if age is not None:
                marker = run / runner["LEASE"]
                marker.touch()
                modified = time.time() - age
                os.utime(marker, (modified, modified))
            return run

        stale_age = runner["STALE_AGE"] + 60
        stale = scratch("run-stale", stale_age)
        active = scratch("run-active", stale_age)
        recent = scratch("run-recent", 0)
        unmanaged = scratch("run-unmanaged")
        linked = self.root / "run-link"
        linked.symlink_to(active, target_is_directory=True)
        with (active / runner["LEASE"]).open("rb") as lease:
            fcntl.flock(lease, fcntl.LOCK_EX)
            runner["prune_abandoned"](self.root)
        self.assertFalse(stale.exists())
        self.assertEqual(set(self.root.iterdir()), {active, recent, unmanaged, linked})

    def test_hosted_run_keeps_scratch_until_its_pipe_closes(self):
        launch = "import pathlib, runpy, sys; raise SystemExit(runpy.run_path(sys.argv[1])['hold_scratch'](pathlib.Path(sys.argv[2])))"
        with subprocess.Popen([sys.executable, "-c", launch, str(SCRIPT), str(self.build)],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as supervisor:
            try:
                readable, _, _ = select.select([supervisor.stdout], [], [], 5)
                self.assertTrue(readable, "scratch directory was not reported")
                scratch = Path(os.fsdecode(os.read(supervisor.stdout.fileno(), 4096)))
                self.assertEqual(scratch.parent, self.root)
                (scratch / "interrupted-test.maccad").mkdir()
                self.assertIsNone(supervisor.poll())
                supervisor.stdin.close()
                self.assertEqual(supervisor.wait(timeout=5), 0)
            finally:
                if supervisor.poll() is None:
                    supervisor.kill()
        self.assertEqual(list(self.root.iterdir()), [])

    def test_termination_reaches_child_and_cleans_scratch(self):
        ready = self.build / "ready"
        launch = "import pathlib, runpy, sys; raise SystemExit(runpy.run_path(sys.argv[1])['with_scratch'](pathlib.Path(sys.argv[2]), sys.argv[3:]))"
        child = "import pathlib, sys, time; pathlib.Path(sys.argv[1]).touch(); time.sleep(10)"
        with subprocess.Popen([sys.executable, "-c", launch, str(SCRIPT), str(self.build),
                               sys.executable, "-c", child, str(ready)]) as supervisor:
            try:
                deadline = time.monotonic() + 5
                while not ready.exists() and supervisor.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertTrue(ready.exists(), "child did not start")
                supervisor.send_signal(signal.SIGTERM)
                self.assertEqual(supervisor.wait(timeout=5), 143)
            finally:
                if supervisor.poll() is None:
                    supervisor.kill()
        self.assertEqual(list(self.root.iterdir()), [])
