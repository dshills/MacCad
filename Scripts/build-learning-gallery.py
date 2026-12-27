"""Bundle the editable models and offline subset of Examples/catalog.json."""
import hashlib
import json
from pathlib import Path
import shutil
import sys
import tempfile
import zlib

from example_catalog import EXAMPLES, model_details, read_catalog, validate_models

CACHE = EXAMPLES.parent / ".build" / "LearningGallery"


def cached_model(model, version):
    # Cache by content, independent of path, branch, timestamps and build folder.
    data = (model / "manifest.json").read_bytes()
    key = hashlib.sha256(version + data).hexdigest()
    packed, info = CACHE / (key + ".deflate"), CACHE / (key + ".json")
    if not (packed.exists() and info.exists()):
        details = model_details(data)
        with tempfile.TemporaryDirectory(dir=CACHE) as scratch:
            temp = Path(scratch) / "model"
            # Apple's NSData .zlib expects raw DEFLATE without zlib framing.
            encoder = zlib.compressobj(level=6, wbits=-15)
            temp.write_bytes(encoder.compress(data) + encoder.flush())
            temp.replace(packed)
            temp.write_text(json.dumps(details))
            temp.replace(info)
    return json.loads(info.read_bytes()), packed


def write_json(path, value):
    data = json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()
    if not path.exists() or path.read_bytes() != data:
        path.write_bytes(data)


def build(output):
    if output.name != "LearningGallery" or output.resolve() == CACHE.resolve():
        raise ValueError("Expected a LearningGallery folder separate from the build cache")
    CACHE.mkdir(parents=True, exist_ok=True)
    output.mkdir(parents=True, exist_ok=True)
    catalog = read_catalog()
    rows = catalog.pop("examples")
    version = hashlib.sha256(Path(__file__).with_name("example_catalog.py").read_bytes()).digest()
    models = [EXAMPLES / row["fileName"] for row in rows]
    resources = [cached_model(model, version) for model in models]
    validate_models(rows, {row["id"]: details for row, (details, _) in zip(rows, resources)})
    for model, row, (_, packed) in zip(models, rows, resources):
        preview = EXAMPLES / row["thumbnail"]
        key = str(row["id"])
        target = output / (key + ".jpg")
        if not target.exists() or target.read_bytes() != preview.read_bytes():
            shutil.copyfile(preview, target)
        # Include the complete native package, including STEP and linked BRep payloads.
        package = output / key
        (package / "manifest.json").unlink(missing_ok=True)  # migrate incremental builds
        for source in [packed, *(model / "geometry").glob("*.brep")]:
            destination = package / ("manifest.deflate" if source == packed else source.relative_to(model))
            if not destination.exists() or destination.read_bytes() != source.read_bytes():
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, destination)
        for previous in (package / "geometry").glob("*.brep"):
            if not (model / "geometry" / previous.name).is_file():
                previous.unlink()
    fields = ("id", "title", "fileName", "difficulty", "tags", "exercise", "bodyCount",
              "featureCount", "linkedIDs", "collection")
    index = [{k: row[k] for k in fields} for row in rows]
    for item, row in zip(index, rows):
        # Bundle explicit exercise inputs only. Movies and large reference sets
        # stay in the online gallery.
        folder = output / str(row["id"]) / "Resources"
        names = []
        for name in row.get("projectFiles", []):
            src = EXAMPLES / name
            if name not in row["media"] or src.suffix not in {".pdf", ".elab"} or src.name in names:
                raise ValueError(f"Invalid gallery exercise file {name}")
            folder.mkdir(exist_ok=True)
            dest = folder / src.name
            if not dest.exists() or dest.read_bytes() != src.read_bytes():
                shutil.copyfile(src, dest)
            names.append(src.name)
        for old in folder.glob("*"):
            if old.is_file() and old.name not in names:
                old.unlink()
        if names:
            item["projectFiles"] = names
        if row.get("keywords"):
            item["keywords"] = row["keywords"]
    write_json(output / "index.json", index)
    write_json(output / "collections.json", catalog)
    print(f"Bundled {len(rows)} examples in {output}")


if __name__ == "__main__":
    build(Path(sys.argv[1]))
