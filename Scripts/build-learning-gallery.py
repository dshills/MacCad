"""Bundle editable examples, compact thumbnails and lessons from Examples/README.md."""
import concurrent.futures
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
EXAMPLES = ROOT / "Examples"
CACHE = ROOT / ".build" / "LearningGallery"
FEATURES = {
    "sketch": "Sketch", "extrude": "Extrude", "revolve": "Revolve", "hole": "Holes",
    "bodyPattern": "Patterns", "pointPattern": "Patterns", "pathPattern": "Patterns",
    "repeatFeature": "Patterns", "bodyMirror": "Mirror", "bodySplit": "Split",
    "loft": "Loft", "sweep": "Sweep", "sheetMetal": "Sheet metal", "shell": "Shell",
    "leadScrew": "Lead screw", "matchingNut": "Threads", "thread": "Threads",
    "gearRack": "Gears", "spurGear": "Gears", "socketHeadFastener": "Fasteners",
    "helicalCoil": "Coils", "fillet": "Fillet", "boolean": "Boolean", "draft": "Draft",
    "localFace": "Direct modeling", "importSTEP": "STEP",
}
DOCUMENT = {
    "flexibleComponents": "Flexible components", "compoundMotion": "Motion", "motorDrive": "Motion", "mechanism": "Mechanisms", "assemblyJoints": "Joints",
    "components": "Assembly", "dimensionLinks": "Linked dimensions", "suspension": "Suspension",
    "explodedView": "Exploded view", "configurations": "Configurations", "assemblyDrawing": "Drawings",
    "shopDrawings": "Drawings", "designRequirements": "Design checks", "screwDrives": "Motion",
}
TOPICS = {
    "Blueprint": "blueprint", "Section": "section", "Constraints": "constraint",
    "Freeform": "freeform", "Studio": "studio", "Clearance": "clearance",
    "Structural analysis": "structural study", "Simulation": "simulat", "Motion": "motor drive",
    "3D sketch": "3d sketch", "MCP": "mcp", "Shape Study": "shape study", "Reverse engineering": "scan", "CAM": "toolpath", "Drawings": "drawing",
}


def plain(text):
    text = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", text)
    return text.replace("**", "").replace("`", "").strip()


def lessons():
    guide = (EXAMPLES / "README.md").read_text(encoding="utf8")
    for row in re.finditer(r"^\| \[(\d+) [^\n]+\.maccad\).*?src=\"screenshots/([^\"]+)\".*?\| (.*?) \| (.*?) \|$", guide, re.M):
        number, image, level, exercise = row.groups()
        # The table appends links to extra online resources after the exercise.
        exercise = re.sub(r" (?:\[[^\]]+\]\([^)]+\)\.?)(?: · .*)?$", "", exercise)
        if number == "01":
            exercise = ("In Model → Parameters…, change plate_thickness from 8 to 12 mm. "
                        "Preview and apply. The plate grows by 4 mm and the 60 × 40 mm footprint stays the same.")
        elif number == "17":
            exercise = exercise.split("support. ")[-1]
        elif number == "18":
            meridian = guide.split("### Try the Meridian Screw Lift")[1].split("\n#")[0]
            exercise = "\n\n".join(re.findall(r"^\d+\. .+", meridian, re.M))
        yield int(number), (image, level.replace("Very complex", "Advanced"), plain(exercise))

    for section in re.split(r"^##+ ", guide, flags=re.M):
        if not re.match(r"\d+ ", section):
            continue
        number = int(section.split()[0])
        image = re.search(r'(?:!\[.*?\]\(|<img src=")screenshots/([^")]+)', section)[1]
        # Stop at the first complete exercise, leaving extended variations in the guide.
        lines = [plain(line) for line in section.splitlines()[1:] if line and line[0] not in "|[<!"]
        if number == 19:
            lines = [line.split(" Page two of the supplied PDF")[0] for line in lines[1:]]
        elif number == 234:
            lines = lines[1:]  # Publisher compatibility note
        exercise = []
        for line in lines:
            if exercise and sum(map(len, exercise)) > 520 and not re.match(r"^\d+\. ", line):
                break
            exercise.append(line)
        yield number, (image, None, "\n\n".join(exercise))


def metadata(model, lesson, raw):
    number, title = model.stem.split(" ", 1)
    _, level, exercise = lesson
    design = json.loads(raw)
    features, bodies = design["features"], design["bodies"]
    sources = {key.lower() for key in re.findall(r'"(?:sourceDocumentID|documentID)"\s*:\s*"([^"]+)"', raw)}
    tags = {tag for key, tag in DOCUMENT.items() if design.get(key)}
    tags.update(FEATURES[f["type"]] for f in features if f["type"] in FEATURES)
    tags.update(tag for tag, term in TOPICS.items() if term in exercise.lower())
    if 298 <= int(number) <= 307:
        tags.add("3D printing")
    if 308 <= int(number) <= 318:
        tags.add("Toymaker")
    if 319 <= int(number) <= 325:
        tags.add("Inventor")
    if 326 <= int(number) <= 331:
        tags.add("Precision Art")
    if 332 <= int(number) <= 337:
        tags.add("Mechanical Music")
    if sources:
        tags.add("Linked designs")
    for feature in features:
        if feature["type"] == "sheetMetal" and feature["parameters"].get("flanges"):
            tags.add("Edge flanges")
        if feature["type"] == "shell" and feature["parameters"].get("rim"):
            tags.add("Lip and groove")
        if feature["type"] == "spatial":
            if "rolled" in feature["parameters"]:
                tags.update(("Sheet metal", "Rolled sheet"))
            tags.update(tag for key, tag in (("member", "Frame"), ("gusset", "Gusset"), ("path", "3D sketch"), ("loft", "Loft"), ("surface", "Freeform"), ("sculpt", "Sculpt"))
                        if key in feature["parameters"])
    if design.get("mechanism", {}).get("study"):
        tags.add("Motion")
    if not level:
        if len(features) >= 70 or len(bodies) >= 65 or tags.intersection(("Motion", "Freeform", "Suspension", "Linked designs")):
            level = "Advanced"
        elif len(features) <= 10 and len(bodies) <= 3 and "Sheet metal" not in tags:
            level = "Beginner"
        else:
            level = "Intermediate"
    if not exercise or not tags:
        raise ValueError(f"Missing gallery content for {model.name}")
    return design["documentId"].lower(), sorted(sources), dict(id=int(number), title=title, difficulty=level, fileName=model.name, tags=sorted(tags),
                exercise=exercise, bodyCount=len(bodies), featureCount=len(features), linkedIDs=[])


def cached_model(model, lesson, version):
    # Cache by content, independent of path, branch, timestamps and build folder.
    data = (model / "manifest.json").read_bytes()
    key = hashlib.sha256(version + json.dumps([model.name, lesson]).encode() + data).hexdigest()
    packed, info = CACHE / (key + ".deflate"), CACHE / (key + ".json")
    if not (packed.exists() and info.exists()):
        details = metadata(model, lesson, data.decode("utf8"))
        with tempfile.TemporaryDirectory(dir=CACHE) as scratch:
            temp = Path(scratch) / "model"
            # Apple's NSData .zlib expects raw DEFLATE without zlib framing.
            encoder = zlib.compressobj(level=6, wbits=-15)
            temp.write_bytes(encoder.compress(data) + encoder.flush())
            temp.replace(packed)
            temp.write_text(json.dumps(details))
            temp.replace(info)
    return json.loads(info.read_bytes()), packed


def thumbnail(image):
    # Digest keys allow independent Xcode builds to share the converted previews.
    source = EXAMPLES / "screenshots" / image
    cached = CACHE / (hashlib.sha256(source.read_bytes()).hexdigest() + ".jpg")
    if not cached.is_file():
        with tempfile.TemporaryDirectory(dir=CACHE) as scratch:
            temp = Path(scratch) / "preview.jpg"
            subprocess.run(["/usr/bin/sips", "-s", "format", "jpeg", "-s", "formatOptions", "78",
                            "-Z", "460", str(source), "--out", str(temp)], stdout=subprocess.DEVNULL, check=True)
            temp.replace(cached)
    return cached


def build(output):
    if output.name != "LearningGallery" or output.resolve() == CACHE.resolve():
        raise ValueError("Expected an output LearningGallery folder separate from the thumbnail cache")
    CACHE.mkdir(parents=True, exist_ok=True)
    output.mkdir(parents=True, exist_ok=True)
    models = sorted(EXAMPLES.glob("*.maccad"), key=lambda path: int(path.stem.split()[0]))
    document_ids, linked_sources = {}, {}
    guide = dict(lessons())
    if set(guide) != {int(model.stem.split()[0]) for model in models} or len(guide) != len(models):
        raise ValueError("Each example needs a unique number and exercise in Examples/README.md")
    version = hashlib.sha256(Path(__file__).read_bytes()).digest()
    index, manifests = [], []
    for model in models:
        (document, links, row), packed = cached_model(model, guide[int(model.stem.split()[0])], version)
        document_ids.setdefault(document, []).append(row["id"])
        linked_sources[row["id"]] = links
        index.append(row)
        manifests.append(packed)
    for row in index:
        # Some variations share document IDs. Never silently choose the wrong revision.
        for source in linked_sources[row["id"]]:
            if len(document_ids.get(source, [])) != 1:
                raise ValueError(f"Missing or ambiguous linked model {source} for {row['title']}")
            row["linkedIDs"].append(document_ids[source][0])
        row["linkedIDs"].sort()

    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as workers:
        previews = workers.map(thumbnail, [guide[row["id"]][0] for row in index])
        for model, row, preview, packed in zip(models, index, previews, manifests):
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

    catalog = output / "index.json"
    data = json.dumps(index, ensure_ascii=False, separators=(",", ":")).encode()
    if not catalog.exists() or catalog.read_bytes() != data:
        catalog.write_bytes(data)
    print(f"Bundled {len(index)} examples in {output}")


if __name__ == "__main__":
    build(Path(sys.argv[1]))
