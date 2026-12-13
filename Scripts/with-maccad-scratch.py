#!/usr/bin/env python3
"""Run a MacCad test or probe with disposable, project-local scratch space."""

import argparse
from contextlib import contextmanager, ExitStack
import fcntl
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time


STALE_AGE = 24 * 60 * 60
LEASE = ".maccad-scratch-lock"


def prune_abandoned(root):
    cutoff = time.time() - STALE_AGE
    for run in root.glob("run-*"):
        try:
            info = run.lstat()
            if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid():
                continue
            with os.fdopen(os.open(run / LEASE, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as lease:
                marker = os.fstat(lease.fileno())
                if not stat.S_ISREG(marker.st_mode) or marker.st_uid != os.getuid() or marker.st_mtime > cutoff:
                    continue
                fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
                if run.lstat() == info:
                    shutil.rmtree(run)
        except (FileNotFoundError, BlockingIOError, NotADirectoryError):
            continue
        except OSError as error:
            print(f"Could not check MacCad scratch directory {run}: {error}", file=sys.stderr)


def run_command(command, environment, lease):
    child = None
    pending_signal = None

    def forward(signum, _frame):
        nonlocal pending_signal
        if child is None:
            pending_signal = signum
            return
        try:
            os.killpg(child.pid, signum)
        except ProcessLookupError:
            pass

    signals = (signal.SIGINT, signal.SIGTERM)
    previous_handlers = {signum: signal.signal(signum, forward) for signum in signals}
    try:
        with subprocess.Popen(command, env=environment, start_new_session=True, pass_fds=(lease,)) as child:
            if pending_signal is not None:
                forward(pending_signal, None)
            status = child.wait()
            return status if status >= 0 else 128 - status
    finally:
        for signum, handler in previous_handlers.items():
            signal.signal(signum, handler)


@contextmanager
def scratch_directory(build):
    root = build / "test-scratch"
    if root.resolve() != root:
        raise OSError(f"MacCad scratch must be inside the project's .build directory: {root}")
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    prune_abandoned(root)

    with ExitStack() as cleanup, tempfile.TemporaryDirectory(prefix="run-", dir=root) as scratch:
        # Keep the lease held while TemporaryDirectory removes the run.
        lease = cleanup.enter_context((Path(scratch) / LEASE).open("xb"))
        fcntl.flock(lease, fcntl.LOCK_EX)
        yield scratch, lease.fileno()


def with_scratch(build, command):
    with scratch_directory(build) as (scratch, lease):
        environment = dict(os.environ, TMPDIR=scratch, TEST_RUNNER_TMPDIR=scratch,
                           MACCAD_TEST_SCRATCH=scratch, TEST_RUNNER_MACCAD_TEST_SCRATCH=scratch)
        # xcodebuild forwards TEST_RUNNER_* to the hosted test process.
        if environment.get("MACCAD_BACKGROUND_TESTS") == "1":
            environment["TEST_RUNNER_MACCAD_BACKGROUND_TESTS"] = "1"
        return run_command(command, environment, lease)


def hold_scratch(build):
    with scratch_directory(build) as (scratch, _):
        # Send the complete path, then keep the lease until the test host closes stdin.
        sys.stdout.buffer.write(os.fsencode(scratch))
        sys.stdout.flush()
        os.close(sys.stdout.fileno())
        sys.stdin.buffer.read()
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hold-open", action="store_true", help="keep a scratch directory until stdin closes")
    parser.add_argument("command", nargs=argparse.REMAINDER, help="command and its arguments")
    args = parser.parse_args()
    if args.hold_open == bool(args.command):
        parser.error("provide a command or use --hold-open")
    try:
        build = Path(__file__).resolve().parents[1] / ".build"
        return hold_scratch(build) if args.hold_open else with_scratch(build, args.command)
    except OSError as error:
        parser.exit(1, f"MacCad scratch runner: {error}\n")


if __name__ == "__main__":
    raise SystemExit(main())
