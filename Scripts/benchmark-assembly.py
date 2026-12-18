"""Measure native assembly queries on disposable examples, with deterministic result fingerprints."""

import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from time import perf_counter

from maccad_mcp import Client, DocSession, EXAMPLES, canonical_sha256


def benchmark(client, source, scratch):
    previous = {}
    with DocSession.open_copy(client, source, scratch) as s:
        def measure(label, tool, **options):
            start = perf_counter()
            result = s.edit(tool, **options)
            elapsed = perf_counter() - start
            digest = canonical_sha256(result)
            if previous.setdefault((tool, label), digest) != digest:
                raise RuntimeError(f"{source.name} returned inconsistent results for {label}")
            print(source.name[:3], label, f"{elapsed:.5f}", digest[:16], flush=True)

        for fraction in (0.271, 0.44, 0.64, 0.271):
            measure(f"pose{fraction}", "check_assembly", motorFraction=fraction)
        for _ in range(2):
            measure("bounds", "drive_envelope", includeMembers=True)


if __name__ == "__main__":
    with TemporaryDirectory(dir=os.environ["TMPDIR"]) as directory:
        scratch = Path(directory)
        with (scratch / "app.log").open("wb") as log, Client(sys.argv[1], log, timeout=240) as client:
            client.initialize("MacCad assembly benchmark")
            for number in ("238", "229", "218", "204", "240"):
                source, = EXAMPLES.glob(number + " *.maccad")
                benchmark(client, source, scratch)
