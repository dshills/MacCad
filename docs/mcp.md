# MacCad MCP control

An MCP client can launch a visible MacCad instance and create or open documents, build and edit solids, inspect geometry, change the viewport, and export files. Edits appear in the native window and participate in its undo history. Documents open in that client-launched instance. You can use its windows by hand while the client is connected.

## Connect a client

Build MacCad using the [development guide](development.md). Configure the client to launch the executable inside the chosen app bundle with `--mcp`. This example uses the shared Debug build. Substitute the absolute path of your checkout.

```json
{
  "mcpServers": {
    "maccad": {
      "command": "/absolute/path/to/MacCad/.build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad",
      "args": ["--mcp"]
    }
  }
}
```

MacCad implements the [MCP stdio transport](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports). It runs locally and requires no port or account. A client that launches it can read model data and request edits, saves, and exports. File tools take explicit absolute local paths. Save As and export require `overwrite: true` to replace an existing destination. Save to the document's own path uses MacCad's normal file conflict checks.

## Work with documents and geometry

1. Call `maccad_new_document` or `maccad_open_document`. Pass the returned `id` as `document` to later tools. Use `maccad_list_documents` to find windows opened by hand in the same instance.
2. Call `maccad_get_model` for the current revision, feature records, body versions, named parameters, and saved drawing layouts. Pass that revision to model-editing tools. A successful change returns the updated revision. Refresh the model after a stale revision error.
3. Use `maccad_create_sketch` to create a dimensioned rectangle or circle and `maccad_extrude` for a fixed-depth solid, join, or cut. Use `maccad_edit_feature` for the complete set of [native modeling features and sketches](../SPEC.md#7-native-file-format-saving-and-recovery), including threads, splines, lofts, sweeps, patterns, and shells.
4. Use `maccad_get_topology` to find persistent face, edge, and vertex references and their producing feature version. Pass those references to a feature input, measurement, or selection. Use `maccad_set_view` for orientation, projection, fit, Blueprint, and Section.
5. Save the editable package with `maccad_save_document`. Use `maccad_import_step` and `maccad_export_model` for solids, or `maccad_shop_drawing` for PDF and drawing layouts.

### Example native feature edit

This tool call appends a 2 mm shell. Read the document revision and use the active body's ID, the feature version, and an opening face reference from `maccad_get_topology`. Rectangular extrusions mark their start and end caps in the face results.

```json
{
  "document": "window-id",
  "revision": 2,
  "action": "append",
  "feature": {
    "type": "shell",
    "name": "Open-top shell",
    "inputs": [
      {"role": "target", "kind": "body", "bodyId": "body-id", "featureId": "feature-id"},
      {"role": "support", "kind": "subshape", "bodyId": "body-id", "featureId": "feature-id",
       "subshapeType": "face", "provenanceKey": "opening-face-reference"}
    ],
    "parameters": {"thickness": 2}
  }
}
```

For a replacement, start with a feature from `maccad_get_model`, keep its IDs and references, and change the relevant values. Use the same native units as the manifest. Dimensions are millimeters and angles are radians in raw feature records. The convenience extrusion tool's `draftAngle` uses degrees. Set `preview: true` to evaluate the proposed geometry and read its body bounds and volumes before applying an edit. Downstream failures leave the model unchanged by default. Set `allowDownstreamProblems: true` for a feature edit when you intend to repair its dependents afterward.

## Verify a build

```sh
python3 Scripts/with-maccad-scratch.py python3 Tests/MacCadHarness/check-mcp.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad
```

The harness creates and reopens a disposable part, edits a named dimension, checks an exact measurement, and exercises solid and drawing exchange through MCP. It exports a sampled threaded drawing at the current model revision and checks that an existing PDF is preserved without overwrite permission.
