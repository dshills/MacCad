# MacCad

MacCad is a native macOS mechanical CAD project for Apple Silicon and macOS 15 or later. The editable part workflow supports constrained sketches, extrude, revolve, Boolean operations, fillet, chamfer, rigid transforms, and native `.maccad` packages with feature history. MacCad opens and imports STEP assemblies and exports AP242 STEP and binary STL.

![MacCad showing a flange with six countersunk holes and its editable circular pattern parameters](docs/screenshots/bolt-circle.jpg)

## Build and test

Install Xcode with the macOS and Metal toolchains, CMake, and Ninja. The Xcode project is checked in. XcodeGen is needed only to regenerate it after changing `project.yml`.

```sh
Scripts/build-occt.sh
Scripts/test-maccad.sh
open .build/DerivedData/Build/Products/Debug/MacCad.app
```

The first build downloads the pinned OCCT 8.0.2 source archive from GitHub and verifies its SHA-256 against `Dependencies/occt.env`. The build applies a local patch that guards a failed cast in the OCCT surface adaptor. Later builds reuse the verified archive. Set `MACCAD_BUILD_JOBS` to control Ninja parallelism. The app bundle includes the OCCT libraries, runtime resources, build inventory, and notices.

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

1. Choose the XY datum and click **New Sketch** beside the datum picker. In **Precision tools**, add a 60 × 40 mm dimensioned rectangle and a 10 mm **Centered Circle**. This creates a construction diagonal and constrains the hole center to its midpoint. Finish the sketch.
2. Choose **Extrude**, preview 8 mm, and apply. The inspector should show one solid and approximately 18,571.681 mm³.
3. Select the sketch in the feature navigator and choose **Edit Feature**. Click the width dimension on the sketch or edit it under **Driving dimensions**. Set it to 65 mm and apply the dimension. Finish the sketch. The viewport updates and the volume becomes approximately 20,171.681 mm³. Undo and redo switch between the committed widths.
4. Use **File → Save** and reopen the `.maccad` package. The reopened file still has an editable, dimensioned sketch and the original body identity. If an upstream change removes a selected fillet edge, the inspector offers **Keep Edit** or **Cancel Change** and lets you replace the reference explicitly.

![Fully constrained bracket sketch with a centered circle, dimension annotations, and editable driving dimensions](docs/screenshots/driving-sketch.jpg)

**Replace Reference** keeps the edge slots of a Fillet or Chamfer. Pick replacements in order or choose the slot to repair. If you change the target body, the slots stay visible so you can assign edges on the new target.

Use **Command-1** for Sketch and **Command-2** for Solid, or use the workspace switch in the toolbar. Sketch resumes an open draft, edits a selected sketch, or starts on the selected planar face or datum. You can inspect the committed solid during a sketch edit and return to the same draft and framing. **Finish Sketch** applies the draft to the model.

In Sketch, **Escape** dismisses the current popover, exits the drawing tool, or clears the selection while keeping the draft open. Escape also returns to the draft when you are inspecting it from Solid. Use **Cancel Sketch** to discard the entire draft.

Use **Pick Sketch Plane** beside New Sketch to choose the support directly from the Solid viewport. Click an origin datum or a planar face. If the datum is edge-on or outside the view, choose **XY**, **XZ**, or **YZ** in the Sketch Plane inspector. A new face-supported sketch fits the selected face and shows its outline as a drawing reference, including any openings.

In Solid, drag with or without Space held, or swipe with two fingers to orbit. Shift-drag or right-drag pans in either workspace. In Sketch, Space-drag and two-finger scrolling also pan. Pinch or use the mouse wheel to zoom around the pointer. Pick a face of the orientation cube for a standard view. Use **Projection** to transition between orthographic and perspective around the current view center. **Command-0** fits the visible workspace. **View → Fit Selection** (**Shift-Command-0**) frames the selected sketch, body, or subshape in Solid. In a single-pane Section, it frames the portion kept by the cut.

The sketch ledger shows the remaining degrees of freedom. Drag across a driving length, radius, angle, or fixed X or Y coordinate. The scalar dimensions also provide adjacent arrows. Option makes fine steps and Shift makes coarse steps. Click a dimension on the canvas to edit its value in the ledger. Return applies the value, and Escape restores the previous value while keeping the sketch open. A ring marks the nearest snap while drawing. Snapping a new endpoint or center to an existing point adds coincidence. Select sketch geometry with a click or Shift-click, then choose **Constrain** from the canvas toolbar or the **Constraints** ledger. Use **Entities** to select the fixed **Origin** or expand a curve to choose its exact start, end, or center, even where points coincide. The plus buttons add points to the constraint selection. Driving dimensions start with the measured value of the selection. Tangency uses the supporting line or circle.

In the Select tool, drag a point or center to move it within its existing constraints. If a feasible position is within one screen point of the pointer, the handle can move there. Otherwise it holds the last valid position.

Use **Trim** in the sketch toolbar to remove a line, arc, or circle span at its intersections. The canvas highlights the span. If the cut would remove a driving dimension or relation, choose **Trim and Remove Constraints** or **Keep Span**. Compatible endpoint joints appear in the constraints list.

## Drill a hole or bolt circle

1. Click a planar face where you want the hole and choose **Hole**. You can also choose a face from **Subshape Selection**. Refine **Center X**, **Center Y**, and **Diameter** in the inspector, or click the same face again before previewing. MacCad resolves these clicks against the exact face and its rim, including on thin rings.
2. Choose **Blind** for a flat-bottom hole with a specified depth, or **Through All** for a hole that follows the stock thickness. Choose **Counterbore** for a flat seat or **Countersink** for a tapered seat. Enter the entrance diameter and either the counterbore depth or the countersink included angle.
3. Use **Rectangular** or **Circular** in **Pattern** to repeat the hole and its entrance. Use **Pick X Step** or **Pick Y Step** to set signed rectangular spacing from the seed hole. For a circular pattern, use **Pick Center on Face** to place the orbit center independently of the seed. The guide shows the shaft and entrance outlines at each position. The count includes the seed hole.
4. Choose **Preview**. Expand any pattern notice to see the positions that miss the stock or coincide with the seed. Choose **Apply** to keep the result. Select the Hole in the feature list and choose **Edit Feature** to change its dimensions or pattern.

## Pattern a sketch cut

1. Start a sketch on a datum or planar face. In **Precision tools → Positioned Circle**, enter the center X and Y in sketch coordinates and the diameter. The center and radius remain editable driving dimensions.
2. Finish the sketch. Choose **Model → Cut**, select the target body, and use **Through All** for holes that should stay open when the stock thickness changes. Use **Reverse** to cut into stock from its outward-facing top plane, or **Both Directions** to cut through both sides of a sketch plane. Use **Fixed Depth** for blind pockets.
3. In **Pattern**, choose **Rectangular** for rows and columns along the sketch axes, or **Circular** for a bolt circle or radial slots. The circular pattern rotates the seed profile around the chosen sketch center. Use a 360° sweep for a full ring or a smaller signed sweep for an arc whose last position lands at the entered angle. The count includes the original.
4. Preview and apply the cut. You can edit the pattern and depth as one feature, undo it as one action, or build later operations on its resulting edges.

## Model, inspect, and exchange

- Use **Model** to revolve a sketch around a construction line, combine active bodies, finish edges, or move and rotate a body. Choose the result mode and target in the inspector, then preview and apply. Drag across a numeric modeling value or its adjacent arrows to scrub it. Click the value to type. Option makes fine steps on dimensions and angles. Shift makes coarse steps on dimensions, angles, and counts. Once a preview is active, later edits update it automatically. Use **Show Inputs** in hole and edge commands to return to picking the original geometry.
- Select a committed feature to see its modeling parameters in the inspector. Drag a highlighted value to preview a change, or click the value to edit it directly. Apply records one feature edit, and Escape cancels the preview. To change a committed Extrude or Revolve result mode, choose **Edit Feature** and change **Result**. Join and Cut update the selected target. The downstream review identifies any later feature that uses a body made unavailable by the change. Switching back to **New Body** restores matching bodies and their references, including after reopening.
- A feature with several output bodies reports their total volume in Preview and after Apply. Expand **Result bodies** to see each volume. Select a body in the navigator to inspect its dimensions. A command that edits one body asks you to choose a target when the selected feature has several outputs.
- New and changed bodies appear amber in shaded and Blueprint previews. If a command changes a hidden body, its result appears temporarily in Preview. The inspector reports how many bodies the command removes.
- Click a visible sketch outline to select it. In **Extrude**, **Cut**, or **Revolve**, click an outline to choose that profile. In **Revolve**, the selected profile's amber construction lines can also be picked as the axis.
- Click the cursor button beside **Target** or **Tool** to assign a visible body in the viewport. The target is blue and the Boolean tool is amber. The menus can also assign named hidden bodies. In Section view, clicking a cut surface in body-picking mode selects the body it came from.
- An invalid number or selection is marked in the inspector. The previous valid preview can stay on screen while you correct it, with **Apply** disabled. A rejected sketch constraint highlights its dimension and affected geometry while keeping the last solved shape.
- If an edit, suppression, or deletion affects later features, use **Current** and **Proposed** to compare the geometry before choosing **Keep Edit** or **Cancel Change**. The review lists the affected feature names, states, and reasons.
- Press **Command-K** to find a CAD command by name or by terms such as “bevel” and “drill.” The feature trail in the viewport opens the contributing features in the inspector.
- Use the split-view button or pull inward with two fingers from the right edge to compare shaded geometry with orthographic, depth-tested Blueprint linework. Both panes share orientation and focus-plane scale. The shaded pane follows the **Projection** setting. Select a Hole or Fillet to see its dimensions beside the visible opening or blend. The annotation follows later Move / Rotate features. The Fillet radius also follows faces that survive later modeling operations. With the viewport focused, **Tab** toggles the feature trail.
- Choose **Section** to look inside a solid. Select the XY, XZ, or YZ plane and drag its position slider or enter an exact offset. When the field rounds the offset, Section shows the difference. Choose **Use Shown** to move the plane to the displayed value. Flip the kept side or use **Look at Section** for a straight-on view. With the divider enabled, the uncut part stays visible on the left. The hatched surface and cross-sectional area come from the OCCT model.
- Open **Measure** with the ruler button or Command-K. Choose **Length**, **Area**, **Volume**, or **Distance** to filter picks, or leave it on **Automatic**. For distance, Shift-click the second vertex. The viewport shows the measured span, and the inspector reports its distance and signed X, Y, and Z differences in the current document units.
- Use **Replace Reference** on a blocked face sketch or Hole. Choose a body available at that point in the feature history, then choose its planar face in the viewport or inspector. A face sketch can also move to a datum. The replacement keeps the existing local dimensions and can be undone as one edit.
- Use **Replace Reference** on a blocked Fillet or Chamfer. Choose a replacement for each missing edge in the viewport or edge list. Edges that still resolve remain selected. Preview and apply the repair as one edit.
- When a body shows its last valid geometry after a failed operation, the navigator shows **Upstream of** with the feature name. Click the label to open that feature’s inspector.
- **File → Open** (**Command-O**) accepts both `.maccad` packages and STEP files. **File → Open STEP** and Finder **Open With → MacCad** also open STEP in a new untitled document. **Import STEP** adds solids to the current document as one undoable feature. **Cancel Import** stops a pending import. Partial imports name the skipped items, including external references, and require confirmation.
- In the export dialog, choose **All Visible** or use **Choose Bodies** to select individual bodies, including hidden ones. Then choose the destination file. STEP preserves supported names and uniform colors. STL records coordinates in millimeters.
- If the saved file changes externally, MacCad offers **Save a Copy**, **Reload**, or **Cancel**. The **Recover Unsaved Documents** menu offers committed snapshots from interrupted sessions.

![Split viewport showing a shaded flange on the left and its hatched section with the cutting plane controls on the right](docs/screenshots/section-view.jpg)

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
