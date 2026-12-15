"""Measure native assembly queries on disposable examples, with deterministic result fingerprints."""

from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import sys
from tempfile import TemporaryDirectory
from time import perf_counter

from maccad_mcp import Client


def benchmark(client, source, scratch):
    target = shutil.copytree(source, scratch / source.name)
    model = client.call("open_document", path=str(target), compact=True)
    previous = {}

    def measure(label, tool, **options):
        start = perf_counter()
        result = client.call(tool, document=model["id"], revision=model["revision"], **options)
        elapsed = perf_counter() - start
        payload = json.dumps(result, sort_keys=True, separators=(",", ":"), allow_nan=False)
        digest = sha256(payload.encode()).hexdigest()
        if previous.setdefault((tool, label), digest) != digest:
            raise RuntimeError(f"{source.name} returned inconsistent results for {label}")
        print(source.name[:3], label, f"{elapsed:.5f}", digest[:16], flush=True)

    try:
        for fraction in (0.271, 0.44, 0.64, 0.271):
            measure(f"pose{fraction}", "check_assembly", motorFraction=fraction)
        for _ in range(2):
            measure("bounds", "drive_envelope", includeMembers=True)
    finally:
        client.call("close_document", document=model["id"])


if __name__ == "__main__":
    examples = Path(__file__).resolve().parents[1] / "Examples"
    with TemporaryDirectory(dir=os.environ["TMPDIR"]) as directory:
        scratch = Path(directory)
        with (scratch / "app.log").open("wb") as log, Client(sys.argv[1], log, timeout=240) as client:
            client.initialize("MacCad assembly benchmark")
            for number in ("238", "229", "218", "204", "240"):
                source, = examples.glob(number + " *.maccad")
                benchmark(client, source, scratch)
