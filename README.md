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

After a native walkthrough, quit the MacCad instance opened for that test with **Command-Q**. Resolve any save prompt for the test document and verify the instance exited before starting another walkthrough.

The test script reuses one DerivedData directory and prunes disposable build artifacts older than seven days or above a 2 GiB cache budget. The cleanup preserves current builds, Dock pins, running apps, saved models, and installed OCCT files. Run `python3 Scripts/prune-build-cache.py --dry-run` to preview cleanup, or omit `--dry-run` to run it on its own.

Tests launched from Xcode, `Scripts/test-maccad.sh`, and `Scripts/check-file-transactions.sh` put their temporary fixtures in a fresh directory under `.build/test-scratch`. The runner removes it at the end of the test run or when the test host exits. A later run removes abandoned scratch directories after 24 hours if their locks have been released. Wrap standalone probes too, and reuse `.build/scratch-module-cache` for Swift compiler modules.

```sh
python3 Scripts/with-maccad-scratch.py /bin/bash -c '
    swiftc -module-cache-path "$PWD/.build/scratch-module-cache" "$1" -o "$TMPDIR/probe" &&
    "$TMPDIR/probe"
' maccad-probe path/to/probe.swift
```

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

## Release qualification

The hosted tests use the Debug app. The Release candidate retains Hardened Runtime and uses one signing team for the app and all bundled libraries. Build a runnable internal candidate with an authorized Apple Development identity.

```sh
MACCAD_DEVELOPMENT_ID="Apple Development: Your Name (TEAMID)" Scripts/release-candidate.sh
Scripts/qualify-release.sh /path/to/MacCad.app
```

The first script reports the internal candidate directory. It contains the application, its archive, the build and dependency inventory, the corresponding OCCT source archive, and SHA-256 checksums. The second script records launch, part recompute, assembly import, cancel acknowledgment, and presented-frame timings against the fixed fixtures.

The distribution path uses the release owner's Developer ID Application identity and notarization profile. Before distribution, retain the OCCT redistribution record with the candidate and complete the reference-hardware and clean-Mac checks. [Phase 4 release evidence](Tests/Acceptance/Phase-4.md) · [OCCT distribution guidance](https://github.com/Open-Cascade-SAS/OCCT/discussions/1748)

See [SPEC.md](SPEC.md) for the product contract and [PLAN.md](PLAN.md) for the implementation milestones.
