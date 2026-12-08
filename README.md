# MacCad

MacCad is a native macOS mechanical CAD project for Apple Silicon and macOS 15 or later. The editable part workflow supports constrained sketches, extrude, revolve, Boolean operations, fillet, chamfer, rigid transforms, and native `.maccad` packages with feature history. MacCad opens and imports STEP assemblies and exports AP242 STEP and binary STL.

## Build and test

Install Xcode with the macOS and Metal toolchains, CMake, and Ninja. The Xcode project is checked in. XcodeGen is needed only to regenerate it after changing `project.yml`.

```sh
Scripts/build-occt.sh
Scripts/test-maccad.sh
open .build/DerivedData/Build/Products/Debug/MacCad.app
```

The first build downloads the pinned OCCT 8.0.2 source archive from GitHub and verifies its SHA-256 against `Dependencies/occt.env`. Later builds reuse the verified archive. Set `MACCAD_BUILD_JOBS` to control Ninja parallelism. The app bundle includes the OCCT libraries, runtime resources, build inventory, and notices.

## Build an editable bracket

1. Choose **Sketch** on the XY datum. In **Precision tools**, add a 60 × 40 mm dimensioned rectangle and a 10 mm **Centered Circle**. This creates a construction diagonal and constrains the hole center to its midpoint. Finish the sketch.
2. Choose **Extrude**, preview 8 mm, and apply. The inspector should show one solid and approximately 18,571.681 mm³.
3. Select the sketch in the feature navigator and choose **Edit Feature**. Under **Driving dimensions**, change **Width** to 65 mm and apply the dimension. Finish the sketch. The viewport updates and the volume becomes approximately 20,171.681 mm³. Undo and redo switch between the committed widths.
4. Use **File → Save** and reopen the `.maccad` package. The reopened file still has an editable, dimensioned sketch and the original body identity. If an upstream change removes a selected fillet edge, the inspector offers **Keep Edit** or **Cancel Change** and lets you replace the reference explicitly.

Drag to orbit, Shift-drag or right-drag to pan, and scroll or pinch to zoom. Standard views are in the **View** menu. The hosted tests exercise bracket replay, sketch constraints, cut and fillet reference repair, strict native package parsing, B-rep and AP242 STEP round trips, and the Metal viewport.

## Model, inspect, and exchange

- Use **Model** to revolve a sketch around a construction line, combine active bodies, finish edges, or move and rotate a body. Choose the result mode and target in the inspector, then preview and apply.
- Select a body in the navigator to show its name, highlight its visible outline, or pick faces, edges and vertices from **Subshape Selection**. **Measure** reports geometry in the current document units.
- **File → Open STEP** creates an untitled document. **Import STEP** adds solids to the current document as one undoable feature. Partial imports show the skipped items and require confirmation.
- In the export panel, choose all visible bodies or explicitly selected bodies. STEP preserves supported names and uniform colors. STL records coordinates in millimeters.
- If the saved file changes externally, MacCad offers **Save a Copy**, **Reload**, or **Cancel**. The **Recover Unsaved Documents** menu offers committed snapshots from interrupted sessions.

[Phase 3 acceptance evidence](Tests/Acceptance/Phase-3.md)

## Dependency and distribution decisions

The development build uses ad hoc local signing. OCCT is dynamically linked and its LGPL 2.1 license and OCCT exception are bundled. Before distributing a signed release, verify the chosen LGPL route with the shipped code-signing and library replacement behavior and provide the corresponding source and notices. If that route cannot be satisfied for the shipped artifact, resolve commercial OCCT terms before release. The planned sketch solver uses application-owned native code and the system Accelerate framework. [OCCT redistribution guidance](https://github.com/Open-Cascade-SAS/OCCT/discussions/1748)

See [SPEC.md](SPEC.md) for the product contract and [PLAN.md](PLAN.md) for the implementation milestones.
