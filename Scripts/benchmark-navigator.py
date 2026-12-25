"""Time changing and repeated navigator searches on disposable assemblies, headlessly."""
import argparse
from pathlib import Path
from statistics import median
from time import perf_counter

from maccad_mcp import DEFAULT_APP, DocSession, canonical_sha256, find_example, temp_client

QUERIES = (
    "s", "st", "ste", "stee", "steel", "steel v", "steel vis", "steel visible",
    "brass", "plate", "ball", "blue", "hidden", "aluminum", "steel hidden",
    "titanium", "drive", "m3", "screw", "cam", "assembl", "falseword", "0000",
)


def measure(doc):
    original = doc.call("navigator", action="search")
    results = {}

    def search(text):
        start = perf_counter()
        reply = doc.call("navigator", action="search", query=text)
        elapsed = (perf_counter() - start) * 1000
        if results.setdefault(text, reply) != reply:
            raise RuntimeError(f"Search changed for {text!r} on the same model")
        return elapsed

    passes = [[search(text) for text in QUERIES] for _ in range(3)]
    times = [median(samples) for samples in zip(*passes)]
    query = "steel visible"
    search(query)
    repeated = median(search(query) for _ in range(11))
    isolated = doc.edit("navigator", action="isolate", query=query)
    if set(isolated["visibleBodyIDs"]) != set(results[query]["isolatableBodyIDs"]):
        raise RuntimeError("Isolation did not show exactly the eligible bodies")
    if doc.call("navigator", action="restore") != original:
        raise RuntimeError("Restore changed the original navigator results")
    print(f"Changing queries {median(times):.2f} ms, repeated {repeated:.2f} ms, "
          f"matches {len(results[query]['bodyIDs'])}, results {canonical_sha256(results)[:16]}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", nargs="?", type=Path, default=DEFAULT_APP)
    args = parser.parse_args()
    with temp_client(args.app, "--mcp-mode", "headless", name="Navigator benchmark",
                     isolate_home=True) as (client, folder):
        for number in ("294", "339", "357"):
            source = find_example(number)
            with DocSession.open_copy(client, source, folder) as session:
                print(source.stem, flush=True)
                measure(session)
