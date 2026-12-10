# MacCad

MacCad is a native macOS mechanical CAD project for Apple Silicon and macOS 15 or later. The editable part workflow supports constrained sketches, extrude, revolve, holes, body patterns, Boolean operations, fillet, chamfer, rigid transforms, and native `.maccad` packages with feature history. MacCad opens and imports STEP assemblies and exports AP242 STEP and binary STL.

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

In Sketch, **Escape** stops an in-progress solve and keeps the last accepted draft. When the solver is idle, Escape dismisses the current popover, exits the drawing tool, or clears the selection. Escape also returns to the draft when you are inspecting it from Solid. Use **Cancel Sketch** to discard the entire draft.

Use **Command-Z** and **Shift-Command-Z** or the Sketch toolbar to undo and redo accepted draft edits. Each continuous dimension scrub or point drag is one step. **Finish Sketch** commits the resulting draft as one document edit.

In Sketch **Select**, hover highlights the point or curve that a click will select. Grab a highlighted endpoint or center to move it. The point keeps its offset from the cursor throughout the drag.

Drag from empty sketch space to select whole curves. A left-to-right box takes curves fully inside it. A right-to-left box also takes curves that touch or cross it. Command-drag toggles the matching curves in the existing selection. Escape cancels the box. **Command-A** selects every curve when the canvas has focus.

Press **Delete** or choose **Delete Selected Curves** in the sketch ledger to remove the selection and its attached constraints. A deleted outline source or generated curve removes its linked offset group and any offsets based on it. The ledger shows the removal totals, and one Sketch Undo restores the edit.

Press **Command-C** to copy selected curves in Sketch Select. Open the destination sketch and press **Command-V**. Click to place the anchor, or enter exact X and Y coordinates and choose **Preview**. **Apply Paste** adds the curves and their internal constraints in one Sketch Undo step. Copies within the same document preserve dimension formulas. Copies between documents use the evaluated dimensions. Complete offset groups stay linked to their copied sources, while partial groups and projected geometry become independent.

To reposition existing geometry, select whole curves and choose **Move**. Enter signed X and Y displacements and preview the move. The inspector reports any changes in solid volume before you choose **Apply Move**. The curves keep their identities and internal constraints. Select every curve in an attached group or linked offset boundary so it can move together. A projection must be made independent before it can move.

Use **Pick Sketch Plane** beside New Sketch to choose the support directly from the Solid viewport. Click an origin datum or a planar face. If the datum is edge-on or outside the view, choose **XY**, **XZ**, or **YZ** in the Sketch Plane inspector. A new face-supported sketch fits the selected face and shows its outline as a drawing reference, including any openings.

In Solid, drag with or without Space held, or swipe with two fingers to orbit. Shift-drag or right-drag pans in either workspace. In Sketch, Space-drag and two-finger scrolling also pan. Pinch or use the mouse wheel to zoom around the pointer. Pick a face of the orientation cube for a standard view. Use **Projection** to transition between orthographic and perspective around the current view center. **Command-0** fits the visible workspace. **View → Fit Selection** (**Shift-Command-0**) frames selected curves and points in Sketch, or the selected sketch, body, or subshape in Solid. A single sketch point is centered at the current zoom. In a single-pane Section, Fit Selection frames the portion kept by the cut.

The sketch ledger shows the remaining degrees of freedom. Drag across a driving length, radius, angle, or fixed X or Y coordinate. The scalar dimensions also provide adjacent arrows. Option makes fine steps and Shift makes coarse steps. Click a dimension on the canvas to edit its value in the ledger. Return applies the value, and Escape restores the previous value while keeping the sketch open. A ring marks a point snap and a triangle marks a line midpoint. Snapping a new endpoint, rectangle corner, or circle center to an existing point adds Coincidence. Snapping it to a midpoint adds a Midpoint constraint so the new geometry follows the line as it changes. Select sketch geometry with a click or Shift-click, then choose **Constrain** from the canvas toolbar or the **Constraints** ledger. Use **Entities** to select the fixed **Origin** or expand a curve to choose its exact start, end, or center, even where points coincide. The plus buttons add points to the constraint selection. Driving dimensions start with the measured value of the selection. Tangency uses the supporting line or circle.

In the Select tool, drag a point or center to move it within its existing constraints. If a feasible position is within one screen point of the pointer, the handle can move there. Otherwise it holds the last valid position.

Choose **Project Edge** in the Sketch toolbar to link a straight edge, circle, arc, or supported single-span spline from an earlier solid. Circular edges must lie in a plane parallel to the sketch. Click the edge in Solid or select it by name, then use **Look at Projection** to inspect it face-on. Choose **Construction** for guides or **Profile** for geometry you plan to extrude or cut. **Add Linked Edge** preserves access to the projected endpoints, centers, control points, and line midpoints. Use **Projected Edges** to replace the source with the same curve kind or make the curve independent at its current coordinates.

Choose **Project Face Boundary** on a sketch parallel to an earlier planar face. Select the face and choose **Add Linked Boundary** to bring its outline and openings into the sketch together. The default **Profile** mode can form a new solid. The linked edges follow edits to the source. Use the sketch ledger to switch any linked curve between Profile and Construction.

Use **Trim** in the sketch toolbar to remove a line, arc, or circle span at its intersections. The canvas highlights the span. If the cut would remove a driving dimension or relation, choose **Trim and Remove Constraints** or **Keep Span**. Compatible endpoint joints appear in the constraints list.

Use **Extend** to lengthen a line or circular arc to the first boundary it reaches. Click an endpoint to preview the added span, or select the exact endpoint in **Entities** and choose **Preview Selected Endpoint**. Confirm with **Extend Endpoint**. If the edit would remove constraints, the preview names them and asks you to confirm that change. Use Sketch Undo to restore the prior geometry and dimensions.

Select the curves for a symmetric layout, then choose **Mirror** in the sketch toolbar or search for **Mirror Sketch**. Pick a straight line as the axis, preview the copies, then choose **Apply Mirror**. Select all curves involved in the constraints you want to copy. The independent copies retain compatible constraints and share any named dimensions. If an oblique axis cannot preserve a horizontal or vertical constraint, MacCad identifies it before applying the mirror.

Turn on **Link to Source** to keep the reflected curves tied to the originals and the mirror line. Edit the originals or move the line to update the copies. Under **Linked Mirrors**, choose a mirror to replace its axis. **Make Independent** keeps the reflected geometry and releases it for editing. **Remove Mirror** keeps the originals and removes the reflected curves.

Choose **Offset Outline** to copy a closed boundary inward or outward. Click a curve on the boundary, enter a positive distance or named parameter, and preview the offset. With **Link to Source** enabled, the copy follows edits to the original circle, line, or arc outline. Choose **Apply Offset**, finish the sketch, and extrude between the outlines to make a wall or rim. Reopen the sketch and select the link under **Outline Offsets** to edit its distance or direction. Use **Make Independent** to edit the copied curves directly.

Choose **Sketch Fillet** to round a profile corner before extruding it. Pick its two straight sides, enter a **Radius** or a named parameter, and choose **Preview**. The canvas shows the tangent arc and marks the two spans it replaces. If shortening the lines removes a driving constraint, the inspector names it and asks you to **Apply and Remove Constraints**. After applying, edit the radius in the sketch ledger or change its named parameter.

Choose **Sketch Chamfer** to bevel a profile corner. Pick two meeting lines, choose **Equal** or **Two Distances**, and enter the setbacks along the chosen lines. The preview shows the bevel and marks the removed spans. **Apply Chamfer** records one Sketch Undo step. If the new bevel affects downstream references, **Finish Sketch** opens a review. Edit the setbacks later through the construction-line dimensions in the sketch ledger or by changing their named parameters.

## Draw and edit a spline

1. In Sketch, choose **Spline** from the floating toolbar or find it with **Command-K**. Click the start, the two control points, then the end. Snap the endpoints to existing curves to close a profile.
2. Switch to **Select** and click the spline to reveal its control handles. Drag a handle to shape the curve. Use the entity list to pick a control point for an exact fixed-point constraint.
3. Finish the sketch and preview an extrusion or revolution. Editing the spline later rebuilds the same solid. Save and reopen to continue editing the control points.

Use **Trim** to remove a spline span where it meets a line, circle, arc, or another spline. MacCad keeps the remaining curve and asks you to review any control-point constraints the trim would remove.

## Sketch a regular polygon

1. While editing a sketch, search for **Regular Polygon** with Command-K or open it under **Precision tools**. Choose 3 to 16 sides and **Flat bottom** or **Vertex right**.
2. Enter the center and either an inscribed or circumscribed diameter. For an even-sided polygon, the inscribed diameter is the across-flats size. The center and diameter accept named length expressions.
3. Choose **Add Regular Polygon**. The profile uses ordinary sketch edges, and construction spokes keep the vertices at a common radius and angular spacing. Finish the sketch to use it in **Extrude** or **Cut**. The driving dimensions remain editable.

## Dimension a rectangle

1. In Sketch, open **Precision tools** or search Command-K for **Dimensioned Rectangle**. Set **Anchor** to **Lower left** or **Center**, then enter its X and Y coordinates, width, and height. The dimensions accept named length expressions.
2. Choose **Add Dimensioned Rectangle**. Editing width or height keeps the selected anchor fixed.

## Sketch a rounded rectangle

1. In Sketch, open **Rounded Rectangle** under **Precision tools** or search for it with Command-K.
2. Set **Anchor** to **Lower left** or **Center**. Enter its X and Y coordinates, the overall width and height, and one radius for all four corners. Each field accepts a named length expression.
3. Choose **Add Rounded Rectangle**. The four straight sides and four tangent quarter-circle arcs form a fully constrained profile. Finish the sketch and use **Extrude** to make a panel or blank for **Shell**. To change the outline later, edit its driving dimensions or their named parameters.

## Drill a hole or bolt circle

1. Click a planar face where you want the hole and choose **Hole**. You can also choose a face from **Subshape Selection**. Refine **Center X**, **Center Y**, and **Diameter** in the inspector, or click the same face again before previewing. MacCad resolves these clicks against the exact face and its rim, including on thin rings.
2. Choose **Blind** for a fixed depth or **Through All** to follow the stock thickness. For a blind hole, choose **Flat** or **Drill Point** under **Bottom**. Drill Point starts at the cylindrical depth and defaults to an included angle of 118°. The angle accepts a named parameter, and the inspector shows **Total depth to tip**. Choose **Counterbore** for a flat seat or **Countersink** for a tapered seat. Enter the entrance diameter and either the counterbore depth or the countersink included angle.
3. Use **Rectangular** or **Circular** in **Pattern** to repeat the hole and its entrance. Use **Pick X Step** or **Pick Y Step** to set signed rectangular spacing from the seed hole. For a circular pattern, use **Pick Center on Face** to place the orbit center independently of the seed. The guide shows the shaft and entrance outlines at each position. The count includes the seed hole.
4. For a dimensioned bolt circle, set **Seed Placement** to **Pitch Circle**. Enter **Pitch Diameter** and **Seed Angle** as values or named parameters. The angle starts at the face's local +X and turns toward +Y. Changing **Orbit Center X** or **Orbit Center Y** moves the entire ring. Switching placement modes initializes the new fields from the current solved position.
5. Choose **Preview**. In **Blueprint**, the leader on a visible entrance rim gives the shaft, depth, entrance dimensions, and the number of pattern positions that cut material. A circular pattern also shows pitch diameter and angular spacing. A rectangular pattern shows its grid and signed steps along the face’s local axes. The callout lists planned positions and exclusions when they change the cut count. It follows rigid moves and later cuts or edge finishes that preserve the hole cavity. Choose **Apply** to keep the result. Select the Hole in the feature list and choose **Edit Feature** to change its dimensions or pattern.

For an irregular hole layout, finish a sketch with circles or arcs whose centers locate the holes. The sketch plane can be offset from the entry face and must be parallel to it. Select that face, start **Hole**, and choose **Placement → Sketch Centers**. Choose the **Layout Sketch**, then check the centers you want. **Look at Layout** faces the entry plane and **Edit Layout** opens the linked sketch. The Hole's Diameter and Entrance fields size every opening. Changing the sketch later moves the holes with their selected centers.

Set **Depth** to **To Face** to stop at a planar face on the target or another earlier body. Use **Pick End Face** in the viewport or **Choose End Face** for a face on a hidden body. Every included copy stops on that same plane, so a sloped face can give different depths across a pattern. The hole follows the end face when its source changes. Use **Replace End Face** if the reference changes.

Set **Placement Origin** to **Face Centroid** when the hole or bolt circle should follow the face as the stock moves or changes size. Switching origins keeps the current positions. Use **Center Hole on Face** for a single hole or **Center Pattern on Face** for a circular pattern, or enter offsets from the centroid. The blue cross marks the reference origin. On a ring, the centroid can lie in the opening. A centered bolt circle still places its seed at the pitch radius.

To leave individual positions undrilled, choose **Pick Positions** and click the hole centers in the viewport, or uncheck them in **Pattern Positions**. An × marks each omitted position. Choose **Done Picking** to keep the selection changes, or press Escape to restore the previous selection. The seed stays included. Omissions follow their row and column or circular instance number when the dimensions change. If a smaller pattern hides an omitted position, growing it again restores that omission.

## Pattern a sketch cut

1. Start a sketch on a datum or planar face. In **Precision tools**, use **Positioned Circle** for a round opening or **Dimensioned Slot** for a straight slot with semicircular ends. For a slot, choose the direction, first cap center, distance between cap centers, and width. Its overall length is the center distance plus the width. The slot's anchor, construction length, and cap radius remain editable driving dimensions and accept named parameters.
2. Finish the sketch. Choose **Model → Cut**, select the target body, and use **Through All** for holes that should stay open when the stock thickness changes. Use **Reverse** to cut into stock from its outward-facing top plane, or **Both Directions** to cut through both sides of a sketch plane. Use **Fixed Depth** for blind pockets.
3. In **Pattern**, choose **Rectangular** for rows and columns along the sketch axes, or **Circular** for a bolt circle or radial slots. Amber outlines show the layout before Preview. For a circular pattern, enter the center coordinates or use **Pick Center on Sketch Plane** and click in the viewport. The pick snaps to nearby sketch points, including the origin. Use a 360° sweep for a full ring or a smaller signed sweep for an arc whose last position lands at the entered angle. The count includes the original.
4. Preview and apply the cut. You can edit the pattern and depth as one feature, undo it as one action, or build later operations on its resulting edges.

## Reuse contours from one sketch

1. Open **Extrude**, **Cut**, or **Revolve**, choose your sketch, and set **Profile Geometry** to **Selected Contours**. Use the contour checkboxes or choose **Pick Contours** and click their outlines in the viewport. Choose **Done Picking** to return to the preview controls.
2. Select an outer contour and any enclosed contours that should become holes. Separate open geometry can stay in the sketch. Use Preview to check the result, then Apply.
3. Start another feature from the same sketch to use a different set of contours. Each feature follows edits to its chosen curves. If a source curve is deleted or changed to construction, edit the affected feature and choose its current contours again.

For a turned shaft, draw the blank and groove sections in one sketch with a straight construction axis. Use the blank contour in **Revolve → New Body**, then use the groove contour in **Revolve → Cut** with the same axis.

## Choose an axis for Revolve

1. Finish a closed profile and open **Model → Revolve**. Choose **Sketch X** or **Sketch Y** to turn about a local axis through the sketch origin. Choose **Construction Line** to use a straight line in the sketch instead.
2. To follow an existing solid edge, choose **Reference Edge** and pick a straight edge in the profile's plane from the **Edge** menu or with the viewport picker. If an upstream edit moves the edge, the revolve follows it. If the edge leaves the profile plane, use **Edit Feature** to choose an eligible replacement.
3. Use a negative angle to turn in the opposite direction. **Preview** and **Apply** use the same axis for New Body, Join, or Cut.

## Pattern a revolved cut or join

1. Draw a closed section. In **Revolve**, select the sketch and axis, set the revolve angle, and choose **Cut** or **Join** with the target body.
2. Choose **Rectangular** to copy the profile and axis along the sketch axes, or **Circular** to rotate both about a center in the sketch plane. Use **Pick Center on Sketch Plane** or enter its coordinates for a circular layout. A full turn spaces copies evenly. A partial signed sweep places the last copy at the entered angle. The count includes the original.
3. Check the profile and axis guides, then **Preview** the material added or removed. **Apply** saves the layout, revolve angle, and target as one feature. Counts, spacings, center, and angles accept named parameters.

## Pattern an additive extrusion

1. Finish a boss or rib sketch, open **Extrude**, and choose **Join** and its target body. Set a start and direction that overlap the stock and extend beyond it. For a sketch on the top face, a small negative **Start Offset** brings the profile inside the stock before an outward extrusion.
2. Choose **Rectangular** or **Circular** in **Pattern**. Set the signed spacings or circular center and sweep. The viewport shows all positions before Preview. Use **To Face** on a sloped face to give each copy the height it needs to reach the same plane.
3. Check **Material added**, then choose **Apply**. The same target body contains the complete array. Edit the extrusion to change the layout, pitch, or depth together.

## Pattern a solid

1. Select a body and choose **Model → Body Pattern**. Choose **XY**, **XZ**, or **YZ**, or use **Pick Planar Face**. A face can belong to the source or a separate body. **Choose Face** also lists earlier faces on hidden bodies.
2. For **Rectangular**, set the counts and signed steps along the displayed axes. For **Circular**, enter the instance count, center, and signed sweep. The center uses world datum coordinates or face coordinates measured from the face centroid. **Look at Pattern Plane** faces the plane so you can pick and snap to its origin. A full turn spaces the bodies evenly, and a partial sweep places the last body at the entered angle.
3. Choose **New Bodies** for independent copies or **Join Source** to make one connected solid. Joined copies can meet along faces or overlap, including in a chain where each copy meets its neighbor. The count includes the source.
4. Choose **Preview** and **Fit Pattern**. **Join Source** reports the material added and keeps the source body’s name. If the layout leaves a gap or adds no material, the last valid preview stays visible while you adjust the pattern. The result follows edits to the source or selected face.

## Mirror a solid

1. Select a body and choose **Model → Mirror Body**. Choose **XY**, **XZ**, or **YZ**, or pick a planar face from the model.
2. Use **Plane Offset** to shift the mirror plane along its normal. A face uses its outward normal. The offset accepts arithmetic and named parameters.
3. Choose **New Body** for a separate mirrored copy or **Join Source** to make one symmetric solid. A joined mirror can meet the source along a shared face or overlap it. For a half model, choose the face at the symmetry boundary or the datum it lies on.
4. Choose **Preview** and **Fit Mirror**. **Join Source** reports the material added. The result follows edits to the source, support plane, and offset. If an offset separates the halves or adds no material, the last valid preview stays visible while you correct it.

## Split a solid

1. Select a body and choose **Model → Split Body**. The YZ datum starts centered on the target bounds. Choose another datum or **Pick Planar Face**. Use **Center on Target** to center the chosen datum on the current target.
2. Use **Plane offset** to place the split along the displayed normal. A picked face uses its outward normal, so a negative offset moves inward from that face.
3. Choose **Keep Both**, **Keep Positive**, or **Keep Negative** under **Sides to keep**. The positive side follows the plane normal. Use **Preview** to check the retained volumes and **Fit Split** to frame the result, then choose **Apply**. The negative side keeps the target's name and history. The positive side keeps its own body identity. If a later edit discards a side, restore it or replace the affected downstream references.

## Combine or intersect solids

1. Select the body you want to update and choose **Model → Boolean**. Add one or more tool bodies by name with **Add Tool**, including hidden bodies. With **Pick Tools**, click visible bodies to include or remove them, then choose **Done Picking**. Escape restores the previous picks.
2. Choose **Union** to combine the bodies, **Cut** to remove all the tool volumes from the target, or **Intersect** to keep the material shared by the target and every tool. Turn on **Keep Tools** to reuse the tools in later features.
3. Choose **Preview** to see the result with the tools hidden. **Show Inputs** brings back the operands. **Apply** keeps the target's identity and consumes the tools unless you chose to keep them. To edit a saved operation, select its Boolean feature. You can replace a tool in its named menu or remove its row.

## Rotate a solid around a pivot

1. Select a body and choose **Model → Move / Rotate**. In **By Axes**, choose **World Origin**, **Body Centroid**, or **World Point** for **Rotation Pivot**.
2. For **World Point**, enter the X, Y, and Z coordinates or named length expressions. **Body Centroid** follows the body’s center of mass before the move, including upstream size changes.
3. Enter the rotations and any translation, then choose **Preview** and check the pivot marker. Rotation runs in world X, Y, and Z order before translation. **Apply** keeps the same body and replays its downstream features.

## Align two planar faces

1. Choose **Move / Rotate → Align Faces**, or search for **Align Faces** with Command-K. Choose the body to move and pick its **Moving Face**. Pick the **Fixed Face** on a second body in the viewport or through the face menu.
2. Choose **Opposed** to face the surfaces toward each other, or **Same Direction** to align their outward normals. The face centroids line up. A positive **Gap** moves the body along the fixed face’s outward normal. **Twist** rotates the body about that normal through the aligned face centers. Both inputs accept named parameters.
3. Choose **Preview**, then **Apply**. The bodies remain separate. The alignment follows both face references when their upstream geometry changes.

## Align a shaft with a bore

1. Search for **Align Circular Edges** with Command-K, or open that mode in **Move / Rotate**. Choose the moving body, then pick one of its circular rims and a fixed rim on another body. The rim menus show diameters and include eligible rims on hidden bodies.
2. Check the arrows for both axes. Use **Same Direction** or **Opposed** to orient the moving body. **Axial Offset** moves its rim center along the fixed arrow. **Twist** rotates it around that axis. Both fields accept named parameters.
3. **Preview** and **Apply**. The feature keeps both rim references and rebuilds the moving body when either input changes.

## Shell an enclosure

1. Choose **Model → Shell** on a rectangular, rounded rectangular, circular, or obround prism without internal openings. Shell also accepts tapered rectangular or rounded rectangular blanks and circular tapers with coaxial caps. To make a tapered enclosure with rounded corners, use **Draft Faces → Select All Walls** on a rounded rectangle extrusion. A two-section **Loft** works when each corresponding rounded corner keeps the same axis. Moved and imported STEP bodies can supply these shapes.
2. Choose an eligible face in **Opening** or use the adjacent cursor button to pick it in the viewport. An original extrusion lists **Start Cap** and **End Cap**. Other solids list eligible faces and their areas. **Wall Thickness** is measured perpendicular to the exterior wall, even on a taper. By default the floor uses the same value. Turn on **Independent Floor Thickness** to set a different **Floor Thickness**. Both fields accept named parameters.
3. Choose **Preview**, then **Look at Opening** to face the cavity. Check **Stock Depth**, **Cavity Depth**, and the remaining material volume before **Apply**. The shell keeps the outside dimensions and target body identity. You can use the cavity floor as the support for a later feature such as Hole.

## Extrude or cut to a face

1. Choose **To Face** in Extrude's **Extent** or Cut's **Depth**. Set the sweep direction to **Normal** or **Reverse**.
2. Choose **Pick End Face** and click a planar face. Use **Choose Face** to select a face by body, including a hidden body. The sweep ends on the full plane of that face, including beyond its trimmed edges.
3. Preview and apply the feature. Moving the end face through an upstream edit changes the sweep automatically. For rectangular and circular patterns, each copy ends on that same plane. If a copy cannot reach the plane across its whole profile, MacCad identifies its column and row or circular instance and keeps the last valid preview.

## Start an extrusion or cut on an offset plane

1. In **Extrude** or **Cut**, set **Start** to **Offset Plane**. Enter a signed **Start Offset** or a named parameter. Positive values follow the sketch normal. The amber outline shows the shifted start.
2. Choose **Direction** and set the extent. A fixed **Symmetric** extrusion centers its total depth on the shifted plane. **To Face** measures travel from that plane. A one-direction **Through All** cut starts there and continues through the target on the selected side.
3. **Preview** and **Apply**. Edit the extrusion to move its start while keeping the sketch available to other features.

## Extrude a thin wall from a sketch path

1. Finish a sketch with one connected path of lines and tangent arcs, or a single circle. The path can be open or closed. Mark guides as construction.
2. Open **Extrude** or **Cut** and choose **Thin Wall** in **Cross Section**. You can also search for **Thin Extrude** from Command Search. Set **Wall Thickness** to the total width centered on the path. It accepts a length or a named parameter. Line corners are mitered.
3. Set the direction and extent, then choose **Preview** and **Apply**. Use **Edit Feature** to change the thickness or **Edit Path** to revise the sketch. A thickness that collapses the section keeps the previous preview visible.

## Fillet with two endpoint radii

1. Open **Fillet**, choose **Variable Radius** in **Method**, and select a straight edge or arc. The blend follows the entire open tangent chain of straight edges and arcs.
2. Enter **Start Radius** and **End Radius**. Both accept named length parameters. The radius changes with distance along the chain. Check the **Start** and **End** labels on the input solid, then use **Swap Ends** to reverse the taper.
3. **Preview** and **Apply**. Use **Show Inputs** to see the original geometry or **Edit Feature** to revise the saved radii. If an edit changes the endpoints, inspect the current ends before accepting a replacement.

Open **Blueprint** to see the radius callout on the blend during Preview or when the saved Fillet is selected. This works for both constant-radius and variable-radius fillets.

## Chamfer with two distances or an angle

1. Open **Chamfer** and select one or more edges on the same planar face. Choose **Two Distances** or **Distance and Angle** and pick from the eligible reference faces.
2. Enter the setback on the reference face. Then enter either the setback on the other side of each edge or the bevel angle measured from the reference face. The values accept named parameters.
3. Choose **Preview** to check the bevel, then **Apply**. The feature retains the edges and reference face for later editing and replay.

In **Blueprint**, the callout shows the chamfer dimensions on a visible bevel face during Preview or when the saved feature is selected. When there are two setbacks, the first is on the reference face. The angle in **Distance and Angle** mode is measured from that same face.

## Draft solid walls

1. Select a body and choose **Model → Draft Faces**. Use **Pick Neutral Face** to click the planar face that stays fixed, or select it from **Choose Face**.
2. Choose **Pick Walls**, click the walls you want to taper, then choose **Done Picking Walls**. Open **Choose Walls** to select individual faces by name. Use **Select All Walls** beside the selection count to taper the whole perimeter, including the tangent sides and corners of a rounded enclosure. A wall must meet the neutral face and be planar or cylindrical along the pull direction.
3. Enter a signed **Draft angle** in degrees or use a named angle parameter. A positive angle narrows the body away from the neutral face, and a negative angle widens it. **Preview** the taper, then **Apply**. Edit **Draft Faces** in the feature history to revisit the angle and face selections.

## Offset a sketch plane

1. Start a sketch on a datum, planar face, or construction plane, or edit an existing sketch. In **Plane offset**, enter a signed length or a named parameter expression. Positive offsets follow the displayed normal.
2. Press Return to place the draft at that offset. Switch to **Solid** to see the shifted outline against the committed geometry. Return to **Sketch** to continue editing.
3. Choose **Finish Sketch** to apply the offset and rebuild downstream features. A face-supported sketch follows edits to its support. A named offset also follows edits in **Parameters**.

## Sketch halfway between two faces

1. Choose **Pick Sketch Plane → Midplane**, or search for **Sketch on Midplane** with Command-K. Pick two parallel faces from the same body or from different bodies. Use the body and face menus to select faces that are hidden from the current view.
2. Confirm the face separation and the plane in the viewport, then choose **Open Sketch**. The first face sets the initial normal, and the sketch follows the midpoint as its faces move.
3. Select the sketch and choose **Replace Midplane Faces** to change either support. If a support is lost, **Replace Reference** opens the same picker. **Finish Sketch** saves the new references and keeps the existing sketch dimensions.

## Sketch at an angle

1. Choose **Pick Sketch Plane → At Angle** or search for **Sketch at Angle** with Command-K. Pick a planar face and a straight boundary edge. The **Hinge edge** menu lists the edges that can support the plane.
2. Enter a signed angle from −180° to 180° or use a named angle parameter. The arrow shows the positive hinge axis for the right-hand rule. At 0°, the sketch lies on the reference face. Choose **Open Sketch**, then **Finish Sketch** to save it.
3. Select **Edit Angled Plane** to change the angle or either reference. Use **Replace Reference** after a support is lost. **Finish Sketch** keeps the existing sketch dimensions on the new plane.

## Sketch through three vertices

1. Choose **Pick Sketch Plane → Through Three Vertices**, or search for **Sketch Through Three Vertices** with Command-K. Click solid corners or choose a body and vertex for each slot. The first vertex is the sketch origin, the second sets +X, and the third lies on the +Y side.
2. Choose **Look at Plane** to check the preview, then **Open Sketch**. Use **Plane offset** in the sketch editor for a signed distance or a named length expression. Choose **Finish Sketch** to save the plane and profile together.
3. The sketch and any features built from it follow upstream changes to the selected vertices. Use **Edit Plane Vertices** to change a corner or **Replace Reference** if a corner becomes unavailable.

## Repeat curves in a sketch

1. Select whole curves in Sketch and choose **Pattern** in the sketch toolbar. Choose **Rectangular** or **Circular**, or open either layout directly through Command-K. You can repeat profile and construction curves together.
2. For **Rectangular**, set the columns, rows, and signed X and Y spacing. For **Circular**, set the instance count, center, and signed sweep. Enter center coordinates or use **Pick Center** on the sketch. A full turn spaces the copies evenly, and a partial turn places the last copy at the entered angle. Counts include the original. All fields accept named expressions.
3. Choose **Preview**, then **Apply Pattern**. **Finish Sketch** rebuilds features that use the profile. Edit the original curves to update the copies, or choose the pattern under **Sketch Patterns** to change its placement. **Make Independent** releases the copies for direct editing. **Remove Pattern** removes the copies and keeps the original curves.

## Rotate curves in a sketch

1. In **Sketch → Select**, select the whole curves you want to turn. Choose **Rotate** in the sketch toolbar or find **Rotate Sketch Curves** with Command-K.
2. Enter the angle and pivot coordinates, or choose **Pick Pivot** and click a point in the sketch. Positive angles turn counterclockwise. A horizontal or vertical constraint limits the turn to multiples of 90°.
3. Choose **Preview** to compare the original and proposed positions. Choose **Apply Rotation**, then **Finish Sketch** to rebuild the part. The rotated curves keep their identities, and fixed-point expressions follow the rotated coordinate axes.

## Loft between sketches

1. Draw one rectangle, rounded rectangle, or circle on each of two to eight separate parallel sketch planes. Align rectangle sides and use the same corner style for every rectangular section. Circles can connect to either corner style, including a round inlet on a rounded rectangular duct. The size, center, and corner radius can change at each plane.
2. Choose **Model → Loft**. Pick the sketches in spatial order from either end. Use **Add Section** to insert a station. The inspector shows each section's dimensions and signed distance from the first plane. **Look at Section** faces the focused sketch. Use **Sort by Plane** to correct the order or **Reverse Order** to swap the ends.
3. Choose **New Body** for a separate solid, **Join** to add a tapered feature, or **Cut** to remove a tapered volume. For Join and Cut, choose a **Target** with material overlapping the loft. **Preview** shows the added or removed volume. **Apply** keeps the target’s identity. To revise the result, edit the source sketches or choose **Edit Feature** on the Loft. A New Body loft also supports sketches on either end face.

Turn on **Hollow Loft** for an open transition or duct. Enter a **Wall Thickness** or a named length parameter. The thickness is measured inward in each sketch plane. For rounded sections, the inset also reduces the inside corner radius. If an opening or inside corner collapses, the inspector identifies that section and keeps the last valid preview while you adjust the thickness.

## Sweep a solid, tube, or duct

1. Draw an open route or closed loop from lines, arcs, or splines. Select the path sketch and choose **Sketch Normal to Path**. Pick the first segment and its **Start** or **End**, then choose **Open Sketch**. Draw one circle, rectangle, or rounded rectangle centered at the sketch origin and finish the sketch. Leave room around the inside of each bend. Each circular path arc must turn less than 180°.
2. Choose **Model → Sweep**. A section created with **Sketch Normal to Path** fills in its path and starting segment. For other section sketches, choose the **Path sketch** and **Start segment**. **Connected Path** traces up to 16 tangent segments and identifies a closed loop. **Look at Section** faces the cross-section at the start.
3. Choose **New Body** for a separate solid, **Join** to add material along the route, or **Cut** to mill a groove or channel. For Join and Cut, choose the **Target** body by name or pick it in the viewport. The preview reports the added or removed volume. Apply keeps the target's identity, and the result follows edits to both sketches.
4. For a hollow section, turn on **Hollow tube** or **Hollow duct** and enter a wall thickness or named length parameter. A rounded duct also needs room for its inside corner radius. An open route has open ends. A closed route has a continuous enclosed passage that you can inspect in **Section** view. Use **Retrace** in **Edit Feature** to include newly connected segments.

If a section loses its endpoint, select it in the navigator and choose **Replace Reference**. Pick another earlier path segment, then use **Open Sketch** and **Finish Sketch** to keep the existing section geometry on the new plane.

In a path-normal sketch, **Dimensioned Rectangle** and **Rounded Rectangle** default to **Center** at the origin. Bind width, height, and corner radius to their own parameters. Resizing keeps the section on the route.

On a line, arc, or spline, choose **From Start** or **From End** in **Position** to place the sketch a measured distance along the curve. Enter a length or named length expression. Use **Edit Path Position** on the feature to change it later. **Single Segment** sweeps from the station to the opposite endpoint. **Connected Path** follows the rest of an open route or returns to the station around a complete closed loop. The Sweep inspector shows whether the route is closed. If a source edit breaks a saved loop, use **Retrace** after repairing the path or choose the new route explicitly.

For a circular route, draw one circle and choose **Sketch Normal to Path**. In **Position**, choose a quarter-turn preset or **Custom**. Enter a signed angle from −360° to 360° or a named angle expression. Positive angles run counterclockwise from the path sketch’s local +X axis. The section follows the circle as its center and radius change. Use **Edit Path Position** on the section sketch to change its bearing. In **Sweep**, the circle uses the entire loop automatically.

## Model, inspect, and exchange

Select a body and use **Appearance** in its inspector to choose **Plastic**, **Steel**, or **Aluminum**. **Default** restores the original model or imported color. The shaded finish stays with the body after geometry edits and reopening. Use Mass Properties to enter a density separately.

- Use **Model** to revolve a sketch around a construction line, combine active bodies, finish edges, or move and rotate a body. Choose the result mode and target in the inspector, then preview and apply. Drag across a numeric modeling value or its adjacent arrows to scrub it. Click the value to type. Option makes fine steps on dimensions and angles. Shift makes coarse steps on dimensions, angles, and counts. Once a preview is active, later edits update it automatically. Use **Show Inputs** in hole and edge commands to return to picking the original geometry.
- Select a committed feature to see its modeling parameters in the inspector. Drag a highlighted value to preview a change, or click the value to edit it directly. Apply records one feature edit, and Escape cancels the preview. To change the result mode of an Extrude, Revolve, or Sweep, choose **Edit Feature** and change **Result**. Join and Cut update the selected target. The downstream review identifies any later feature that uses a body made unavailable by the change. Switching back to **New Body** restores matching bodies and their references, including after reopening.
- Type arithmetic directly into sketch and modeling dimensions. For example, `1 in / 2 - 4 mm` gives 8.7 mm, `360 deg / 8` gives 45°, and `(6 + 2) / 2` gives a pattern count of 4. A length with no unit uses the document units. To give a fraction its own unit, type `(1 / 8) in`. A committed feature stores the evaluated value.
- Choose **Model → Parameters…** to define a named length, angle, or number. Use a name in a driving sketch dimension or modeling field. For example, define `stock_width` as `60 mm`, use it for the width of a dimensioned rectangle, and enter `stock_width / 6` as the extrusion distance. Drag a value in the parameter ledger to start a live preview, or click it to edit the exact expression. Option makes fine steps and Shift makes coarse steps. Adjusting a computed value adds an offset while keeping its named references. After typing an expression, choose **Preview**, then switch between **Current** and **Proposed** to compare the solid. **Apply** commits the changes in one undo step, and **Cancel** restores the committed geometry.
- Click a parameter name to rename it. **Apply** updates its references throughout the document in one undo step. Click the link count beside a parameter to see dependent parameters, features with linked formulas, and later features that use their results.
- A feature with several output bodies reports their total volume in Preview and after Apply. Expand **Result bodies** to see each volume. Select a body in the navigator to inspect its dimensions. A command that edits one body asks you to choose a target when the selected feature has several outputs.
- New and changed bodies appear amber in shaded and Blueprint previews. If a command changes a hidden body, its result appears temporarily in Preview. The inspector reports how many bodies the command removes.
- Click a visible sketch outline to select it. In **Extrude**, **Cut**, or **Revolve**, click an outline to choose that profile. In **Revolve**, the selected profile's amber construction lines can also be picked as the axis.
- Choose **Edit Profile** beside the profile selector to revise a sketch while drafting an **Extrude**, **Cut**, or **Revolve**. **Cancel Sketch** restores the operation and its valid preview. **Finish Sketch** saves the sketch and returns to the same operation settings. Choose **Preview** to evaluate the revised geometry.
- Click the cursor button beside **Target** to pick the body to modify. In Boolean, **Pick Tools** selects the other bodies. The target is blue and the tools are amber. The menus can also assign named hidden bodies. In Section view, clicking a cut surface in body-picking mode selects the body it came from.
- An invalid number or selection is marked in the inspector. If a new input or solid fails, MacCad keeps the last successful preview visible and labels it **Previous preview**. **Apply** becomes available again after the current inputs produce a valid solid. A rejected sketch constraint highlights its dimension and affected geometry while keeping the last solved shape.
- If an edit, suppression, or deletion affects later features, use **Current** and **Proposed** to compare the geometry. The review lists the affected features and reasons. Choose **Back to Sketch**, **Back to Command**, or **Back to Parameters** to revise an open draft, **Keep Edit** to commit, or **Cancel Change** to discard it.
- Press **Command-K** to find a CAD command by name or by terms such as “bevel” and “drill.” The feature trail in the viewport opens the contributing features in the inspector.
- Use **View → Show Tangent Edges** to show smooth joins on fillets and sweeps. The viewport shows those joins automatically when a tool asks you to pick an edge. Periodic surface seams stay hidden.
- Press **Command-F** to filter the navigator by feature or body name, feature type, or state. Filtering leaves the selection and viewport visibility in place. Use the clear button to restore the full list.
- Choose **By Assembly** above the body list after importing a STEP assembly. Expand or collapse source assemblies and subassemblies, search by branch name, or use the scope button beside a group to isolate its visible bodies. Repeated imports stay in separate groups. Older packages show numbered groups where source names were unavailable.
- Use the eye menu beside **Bodies** to show or hide all bodies, or only the bodies matching the navigator filter. In **By Assembly**, use a group’s eye menu to change its descendants. With a filter, the group menu affects only matching descendants. Each action is one undo step and is saved with the part.
- Expand **References** in a feature inspector to follow its sketch, target, tool or support, or to open a feature that uses its result. A missing producer is shown as **Deleted feature**. In a body inspector, **Latest feature** opens the feature that produced the active body version.
- Choose **Blueprint** beside **Section** in the Solid viewport, or pull inward with two fingers from the right edge, to compare shaded geometry with orthographic, depth-tested Blueprint linework. A checkmark shows the comparison is active. Both panes share orientation and focus-plane scale. The shaded pane follows the **Projection** setting. Blueprint traces the visible outline of smooth parts and openings as you orbit. Select a Hole, Fillet, or Draft Faces feature to see its dimension beside the visible opening, blend, or tapered wall. Draft Faces also shows the signed angle in Preview. Fillet and Draft Faces callouts follow their visible faces through Move / Rotate and later modeling operations that preserve those faces. With the viewport focused, **Tab** toggles the feature trail.
- With **Blueprint** open, click a circular rim, trimmed arc, or cylindrical wall to show its exact diameter beside the selected geometry. The callout follows visible geometry in the Blueprint pane and uses the current document units.
- Choose **Callouts → Pin Selected Callout** to keep a diameter, hole pattern, or finish visible when you select something else. Pins follow visible, verified geometry in the current document window. Use **Remove Pin** or **Clear Callout Pins** in the same menu.
- Choose **Dimensions** in Blueprint to read the world-axis bounds of a selected visible body or of all visible bodies. Use **Fit Dimensions in Blueprint** to see extension lines in a standard view such as Top or Front. Clipped views show the exact values in a compact readout, and Isometric shows all three axes. Dimensions resume when Section closes.
- Select a visible body and choose **Isolate Selection** in its inspector or the **View** menu to inspect it on its own. **Exit Isolation** restores the previous framing. Isolation affects the viewport only and pauses while a modeling or sketch editor is open. **All Visible** export uses the document’s saved visibility.
- Choose **Section** to look inside a solid. Select the XY, XZ, or YZ plane and drag its position slider or enter an exact offset. For a rotated part, select a planar face, open **Section**, and choose **Align to Selected Face**. Enter a positive **Depth from face** to move the cut inward. The plane stays at its chosen position if you change the selection. When the field rounds the value, Section shows the difference. Choose **Use Shown** to move the plane to the displayed value. Flip the kept side or use **Look at Section** for a straight-on view. Expand **Body areas** to compare the exact areas, highlight a cut, or frame it with **Look at Cut**. With the divider enabled, the uncut part stays visible on the left.
- Open **Measure** with the ruler button or search for Measure in the Command-K palette. Choose **Length**, **Diameter**, **Area**, **Volume**, or **Distance** to filter picks, or leave it on **Automatic**. In **Diameter**, use **Edge** for a circular rim or arc, or **Face** for a cylindrical wall. This also works on analytic geometry in imported STEP parts. For distance, Shift-click the second vertex. The viewport shows the measured span, and the inspector reports its distance and signed X, Y, and Z differences in the current document units.
- Choose **Angle** in **Measure**, or search for **Measure Angle** with Command-K. Choose **Planar Faces** or **Straight Edges** and Shift-click the second item in the viewport. Faces report the angle between their outward normals and its supplement. Edges report the smaller angle between their supporting lines. Both readings use degrees and work across bodies.
- Choose **Wall Thickness** in **Measure** or search for **Measure Wall Thickness** with Command-K. Click a point on a planar, cylindrical, or conical face. MacCad measures along the inward normal to where the material first ends, and marks both points in the viewport. Click elsewhere on the same face to check how the thickness changes around cavities or pockets. Use **Section** to expose interior walls.
- In **Distance**, choose **Faces** to measure the smallest gap between two trimmed faces. Shift-click the second face in the viewport, or select both through the subshape list when they are on the same body. The reading uses the closest points on the actual faces, so two disjoint faces in the same plane can have a positive gap. Search for **Measure Face Distance** to open this mode directly.
- In **Distance**, choose **Edges** or search for **Measure Edge Distance** with Command-K. Select a straight or curved edge and Shift-click another on either body. The viewport marks the closest points on the trimmed edges. The inspector shows their minimum gap and signed world-axis differences.
- Choose **Edge and Face** in **Distance**, or search for **Measure Edge to Face**. Select an edge and Shift-click a face, or start with a selected face. The closest-point span uses their trimmed geometry, with signed differences in pick order.
- Choose **Vertex and Edge** in **Distance**, or search for **Measure Vertex to Edge**. Select a corner and Shift-click an edge, or start with a selected edge. MacCad measures to the nearest point on the selected edge, including its endpoint when the supporting line or arc extends past the trim.
- Choose **Vertex and Face** in **Distance**, or search for **Measure Vertex to Face**. Select a corner and Shift-click the face, or start from a selected face. When the closest point on the supporting surface falls outside the face or inside an opening, the span ends at the trimmed boundary.
- In **Distance**, choose **Circle Centers** or search for **Measure Center Distance** with Command-K. Click a hole rim or circular arc, then Shift-click another, even on a different body. Crosshairs mark the centers of the supporting circles. The inspector gives the center spacing and signed world-axis differences in the current units.
- Choose **Pitch Circle** in Measure or search for **Measure Pitch Circle** with Command-K. Click one hole rim and Shift-click two more at the same depth to see the pitch circle diameter and center. Spread the picks around the circle for a stable reading. Shift-click additional rims to verify them or remove a rim from the inspector. The tool works on modeled solids and imported STEP geometry with circular rims.
- Choose **Mass Properties** in **Measure** to find a body’s volume, total surface area, and center of mass. Select a body in the viewport or from the named menu. Enter a uniform density in kg/m³ to calculate mass and reveal the inertia tensor about the center of mass, aligned with world X, Y, and Z. Density is an inspection input for the window.
- Choose **Interference** in **Measure**, or find **Check Interference** with Command-K. Select two named bodies from the menus, or click one body in the viewport and Shift-click the other. MacCad reports the minimum clearance, contact within the modeling tolerance, or shared solid volume. **Fit Pair** frames the visible bodies in the pair. The viewport shows a closest-point span for clearance and red outlines for the shared volume when both bodies are visible. The check leaves the part history intact.
- Distance endpoints stay selected when unrelated bodies change. Hiding or replacing an endpoint’s geometry drops that endpoint so you can pick a new one.
- Use **Replace Reference** on a blocked face sketch or Hole. Choose an earlier body and pick a planar face in the viewport or inspector. Compare the saved plane with the candidate’s plane, area, and centroid. **Look at Face** frames the selection from its outward side. A face sketch can also move to a datum. The replacement keeps the existing local dimensions and can be undone as one edit.
- Use **Replace Reference** on a blocked Fillet or Chamfer. Inspect a candidate with the scope button in the edge list or Option-click it in the viewport. MacCad highlights it and shows its exact length and centroid. Use **Fit Edge** to frame it, then **Use as Replacement** to fill the active slot. Preview and apply the repair as one edit.
- When a chain of features is blocked, use **Why Blocked** to follow the affected input to an earlier feature. The trail can lead to a suppressed sketch or the operation that consumed a required body version. **Downstream Features** shows the direct causes you would get by keeping a proposed edit.
- Select a feature and choose **Move in History…** to change its position. The destination list respects its inputs and dependents. **Preview Move** lets you compare Current and Proposed and see any new conflicts before applying the move as one undoable edit.
- Select a feature and choose **Insert Before…** to sketch or model using the part at that point in history. **Continue Body History** passes an updated body to its next consuming feature. Use **Fit Continued Geometry** to frame that feature in Current and Proposed before committing the insertion. A rigid Move / Rotate carries the original edge and face references with the body.
- If Fillet or Chamfer needs more edges from a tangent contour, Preview marks the missing edges in the list. Choose **Add Tangent Edges** to add the exact continuation to your selection, then review the preview before applying.
- For a constant-radius Fillet or any Chamfer, choose **Add Face Edges → Outer Perimeter** to select a planar face’s outer edges in one step. **All Boundary Loops** also includes hole rims and other openings. Click the face in the viewport or choose it by name. MacCad adds the edges to your current selection so you can review or remove individual edges before Preview.
- When a body shows its last valid geometry after a failed operation, the navigator shows **Upstream of** with the feature name. Click the label to open that feature’s inspector.
- **File → Open** (**Command-O**) accepts both `.maccad` packages and STEP files. **File → Open STEP** and Finder **Open With → MacCad** also open STEP in a new untitled document. **Import STEP** adds solids to the current document as one undoable feature. **Cancel Import** stops a pending import. Partial imports name the skipped items, including external references, and require confirmation.
- In the export dialog, choose **All Visible**, choose **Isolated Bodies** when isolation is active, or use **Choose Bodies** to check individual bodies, including hidden ones. Filter the checklist by body name, assembly branch, or visibility. Use **Select Shown** or **Clear Shown** to change matching rows and **Selected only** to review the checklist. The summary shows the export count, hidden count, and B-rep volume. STEP preserves supported names and uniform colors. STL records coordinates in millimeters.
- If the saved file changes externally, MacCad offers **Save a Copy**, **Reload**, or **Cancel**. The **Recover Unsaved Documents** menu offers committed snapshots from interrupted sessions.

![Split viewport showing a shaded flange on the left and its hatched section with the cutting plane controls on the right](docs/screenshots/section-view.jpg)

[Phase 3 acceptance evidence](Tests/Acceptance/Phase-3.md)

## Create a shop drawing

1. Select a solid and choose **Shop Drawing…** in its inspector, or use **File → Shop Drawing…**. Choose the source in the **Body** menu.
2. Choose the **Section plane** (**XY**, **XZ**, or **YZ**). Use **Percentage** to follow the body bounds or **World Coordinate** to hold the cut at an exact X, Y, or Z position. Enter the coordinate in document units and press Return. **Reverse View** flips the looking direction. The sheet shows Top, Front, Right, and Section A–A at one scale. The cut-line arrows in Front or Right mark the chosen direction. Extension lines on Top and Right show the overall sizes in the document’s display units.
3. Turn on **Center Marks** to mark each verified opening that faces an orthographic view and has a visible rim. Turn on **Bolt Circles** to draw a pitch centerline for circular patterns with at least two visible openings in that view. Use **Hole Dimensions… → Add Dimension** to locate a center from the left or bottom body bound or to measure center spacing. Pick Top, Front, or Right and click the centers on the preview. A spacing dimension marks the first and second centers and draws their span. Use the named menus when centers overlap. **Done** returns to the sheet with numbered marks and the current dimensions.
4. Choose **Save Layout**, then save the MacCad part to keep the body-specific settings. Reopen **Shop Drawing…** to restore the layout. After you commit a model edit, the window refreshes the views, section, and dimensions.
5. Choose **Export PDF…**. If a body or required Hole result is unavailable, repair the feature or choose a different body. If a referenced center is missing or fully covered, open **Hole Dimensions…** to repair or remove its dimension. Uncovering a rim also restores its saved dimension.

Use **Cancel Export** while MacCad is preparing the PDF. An earlier file stays intact until the new sheet is installed. MacCad reports the destination when the export finishes.

Use **Paper** to choose A3 or A4 landscape, and **Scale** to choose **Automatic** fit or a fixed print ratio. MacCad shows a fit preview and disables export if the selected ratio exceeds the page. Print at actual size to preserve the PDF ratio.

Use **Title Block…** to add the part number, drawing revision, or material. Choose **Apply** to update the sheet and **Save Layout** to keep the entries with that body. The model revision shown in the header continues to track the geometry.

Turn on **Hidden Edges** to show concealed edges as dashed lines in Top, Front, and Right. This can show the floor of a blind hole in a side view. **Save Layout** keeps the setting with the selected body.

![MacCad shop drawing of a six-hole countersunk bolt circle with Top, Front, and Right views, a hatched section, and a hole callout](docs/screenshots/bolt-circle-shop-drawing.jpg)

## Release qualification

The hosted tests use the Debug app. The Release candidate retains Hardened Runtime and uses one signing team for the app and all bundled libraries. Build a runnable internal candidate with an authorized Apple Development identity.

```sh
MACCAD_DEVELOPMENT_ID="Apple Development: Your Name (TEAMID)" Scripts/release-candidate.sh
Scripts/qualify-release.sh /path/to/MacCad.app
```

The first script reports the internal candidate directory. It contains the application, its archive, the build and dependency inventory, the corresponding OCCT source archive, and SHA-256 checksums. The second script records launch, part recompute, assembly import, cancel acknowledgment, and presented-frame timings against the fixed fixtures.

The distribution path uses the release owner's Developer ID Application identity and notarization profile. Before distribution, retain the OCCT redistribution record with the candidate and complete the reference-hardware and clean-Mac checks. [Phase 4 release evidence](Tests/Acceptance/Phase-4.md) · [OCCT distribution guidance](https://github.com/Open-Cascade-SAS/OCCT/discussions/1748)

See [SPEC.md](SPEC.md) for the product contract and [PLAN.md](PLAN.md) for the implementation milestones.
