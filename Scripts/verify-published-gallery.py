#!/usr/bin/env python3
"""Compare maccad.org with a release tag without generating analytics events."""
import argparse
from html.parser import HTMLParser
from io import BytesIO
import json
from pathlib import Path
import re
import subprocess
from urllib.request import Request, urlopen
from zipfile import ZipFile


class Gallery(HTMLParser):
    def __init__(self, html):
        super().__init__()
        self.cards = {}
        self.collections = set()
        self.links = set()
        self.feed(html)
        self.close()

    def handle_starttag(self, tag, attrs):
        data = dict(attrs)
        if tag == "option" and "data-description" in data:
            self.collections.add(data["value"])
        if tag == "a":
            self.links.add(data.get("href"))
            if "data-collection" in data and "data-id" in data:
                key = int(data["data-id"])
                if key in self.cards:
                    raise SystemExit(f"Duplicate gallery entry {key}")
                self.cards[key] = (data["data-collection"], data["href"])


def fetch(path):
    request = Request("https://maccad.org" + path + "?verify=1", headers={"Cache-Control": "no-cache"})
    with urlopen(request, timeout=45) as response:
        return response.read()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tag")
    parser.add_argument("ids", type=int, nargs="*")
    args = parser.parse_args()
    if not re.fullmatch(r"v\d+\.\d+\.\d+", args.tag):
        parser.error("Expected a release tag such as v0.45.0")

    def git(*command):
        return subprocess.check_output(["git", *command], cwd=Path(__file__).resolve().parents[1])

    ref = "refs/tags/" + args.tag + ":Examples"
    catalog = json.loads(git("show", ref + "/catalog.json"))
    rows = {row["id"]: row for row in catalog["examples"]}
    collections = {c["id"] for c in catalog["collections"]}
    gallery = Gallery(fetch("/examples/").decode())
    mismatches = [i for i, row in rows.items()
                  if gallery.cards.get(i) != (row["collection"], f"/examples/{i}/")]
    extra = sorted(gallery.cards.keys() - rows.keys())
    if mismatches or extra or collections != gallery.collections:
        raise SystemExit(f"Gallery differs from {args.tag}. Missing or changed IDs {mismatches}, "
                         f"extra IDs {extra}, collection differences {sorted(collections ^ gallery.collections)}")
    print(f"{len(rows)} models and {len(collections)} collections match {args.tag}")

    paths = git("ls-tree", "-rz", "--name-only", ref).decode().split("\0")
    for number in args.ids or [max(rows)]:
        if number not in rows:
            parser.error(f"Unknown example {number}")
        page = Gallery(fetch(f"/examples/{number}/").decode())
        url = f"/example-media/{number}.zip"
        if url not in page.links:
            raise SystemExit(f"Missing download link for {number}")
        packages = set()
        pending = [number]
        while pending:
            row = rows[pending.pop()]
            if row["fileName"] not in packages:
                packages.add(row["fileName"])
                pending.extend(row["linkedIDs"])
        files = {name + "/manifest.json" for name in packages}
        files.update(p for p in paths if p.partition("/")[0] in packages
                     and re.fullmatch(r"[^/]+/geometry/[^/]+\.brep", p))
        with ZipFile(BytesIO(fetch(url))) as archive:
            if sorted(archive.namelist()) != sorted(files):
                raise SystemExit(f"Incorrect package contents for {number}")
            for path in files:
                expected = git("show", ref + "/" + path)
                if archive.getinfo(path).file_size != len(expected) or archive.read(path) != expected:
                    raise SystemExit(f"File differs from {args.tag} in {number}.zip: {path}")
        print(f"{number} {rows[number]['title']} · verified packages: {len(packages)}, files: {len(files)}")


if __name__ == "__main__":
    main()
