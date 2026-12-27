# Add an example to the gallery

[Browse examples](README.md) · [Shared catalog](catalog.json) · [Machine tools guide](collections/machine-tools.md)

The app, MCP, the GitHub index and the website use the same model numbers and collection IDs. Keep existing numbers, package paths and heading anchors stable.

1. Save the editable package alongside the other models in this directory. Use the next available number and a descriptive name. Capture a native view in `screenshots/`.
2. Add a record to `catalog.json` in numeric order. Copy a similar entry. Use the filename without the number or extension for `title`. Choose a collection, difficulty and feature tags. Add optional `keywords` for terms a visitor might search for, such as `["folding drone", "quadcopter"]` for Falco. Write one short exercise that names a change and its visible result. The app and website show this plain text.
3. Set `image` to the full-size screenshot and `thumbnail` to `thumbnails/<id>.jpg`. List related assets in `media`. For small PDF or ELab exercise inputs needed offline, repeat their paths in `projectFiles`. Save Project and MCP copy those files beside the model. Use paths relative to this directory. Record direct source models in `linkedIDs`. The checker reports the counts and source IDs derived from the saved design if they disagree.
4. In the matching `collections/` guide, add a jump link and a heading matching the package name without its extension. Set `anchor` to the heading fragment and `guide` to the relative page with that fragment. Link the preview to the full-size image. Include a model link, the hands-on exercise and any supporting instructions or drawings.
5. From the repository root, regenerate the preview and index. Substitute the new number for 339.

```sh
python3 Scripts/example-catalog.py --thumbnail 339 --write
python3 Scripts/example-catalog.py
```

Run the exercise on a disposable copy in the current build. Check **Help → Example Gallery** and `maccad_examples` with `{"action":"read","example":339,"image":true}`. Keep the catalog, package, screenshots, guide, thumbnail and generated index together.

## Website handoff

The website imports a static snapshot. From the sibling MacCad-Website checkout, run `npm run examples:sync` for a local preview. Supply a published tag with `npm run examples:sync -- vX.Y.Z` when preparing a release snapshot that contains this catalog. The import invokes `python3 Scripts/example-catalog.py --downloads <output-directory>` to create one ZIP per model, including all upstream packages. Keep generated ZIPs out of this repository.
