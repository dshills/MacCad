"""Read the shared catalog without parsing presentation Markdown."""
import json
from pathlib import Path
import re

EXAMPLES = Path(__file__).resolve().parents[1] / "Examples"
CATALOG = EXAMPLES / "catalog.json"


def read_catalog():
    data = json.loads(CATALOG.read_text(encoding="utf8"))
    if data["version"] != 1:
        raise ValueError("Unsupported example catalog version")
    groups = {c["id"] for c in data["collections"]}
    rows = data["examples"]
    ids = {r["id"] for r in rows}
    featured = data["featured"]
    if (len(groups) != len(data["collections"]) or groups != {r["collection"] for r in rows}
            or not all(re.fullmatch("[a-z0-9-]+", key) for key in groups)):
        raise ValueError("Collections must be unique, nonempty and known")
    if not featured or not set(featured) <= ids or len(set(featured)) != len(featured):
        raise ValueError("Invalid featured model list")
    if [r["id"] for r in rows] != sorted(ids) or not all(type(n) is int and n > 0 for n in ids):
        raise ValueError("Expected unique positive model numbers in increasing order")
    if {r["fileName"] for r in rows} != {p.name for p in EXAMPLES.glob("*.maccad")}:
        raise ValueError("Each package must have a matching Examples/catalog.json entry")
    for row in rows:
        n = row["id"]
        for key in ("tags", "keywords"):
            words = row.get(key, [])
            if not isinstance(words, list) or not all(isinstance(word, str) and word.strip() for word in words):
                raise ValueError(f"Invalid {key} for example {n}: expected an array of nonempty strings")
        if (row["fileName"] != f"{n:02d} {row['title']}.maccad" or not row["exercise"].strip()
                or not row["tags"] or row["difficulty"] not in ("Beginner", "Intermediate", "Advanced")
                or row["thumbnail"] != f"thumbnails/{n}.jpg"
                or row["guide"] != f"collections/{row['collection']}.md#{row['anchor']}"
                or not set(row["linkedIDs"]) <= ids or n in row["linkedIDs"]):
            raise ValueError(f"Invalid catalog entry for example {n}")
        for name in [row["image"], row["thumbnail"], *row["media"]]:
            path = EXAMPLES / name
            if not path.is_file() or EXAMPLES not in path.resolve().parents:
                raise ValueError(f"Missing or invalid asset for {n}: {name}")
    return data


def model_details(raw):
    design = json.loads(raw)
    sources = {key.lower() for key in re.findall(
        rb'"(?:sourceDocumentID|documentID)"\s*:\s*"([^"]+)"', raw)}
    return (design["documentId"].lower(), sorted(key.decode() for key in sources),
            len(design["bodies"]), len(design["features"]))


def validate_models(rows, details):
    owners = {}
    for n, (document, *_) in details.items():
        owners.setdefault(document, []).append(n)
    for row in rows:
        _, links, bodies, features = details[row["id"]]
        linked = []
        for source in links:
            if len(owners.get(source, [])) != 1:
                raise ValueError(f"Missing or ambiguous source {source} for {row['title']}")
            linked.append(owners[source][0])
        if (sorted(linked), bodies, features) != (row["linkedIDs"], row["bodyCount"], row["featureCount"]):
            raise ValueError(f"Update the catalog for {row['title']}: linkedIDs={sorted(linked)}, "
                             f"bodyCount={bodies}, featureCount={features}")
