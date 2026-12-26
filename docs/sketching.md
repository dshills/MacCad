# Sketching

[MacCad README](../README.md)

## Draw a 3D sketch

Open [Bellini](../Examples/collections/products.md#258-bellini-espresso-machine) and edit **Walnut grip · Spine** in History. Each number marks a station. The orange marker shows which station you are editing. Set station 3 to **[121, −99, 145] mm**. Apply to see the handle bow upward between its ferrules.

To make a route from scratch, choose **Model → 3D Sketch…** in the Solid workspace.

1. Drag the background to orbit. Pick **XY**, **XZ** or **YZ** to move a station in that plane. Orbit again if you are looking across the plane edge-on. Enter XYZ below **Position** for precise placement in the component’s coordinates.
2. Press **+** to insert a station after the selected one. The first station anchors the path. Each following station can constrain its incoming segment to an axis or plane. From station 3, **Parallel** and **Perpendicular** use the preceding segment. **Length** sets the straight chord between points. Check **Solved** for the resulting coordinates.
3. Turn **Smooth** on for a cubic Hermite curve. **Set tangent** specifies the tangent vector at that point. With Smooth off, straight segments connect the stations. Use **Close loop** to join the ends without repeating the first point. A path takes 2–64 stations and a loop needs at least three.
4. Choose **Apply**. Select a route to see its stations over the solid and use **Fit Selection** to center it. Reopen it from History to change the route and rebuild its [sweep or loft](solid-modeling.md#sweep-a-profile-along-a-3d-sketch).

## Dimension a tube route

[Open Savona](../Examples/collections/transport.md#259-savona-intercooler). Its two tubes use circular bends between straight runs. Pick **Primary route → Edit Feature**. The orange point marks the theoretical intersection of the two straight legs. The radius lines show where the actual bend starts and ends.

1. In **Model → 3D Sketch…**, turn **Smooth** off. Choose **XY**, **XZ** or **YZ** and press **Face plane**. Turn on **Snap** and pick a spacing to round both moving coordinates to that grid. **Isometric** restores an angled view.
2. At a corner, enable **Bend radius**. Set a radius larger than the outside radius of the tubing. **Use radius on all turns** copies that value to the other corners. Use **Close loop** for a continuous return, including the bend at the first station.
3. To match another leg, choose **Match reference length** and pick the leg in **Reference**. You can also set **Incoming** to **Parallel**, **Perpendicular** or **Angle** relative to any earlier leg. For Angle, the point position determines the turn plane and side. Enter the turn from the reference direction in degrees. The dimensions refer to the sharp intersections before rounding.
4. Expand **Bend schedule**. Each row gives the remaining straight length, the following turn angle and its arc length. The total is the geometric centerline length. It excludes material stretch, tooling compensation and end allowances.
5. Choose **Apply**, select the route and open **Model → Spatial Sweep & Loft…**. Choose **Pipe**, enter **Outside diameter** and **Wall**, then preview and apply. Zero wall makes a solid rod. If the route fails, check for missing radii, overlapping turns, legs too short for both tangent setbacks, or tube runs crossing one another.

[Inspect and change a bend through MCP](mcp.md#inspect-a-bent-tube).

### Plan a hose or cable cut

Can you make a line from 975 mm of stock? Open [259 Savona Intercooler](../Examples/collections/transport.md#259-savona-intercooler) and edit the first **Form tube** in History. This exercise uses the tube as an example route with illustrative limits.

1. Enable **Hose & cable cut plan**. Use an open **Pipe** profile. Set a positive wall for a hose or zero for a solid cable.
2. Set **Minimum bend radius** to 11 mm, **Straight at each end** to 20 mm and **Straight between bends** to 4 mm. The plan measures centerline radii and the usable straights between tangent points. Collinear guide stations share one straight. A run without bends needs room for both fittings.
3. Set **Service slack** to 10 mm and **Round cut up by** to 5 mm. Enable **Check available stock** and enter 975 mm. The 965.673 mm route needs 975.673 mm with slack. The rounded cut is **980 mm**, which exceeds the available stock by 5 mm.
4. Choose a row to highlight its location in yellow. To test a warning, raise the minimum radius to 12 mm. Pink bends fall below that limit. Restore 11 mm and apply. A warning lets you save the design while you work on a correction.
5. Edit **Primary route**, change the bend at station 2 from 11 to 13 mm and apply. Reopen **Form tube**. The larger arc shortens the two adjacent straights, bringing the centerline to 964.814 mm. The rounded cut now fits at **975 mm**. Choose **Copy CSV** for the nominal spans and stock calculation.

Use supplier dimensions for an actual project. Slack and rounding add to the cut length only. The model does not place a service loop or test moving clearances. Check the fitting depths, connector orientation and motion before cutting.

In MCP, add this complete settings object to [`maccad_spatial_loft`](mcp.md#inspect-a-bent-tube) with the document, revision and pipe feature ID.

```json
{"lineStock":{"minBendRadiusMM":11,"endStraightMM":20,"minStraightMM":4,"slackMM":10,"incrementMM":5,"stockMM":975}}
```

Send `preview:true` to try the settings. Inspect `linePlan.passed`, `spans`, `schedule`, `cutMM` and `remainingMM` within the plan, or read `linePlanCSV` in the response. A negative remainder is a shortage. Omit `stockMM` to skip the availability check or use zero for `incrementMM` to keep the exact length. Use `clearLineStock:true` alone with the identifiers to remove the plan.

### Drive a winding from a single station

Open [Volta](../Examples/collections/cooling.md#267-volta-induction-coil), recall **Volta** and return to Model. Edit **Winding**. Station 2 rotates station 1 by 90° around Z and rises 4 mm. Each following station repeats the construction from its predecessor. Change station 1 from **46, −46, 16** to **49, −49, 16**. All five turns widen while the top end stays 96 mm high.

The [numbered markers](../Examples/screenshots/267-route.png) show sharp station positions. The selected station is orange and its source is mint. When stations line up in **Face plane**, click repeatedly to cycle through them. Drag to move the selected one. Use the **Station** picker to reach any point shown as a small dot.

Choose a station after the first and change **Position**. Each link reads solved positions from earlier stations, so it follows their edits without forming a cycle.

- **Offset** adds XYZ distances to a source point. **Between** starts a fraction of the way from the source to a second point. Use 0.5 for the midpoint.
- **Mirror** reflects through a plane normal to X, Y or Z. **Rotate** turns about an axis using the right-hand rule. Place the plane or axis through the origin or another station.
- The XYZ fields and canvas drag change the offset after construction. **Zero offset** restores the exact construction. **Coordinates** detaches a station at its current position. Use this before adding an incoming chord constraint.

Expand **Tube layout** on a straight-leg route with all turns radiused. Click a station number to inspect its bend. **Feed** measures straight travel between tangent points and combines collinear legs. **Roll** measures the signed change of bending plane around the direction of travel. The first bend sets zero. **Bend** is the turn angle. **Copy layout as CSV** includes the centerline radius (CLR), cumulative developed length and final straight tail. Use these geometric values for layout. They exclude tooling offsets, material stretch and springback.

### Solve a 3D sketch

Open a copy of [Imola](../Examples/collections/transport.md#269-imola-front-wing). In Model, edit **Stay 01** in History. The stay bridges two separately shaped wing elements. Its silver strip follows a smooth three-station path.

![Imola's constrained flap stay with the first chord selected](../Examples/screenshots/269-constraints.png)

1. Choose **Constraints → #1 Distance**. Change **18** to **20 mm**. The dashed line measures the straight chord between stations 1 and 2. **#2 Equal length** makes the second chord follow. The curve itself is longer than the two chords together.
2. Select **#3 Surface pin** and **#4 Surface pin** in turn. Each locates one end on a different panel. The last constraint keeps the middle station at the first station’s X coordinate. The sketch remains **Fully constrained** as its shape changes. **Apply** rebuilds the strip.
3. To explore the remaining movement, remove the distance with the trash button. The stay keeps its shape until you drag station 2. Both ends stay pinned. **Cancel** discards the experiment.

To make your own constraint, select a station, choose a type and click **Add**. Set the numbered points in the card. For **Midpoint** or **Point on line**, A is the moving point and B and C define the line. To relate two segments, choose A → B and C → D. They can share an endpoint. **Coplanar** uses three noncollinear points to define a plane for the fourth.

To attach a station to an earlier [freeform surface](solid-modeling.md#shape-a-freeform-wing) in the same component, add **Fix position** and change **Target** from **Coordinates** to the surface. Set U and V from 0 to 1. **Offset** moves the point along the local surface normal in millimeters. A negative offset puts it on the opposite side.

The header counts independent movements of the whole sketch at this pose. The selected station shows how many directions it can move. Dragging respects the dimensions. A redundant constraint repeats a condition already met. If the solver reports a conflict, select the numbered rows and check their points and values before applying. A straight or folded linkage can have several solutions. Start it near the bend you want.

[Try the same edit through MCP](mcp.md#solve-and-release-a-flap-stay).

## Choose a precision profile

Choose a plane on the start page, or open **Sketch** and choose a plane in the modeling workspace. Open **Precision tools** or press **⌘K** and search for the command. Enter a [named dimension](solid-modeling.md#dimensions-and-parameters) in place of a number when several features should change together.

| I need… | Command | What to do with the sketch |
| --- | --- | --- |
| A curved rail or a row of markers | [Dimensioned Arc](#sketch-a-dimensioned-arc) | Use the open curve as a [Sweep guide](solid-modeling.md#sweep-around-a-half-turn-or-longer-bend) or [Path Pattern](solid-modeling.md#pattern-a-body-along-a-sketch-curve). |
| A curved adjustment hole | [Dimensioned Arc Slot](#sketch-a-dimensioned-arc-slot) | Set the radius to the centerline of the slot. Finish the sketch and **Cut** the closed outline. |
| A rotating vane or a rounded port | [Angled Rectangle](#rotate-a-rectangle-about-its-anchor) or [Angled Rounded Rectangle](#rotate-a-rounded-rectangle) | Choose **Center** to keep the midpoint in place, or **Lower left** to turn around a corner. Edit the width angle to change direction. |
| A milled pocket for a square-cornered tab | [Dogbone Pocket](#cut-a-dogbone-pocket) | Set the tab clearance in the nominal dimensions. Enter the cutter diameter to relieve all four corners. |
| Closely spaced mortises | [T-Bone Pocket](#cut-a-t-bone-pocket) | Keep a narrow web intact by putting the cutter reliefs on the other two walls. |
| A shaft with one or two flats | [Dimensioned D Shaft](#sketch-a-d-shaft-or-matching-bore) | **Extrude** the shaft. For the bore, increase both the radius and the center-to-flat distance by the desired gap. |
| A belt around two pulleys | [Dimensioned Belt Path](#sketch-a-belt-path) | Extrude a thin wall outside the tangent path to keep the belt against both pulleys. |
| A cover that lifts off two screws | [Dimensioned Keyhole](#sketch-a-keyhole-slot) | Size the round entry for the screw head and the narrow end for the shank. |
| A shaft and hub with a separate key | [Dimensioned Keyway](#sketch-a-keyed-shaft-or-bore) | Put the floor inside the circle on the shaft and beyond the circle for the hub cut. |
| A straight-sided drive with 4–16 teeth | [Dimensioned Splined Shaft](#sketch-a-splined-shaft-or-bore) | Match the count on both parts. [Check the fit](whats-new.md#fit-a-shaft-to-a-hub) after widening the mating recesses. |

For a smooth freeform guide, [draw a spline curve](#draw-and-edit-a-spline). For an involute tooth profile, finish editing the sketch and use [Spur Gear](solid-modeling.md#build-a-spur-gear) in Solid.

## Open and finish a sketch

Choose **File → Import Sketch DXF…** to turn an ASCII DXF profile into a regular sketch on the XY, XZ, or YZ datum. Use the file's units or choose the source units explicitly when the file lacks a usable declaration. MacCad opens lines, arcs, circles and zero-width 2D polylines with their original scale and local coordinates. Lightweight `LWPOLYLINE` and legacy `POLYLINE` paths both keep straight runs and bulged arcs editable. For older files, export the vertices on the XY plane, with no curve fitting, mesh flags or elevation. A closed path includes the segment from the last vertex back to the first. Edit the curves and choose **Finish Sketch** to commit them as one undoable change.

To send a cutting profile, select a finished sketch or leave the sketch editor open and choose **File → Export Sketch DXF…**. **All Contours** exports the non-construction outlines. If you selected whole curves in the sketch editor, **Selected Contours** exports the chosen outlines and expects each to be complete.

In **Profile**, choose a numbered region to export one bounded area, including its inner loops. The menu lists each region's size and the center of its bounding box in sketch coordinates. For two overlapping circles, you can export the lens as two analytic arcs. The original sketch stays editable. Choose the output units in the save panel. Export writes local XY coordinates at actual size and checks that the contours can form a solid profile. DXF output supports straight lines, circular arcs, and circles.

Local automation can import an editable sketch in a native preview or export a profile by sketch and region ID. [Sketch DXF through MCP](mcp.md#exchange-sketch-dxf)

Use **Command-1** for Sketch and **Command-2** for Solid, or use the workspace switch in the toolbar. Sketch resumes an open draft, edits a selected sketch, or starts on the selected planar face or datum. You can inspect the committed solid during a sketch edit and return to the same draft and framing. **Finish Sketch** applies the draft to the model.

In Sketch, **Escape** stops an in-progress solve and keeps the last accepted draft. When the solver is idle, Escape dismisses the current popover, exits the drawing tool, or clears the selection. Escape also returns to the draft when you are inspecting it from Solid. Use **Cancel Sketch** to discard the entire draft.

Use **Command-Z** and **Shift-Command-Z** or the Sketch toolbar to undo and redo accepted draft edits. Each continuous dimension scrub or point drag is one step. **Finish Sketch** commits the resulting draft as one document edit.

Choose **Finish & Model** to finish an unused sketch and open its Extrude task. A single closed profile opens a thickness preview. If the sketch has several regions, click one in the viewport or choose it by area in the **Region** list. For a face sketch, choose **Add Material** or **Remove Material** on the supporting body. Adjust the thickness and choose **Apply** to create the feature. **Cancel** keeps the finished sketch, and **Edit Sketch** returns to the same drawing.

For a sketch on a solid, choose **Sketch → Sketch on Face** or press **⌘K** and search for `Sketch on Face`. Click the surface, or select a flat face by direction in the inspector and press **Use Face**. If you already selected a suitable face, the sketch opens immediately. **Esc** cancels the picker. [See the face picker](getting-started.md#navigate-the-adaptive-workspace).

Use **Sketch → Pick Sketch Plane** to choose the support directly from the Solid viewport. Click an origin datum or a planar face. If the datum is edge-on or outside the view, choose **XY**, **XZ**, or **YZ** in the Sketch Plane inspector. A new face-supported sketch fits the selected face and shows its outline as a drawing reference, including any openings.

### Repair a midplane or angled sketch

1. Select the sketch in History and choose **Replace Reference**. For a midplane, choose the **First** and **Second** supports independently. They must be on separate, parallel planes. For an angled sketch, choose a planar face and a straight hinge edge on its boundary. The saved angle is already filled in, including any named parameter expression.
2. Choose **Preview Repair** to rebuild the sketch and its dependent features. Where the saved references can be recovered, dashed magenta marks the previous supports. Cyan marks the proposed supports in the preview. Use **Fit References** if a marker is off-screen.
3. Choose **Apply Repair** to keep the change as one Undo step. The sketch keeps its entities, constraints, and signed offset. If a dependent feature fails to rebuild, the inspector names it and keeps Apply unavailable. Use **Back to References** to try another choice after a successful preview, or **Edit Sketch** before previewing to adjust the profile as part of the repair.

Local MCP can drive the same repair preview using ordered midplane faces or a planar face and its verified straight hinge. [Repair a native reference](mcp.md#repair-a-native-reference)

## Place a sketch point

Choose **Point** in the Sketch toolbar and click to place a diamond marker. Snap to an endpoint or center for Coincident, or to a line midpoint for Midpoint. Press Escape to return to Select. In **Entities**, choose the point and use **Constrain → Fix Point** to give it editable X and Y coordinates. The coordinates accept named length parameters.

Finish a sketch containing just points to make a drill layout. Use it with **Hole from Sketch Plane** or **Hole → Placement → Sketch Centers**. The Hole feature controls the drilled diameter. Points can share a sketch with profile curves. The curves still define the solid outline and the DXF export.

## Draw profiles on the canvas

- **Line**. Click a start and an endpoint. Keep clicking to add joined segments from the last solved endpoint. Each segment takes one Sketch Undo step. Choose **New Line** or press Escape to start a separate run with Line still active.
- **Rectangle**. Drag between opposite corners or click each corner. For exact size, click the first corner, point toward the desired quadrant, enter **Width** and **Height**, and choose **Place** or press Return.
- **Circle**. Drag from the center to the rim or click both locations. For exact size, click the center and enter **Diameter** before placing the circle.
- **Slot**. Drag between its two cap centers or click the centers in order. Then click or drag away from the centerline to set the width. For exact size, enter **Slot width** and optionally **Center distance** before choosing **Place**.

The exact size fields accept the document’s units, explicit units such as `1 in`, or named length expressions. Those dimensions appear in the sketch ledger for later edits. Escape cancels a held placement without adding geometry. After a click, Escape or **New Start** clears the pending shape.

## Select, constrain, and edit geometry

Select whole curves to reveal the applicable Offset Outline, Mirror, Pattern, and Delete actions. Right-click the sketch canvas or press **Shift-F10** after clicking in it to open the same actions for the current selection. Delete uses the normal linked-geometry checks, and Sketch Undo restores the selection’s geometry and constraints.

Hold **Space** and drag, middle-drag, or right-drag to pan. Release to keep the new framing, or press Escape during the drag to restore it. Panning keeps a click-started shape and cancels an unfinished press-drag.

In Sketch **Select**, hover highlights the point or curve that a click will select. Grab a highlighted endpoint or center to move it. The point keeps its offset from the cursor throughout the drag. When independent points overlap, use **Entities** or click to cycle through the handles. Dragging at that location moves the selected handle.

Drag from empty sketch space to select whole curves. A left-to-right box takes curves fully inside it. A right-to-left box also takes curves that touch or cross it. Command-drag toggles the matching curves in the existing selection. Escape cancels the box. **Command-A** selects all sketch entities when the canvas has focus.

The sketch ledger shows the remaining degrees of freedom. Drag across a driving length, radius, angle, or fixed X or Y coordinate. The scalar dimensions also provide adjacent arrows. Option makes fine steps and Shift makes coarse steps. Click a dimension on the canvas to edit its value in the ledger. Return applies the value, and Escape restores the previous value while keeping the sketch open. A ring marks a point snap and a triangle marks a line midpoint. Snapping a new endpoint, rectangle corner, or circle center to an existing point adds Coincidence. Snapping it to a midpoint adds a Midpoint constraint so the new geometry follows the line as it changes. Select sketch geometry with a click or Shift-click, then choose **Constrain** from the canvas toolbar or the **Constraints** ledger. Use **Entities** to select the fixed **Origin** or expand a curve to choose its exact start, end, or center, even where points coincide. The plus buttons add points to the constraint selection. Driving dimensions start with the measured value of the selection. Tangency uses the supporting line or circle.

A staged snap follows its source if you change a driving dimension before finishing the new curve. The guide marker and preview move together.

Drag a linked dimension to add an adjustment to its existing expression. For example, increasing a radius linked to `corner_radius` by 2 mm leaves `corner_radius + 2 mm` in the field. Later changes to the named parameter still drive the radius. Dragging back to the start restores the original expression, and one Sketch Undo restores the dimension before the drag.

In **Select**, drag a driving dimension, fixed-point lock, or constraint label to a clear part of the canvas. Its leader follows the label, and clicking still opens the same driving field or constraint. After a drag, use the arrow keys to move that label in small steps, hold **Shift** for larger steps, or press **Home** to restore its automatic position. Press **Escape** during a drag to restore its previous position. The **Labels** menu beside **Fit** resets dimension or constraint labels as a group.

Automatic labels move around manually placed labels and the floating controls. When labels still overlap, the canvas reports **Crowded labels** and outlines the affected labels. The canvas shows up to 128 labels per group. The sketch ledger keeps the remaining dimensions and constraints available. Positions last for the open sketch session, including a temporary switch to Solid. Moving a label leaves the sketch geometry, document history, and exported sketch PNG unaltered.

### Measure reference dimensions

Select a line, circle, or arc to see its solved length or radius in the document’s units. Reference measurements appear in parentheses. Use **References** beside **Fit** to switch among selected geometry, all geometry, and hidden measurements. Construction curves and curves with a driving dimension of the same kind omit the corresponding reference label.

The labels let pointer gestures pass through to the canvas. Turn on **References → Position Reference Labels** to drag one, then use the arrow keys, **Shift**, **Home**, and **Escape** as with other sketch labels. Use **Labels → Reset Reference Labels** to restore the group. The labels retain their placement when their display is toggled during the same sketch session.

For a single selected editable curve, choose **Make Driving** beside its reference value. MacCad adds a length or radius constraint at the exact solved measurement. Use the normal driving field to change it or link it to a named parameter. **Sketch Undo** removes the new driving constraint and restores the reference label.

To let a point slide along another curve, select the point and Shift-click the whole line, arc, or circle. Choose **Constrain → Point on Curve**. The point follows edits to the guide and can slide as far as either endpoint of a line or arc. Use **Entities** to select the exact point or curve when handles overlap.

Select two points and choose **Horizontal Distance** or **Vertical Distance** in **Constrain** to drive their X or Y spacing independently. The value is the second point’s coordinate minus the first’s. For example, `-8 mm` in Horizontal Distance puts the second point 8 mm to the left of the first. Use the origin as the first point for a dimension from the sketch origin. Enter zero to align the points on that axis, or enter a named length parameter to adjust spacing later. Click the **X** or **Y** dimension on the canvas to edit it.

Select two endpoints or centers and the whole line that serves as the axis, using Shift-click to add to the selection. Choose **Symmetric** in **Constrain**. The points stay reflected across the line as you drag or dimension them. The axis continues past the line’s endpoints, so a construction segment can guide a wider layout. Click the symmetry mark to highlight the points and their axis.

In the Select tool, drag a point or center to move it within its existing constraints. If a feasible position is within one screen point of the pointer, the handle can move there. Otherwise it holds the last valid position.

Choose **Translate** and drag an endpoint, center, or standalone point to move its entire connected group by the same amount. Connected construction geometry and straight-line T-junctions travel with the profile. Length, radius, and other relative dimensions keep their values and expressions. Fixed points, an attachment to the origin, and linked geometry can block the move. Use the driving coordinates to reposition a fixed group.

Choose **Deform** and drag a point to resize a line sketch. Horizontal, vertical, and coincident relationships carry the drag to related points. Fixed coordinates and driving X/Y distances stay in force. For example, drag the top corner of a rectangle to change its height while its named width stays the same. Deform also keeps driving lengths on lines constrained horizontal or vertical. Use the dimension editor for arcs, circles, splines, angles, and other nonlinear relationships.

The original geometry is dashed while either tool shows the proposed shape. Hold **Option** to bypass placement snaps, or enable **Snap to grid** for regular increments. Release to check and accept the edit, or press **Escape** to discard the preview. A move that would merge points, collapse a line, change an existing closed profile's topology, or break a dependent feature leaves the sketch at its previous position. One **Sketch Undo** restores the entire accepted move.

Press **Delete** or choose **Delete Selected Curves** in the sketch ledger to remove the selection and its attached constraints. A deleted outline source or generated curve removes its linked offset group and any offsets based on it. The ledger shows the removal totals, and one Sketch Undo restores the edit. When a text field has focus, Delete edits the text and keeps the sketch selection.

Press **Command-C** to copy selected curves in Sketch Select. Open the destination sketch and press **Command-V**. Click to place the anchor, or enter exact X and Y coordinates and choose **Preview**. **Apply Paste** adds the curves and their internal constraints in one Sketch Undo step. Copies within the same document preserve dimension formulas. Copies between documents use the evaluated dimensions. Complete offset groups stay linked to their copied sources, while partial groups and projected geometry become independent.

If a named parameter changes between Copy and Paste in the same document, linked fixed points still land at the chosen placement. Later changes to the parameter continue to move the pasted geometry.

Paste checks for duplicate curves after resolving linked dimensions. You can paste a circle at an existing circle’s center when their resolved radii differ.

If the first coordinate preview lands entirely outside the canvas, MacCad brings it into view. Use **Fit** at any point during Paste to frame the preview together with the destination sketch.

To reposition existing geometry, select whole curves and choose **Move**. Enter signed X and Y displacements and preview the move. The inspector reports any changes in solid volume before you choose **Apply Move**. The curves keep their identities and internal constraints. Select every curve in an attached group or linked offset boundary so it can move together. A projection must be made independent before it can move.

### Preview a sketch relation

1. Select two points for **Coincident**, one or more lines for **Horizontal** or **Vertical**, or two lines for **Parallel** or **Perpendicular**. Select a line and a circular curve, or two circular curves, for **Tangent**.
2. Open **Constrain** and choose the matching relation. MacCad solves the proposal and shows changed curves over dashed originals. Check the remaining degrees of freedom. If the sketch drives a solid, use **Show Solid Preview** to inspect the rebuilt result.
3. Choose **Apply Constraint** to accept one sketch edit, or **Cancel** to keep the original sketch. **Finish Sketch** commits the rebuild. If the relation conflicts with existing constraints, removes a closed profile, or breaks a dependent feature, read the diagnostic and choose a different relation or selection.

### Snap while drawing

Hover near a visible point, midpoint, center, or intersection. For a tangent, start a **Line** outside a circle or arc and hover near its tangent contact. The marker and label show what the next click will use. Intersections and tangents place exact coordinates. Choose **Constrain → Tangent** afterward if you want the contact to follow later edits.

When the Line endpoint is nearly level with its start or directly above or below it, the canvas offers a **Horizontal** or **Vertical** guide. **Keep snap constraints** saves that relation and compatible point or midpoint attachments with the line in one Sketch Undo step. The option starts on for Line. Turn it off to place the same coordinates without saving those relations.

Turn on **Snap to grid** to snap to the displayed grid. Hold **Option** while drawing to place at the raw pointer position. If the canvas reports too many nearby curves for intersection or tangent inference, zoom in to narrow the search.

## Fully define a sketch

Open a copy of [First Plate](../Examples/01%20First%20Plate.maccad) and edit **Dimensioned Rectangle**. The plate starts at 60 × 40 mm. In the sketch ledger, remove the two **Length** constraints. The corners stay joined and the lower left stays at the origin. The other corners can move in two independent directions.

![First Plate with two free dimensions in the Fully Define preview](screenshots/sketch-definition.png)

1. Open **Constrain → Fully Define…**. **Handles** lists the coordinates you can drive. Arrows mark X and Y movement and dashed circles or arcs indicate a free radius. Several handles can move together. Click a row to highlight the relevant geometry.
2. In **Additions**, review the proposed 60 mm and 40 mm lengths. Choose **Apply Dimensions** to return to zero degrees of freedom. One Sketch Undo removes the entire proposal.
3. Change the new 60 mm length to **72 mm** and finish the sketch. The plate gets 20% wider while its height and thickness stay the same.

For a loose profile, keep **Infer geometric relations** on to join exact endpoints, align lines and spline handles, preserve smooth tangent joins and match common centers. Turn it off for dimensions alone. The solver keeps existing constraints and formulas, works on the source geometry of linked copies and verifies the finished sketch before offering the edit. It tries lengths and radii before signed X and Y offsets. Fully Define supports up to 128 source entities and 512 existing constraints. If the solver reaches its time limit, add a few dimensions yourself and try again.

When a new constraint fails, MacCad checks for a small conflicting set. Each reported set solves when any one member is removed. A timeout or an inconclusive check leaves the general solver message in place.

For automation, call `maccad_get_sketch` with `list` set to `freedom` or `suggestions`. Use `list: "conflict"` and a `trial` constraint definition to test an edit without saving it. Stage `maccad_edit_sketch_geometry` with `edits: [{"type":"fullyDefine"}]`. The proposal and edit both accept `inferRelations: false`. Use the returned `definedConstraintIDs` to drive the new dimensions. [Run the First Plate exercise](../Scripts/verify-sketch-definition.py) against a local MacCad executable.

## Export a sketch image

Select a solved sketch feature in the navigator or keep a settled sketch open in the editor. Choose **File → Export Sketch PNG…** or find it with Command-K. The 1800 × 1320 image fits the sketch and includes construction geometry and dimension labels on a light background. Selection, live tool guides, and solver controls stay in the editor.

## Draw a tangent arc

1. Choose **Arc** and snap the start to a line, arc, or spline endpoint. If it overlaps the origin or another handle, select the endpoint in **Entities** first. Then choose **Arc** and click **Start Tangent Arc at Selection**.
2. Turn on **Tangent Join** and move the pointer to preview the arc. Click the new endpoint off the tangent guide. The arc and its source share an endpoint and stay tangent during edits. Leave **Tangent Join** unchecked to place an ordinary three-point arc.
3. Click another endpoint position to continue with a tangent arc from the last accepted end. Snapping an end to existing geometry stops the chain. Choose **New Start** or press Escape to exit the current chain and keep its arcs.

For existing arcs with a Coincident join, select both arcs or their shared endpoints in **Select**, then choose **Constrain → Tangent at Join**.

## Draw and edit a spline

1. In Sketch, choose **Spline** from the floating toolbar or find it with **Command-K**. Click the start, the two control points, then the end. Snap the endpoints to existing curves to close a profile.
2. Switch to **Select** and click the spline to reveal its control handles. Drag a handle to shape the curve. Use the entity list to pick a control point for an exact fixed-point constraint.
3. Finish the sketch and preview an extrusion or revolution. Editing the spline later rebuilds the same solid. Save and reopen to continue editing the control points.

Use **Trim** to remove a spline span where it meets a line, circle, arc, or another spline. MacCad keeps the remaining curve and asks you to review any control-point constraints the trim would remove.

An accepted endpoint becomes the start of the next spline span. Place the two handles and new endpoint to continue. Turn on **Tangent Join** before placing the first handle to follow the outgoing tangent at the shared endpoint. If you edit the endpoint or source handle in the ledger while drawing, the preview and first handle marker follow the new tangent. If the edit collapses a staged handle, the next canvas click returns to the first-handle step at the same shared endpoint. Place the handle forward along the guide to continue. Snapping the endpoint to existing geometry ends the chain. **New Start** or Escape ends the current chain and keeps the accepted spans.

In **Select**, choose two joined curves or their shared endpoints and use **Constrain → Tangent at Join** to add the relation after drawing. The tangent is shared while each span keeps its own handles. The result can close an extruded profile or form a smooth Sweep path.

## Enter a precision profile

Opening a precision tool with **Command-K** focuses its first coordinate. Press **Return** in a numeric field to add the profile. If an input is invalid, MacCad marks the field and keeps it available for correction.

## Sketch a regular polygon

1. While editing a sketch, search for **Regular Polygon** with Command-K or open it under **Precision tools**. Choose 3 to 16 sides. Orient the first edge with **Flat Bottom** or the first corner with **Vertex Right** or **Vertex Angle**.
2. Enter the center and either an inscribed or circumscribed diameter. For an even-sided polygon, the inscribed diameter is the across-flats size. The center and diameter accept named length expressions.
3. Choose **Add Regular Polygon**. The profile uses ordinary sketch edges, and construction spokes keep the vertices at a common radius and angular spacing. Finish the sketch to use it in **Extrude** or **Cut**. The driving dimensions remain editable.

### Set the first vertex angle

The [Lesath Index Socket](../Examples/collections/fixtures.md#179-lesath-index-socket) uses one named angle to keep a driver, a socket and a gold inlay aligned. To build a matching pair of hexagons, create an angle parameter named `clocking` with the value `15 deg` in **Model → Parameters…**.

1. Start a sketch and search for **Vertex Angle Polygon**. Select **6** sides, **Inscribed diameter**, and a center of **0, 0**. Set **Across flats** to **56 mm** and enter `clocking` as the vertex angle. Choose **Add Regular Polygon**.
2. Use that profile to cut a socket. In a second sketch on the same plane, use **55.6 mm** across the flats with the same center and angle, then extrude the driver as a new body.
3. Change `clocking` to `45 deg`. The two profiles turn together and maintain **0.20 mm** of clearance on each flat. You can also [set the angle through MCP](mcp.md#clock-a-regular-polygon).

The angle runs counterclockwise from the sketch’s positive X axis to the first vertex. Enter a value greater than 0° and less than 360°. For a fixed 0° use **Vertex Right**.

## Dimension a rectangle

1. In Sketch, open **Precision tools** or search Command-K for **Dimensioned Rectangle**. Set **Anchor** to **Lower left** or **Center**, then enter its X and Y coordinates, width, and height. The dimensions accept named length expressions.
2. Choose **Add Dimensioned Rectangle**. Editing width or height keeps the selected anchor fixed.

### Rotate a rectangle about its anchor

Search Command-K for **Angled Rectangle** or choose **At Angle** in **Dimensioned Rectangle**. **Width angle (°)** sets the direction of the width, measured counterclockwise from sketch +X. The height runs perpendicular to it, to the left as you look along the width.

- **Center** keeps the rectangle centered at X and Y as it turns.
- **Lower left** keeps the starting corner at X and Y. At 180° that corner appears at the upper right.

Enter an angle greater than 0° and less than 360°. For a clockwise 30° turn, use **330°**. Choose **Axis Aligned** for a conventional horizontal rectangle. To change an angled rectangle later, edit its sketch dimensions or its named parameters. The separate **Resize Rectangle** tool is for axis-aligned rectangles.

In [Mirfak Vane Cascade](../Examples/collections/flow.md#161-mirfak-vane-cascade), two circular body patterns follow two centered rectangles. The outer rectangle uses `180 deg - vane_angle`, so it turns in the opposite direction. See [Angled rectangles through MCP](mcp.md#rotate-a-rectangle-about-its-anchor).

## Resize a rectangle

Select an edge or corner of one closed, axis-aligned rectangle. If the sketch has only one eligible rectangle, you can leave the selection empty. Choose **Resize Rectangle** under **Precision tools** or in Command Search. Enter the new width and height in the displayed units or type explicit units such as `6 cm` and `40 mm`.

The dashed lines show the original outline. **Show Solid Preview** displays the rebuilt solids. Choose **Apply Resize** to accept one sketch edit, then **Finish Sketch** to commit it to the model. Existing driving dimension IDs and fixed anchors carry through. If a dimension or position is linked to a named parameter, edit that parameter directly. Rotated, nested, shared, and linked boundaries need their existing dimension or sketch tools.

In Command Search you can also type `make this rectangle 60 x 40 mm`, `make selected lines horizontal`, or `make selected lines vertical`. Press Return to open the corresponding preview. With a single unit after the rectangle dimensions, MacCad uses it for both. These requests are evaluated locally.

## Sketch a rounded rectangle

1. In Sketch, open **Rounded Rectangle** under **Precision tools** or search for it with Command-K.
2. Set **Anchor** to **Lower left** or **Center**. Enter its X and Y coordinates, the overall width and height, and one radius for all four corners. Each field accepts a named length expression.
3. Choose **Add Rounded Rectangle**. The four straight sides and four tangent quarter-circle arcs form a fully constrained profile. Finish the sketch and use **Extrude** to make a panel or blank for **Shell**. To change the outline later, edit its driving dimensions or their named parameters.

### Rotate a rounded rectangle

Use **Angled Rounded Rectangle** in Command-K or choose **At Angle** in **Rounded Rectangle**. Enter the overall width, height and corner radius. **Width angle (°)** turns the width counterclockwise from sketch +X. Use an angle greater than 0° and less than 360°.

Choose **Center** to rotate around the middle of the profile. Choose **Lower left** to pivot around the corner where the unrounded sides would meet. Adjusting the radius keeps this point fixed.

**X span** and **Y span** measure the actual rounded outline. At an oblique angle, increasing the corner radius reduces both spans even if the overall width and height stay the same. Leave at least **0.001 mm** of straight edge between the corner arcs.

In [Avior Port Rotor](../Examples/collections/flow.md#162-avior-port-rotor), the two rows of ports share a width angle and a corner radius. See [MCP rectangle profiles](mcp.md#rotate-a-rectangle-about-its-anchor).

## Cut a dogbone pocket

A round end mill leaves material in the corners of a rectangular pocket. A dogbone extends the cut past each corner so a square tab can seat against the straight walls. Try the [Talitha Tab Fixture](../Examples/collections/fixtures.md#188-talitha-tab-fixture) to see the relief around the brass inserts.

1. Start a sketch on the face of a plate. Press **⌘K**, search for **Dogbone Pocket** and choose **Center** or **Lower left**. The anchor belongs to the nominal rectangle.
2. For a **23.6 × 15.6 mm** tab with **0.20 mm** clearance on each side, enter **24 mm** for **Nominal width** and **16 mm** for **Nominal height**.
3. Enter **4 mm** for **Cutter diameter** or use a length parameter such as `cutter_diameter`. The highlighted arcs extend about **0.586 mm** past each wall. Check **X span** and **Y span** when placing pockets near an edge.
4. Click **Add Dogbone Pocket**, finish the sketch and choose **Extrude → Cut**. Set the cut depth and check its direction before applying.

Increasing the cutter to **8 mm** doubles the relief to **1.172 mm** per side. The straight walls stay in place. Leave at least **0.001 mm** of straight edge between adjacent reliefs. The minimum nominal dimension on each axis is the cutter diameter multiplied by √2 plus 0.001 mm. The sketch ledger shows the cutter **radius**, half the diameter. See [Dogbone pockets through MCP](mcp.md#cut-a-dogbone-pocket).

## Cut a T-bone pocket

The [Saiph Mortise Plate](../Examples/collections/fixtures.md#194-saiph-mortise-plate) has two banks of pockets separated by thin webs. The left bank stacks pockets vertically, so its cutter reliefs project left and right. The right bank puts pockets side by side, so its reliefs project up and down.

1. Start a sketch on the plate and search for **T-Bone Pocket** with **⌘K**. Choose **Center** or **Lower left** to locate the nominal rectangle.
2. Choose **T-bone X**. Enter **28 mm** for **Nominal width**, **16 mm** for **Nominal height** and **4 mm** for **Cutter diameter**. Include any fit clearance in the nominal dimensions.
3. Check the four semicircles in the preview. The cut spans **32 × 16 mm**. Switch to **T-bone Y** to move the reliefs to the other walls and see a **28 × 20 mm** outline.
4. Choose **Add T-Bone Pocket**, finish the sketch and use **Extrude → Cut**. In Saiph, change `cutter` to **6 mm**. Each relief grows by **1 mm** at its deepest point, while the webs stay **2 mm** wide.

For **T-bone X**, the nominal height must leave at least **0.001 mm** between the two cutter diameters on each side. The nominal width must fit one cutter diameter. Swap width and height for **T-bone Y**. The sketch stores the **radius**, half the cutter diameter. [Make a T-bone pocket through MCP](mcp.md#cut-a-t-bone-pocket).

## Sketch a dimensioned slot

1. Find **Dimensioned Slot** with Command-K or open it under **Precision tools**. Choose **Horizontal**, **Vertical**, or **At Angle**. An angled slot measures counterclockwise from sketch +X and accepts angles greater than 0° and less than 360°.
2. Enter the first cap center, center-to-center distance, and overall width. The angle and lengths accept named parameters. Choose **Add Dimensioned Slot** to add two straight sides and two tangent semicircular caps as a fully constrained profile.
3. Edit an angled slot using the **Angle** driving dimension in the sketch ledger or the named parameter. The first center stays fixed while the second center rotates about it. Use **Cut** for a slot in stock or **Extrude** to make a slot-shaped solid.

## Sketch a dimensioned arc

1. In Sketch, open **Precision tools → Dimensioned Arc** or press Command-K and search for **Dimensioned Arc**.
2. Enter the center coordinates, **Radius**, **Start angle** and **Sweep**. The start angle runs counterclockwise from sketch +X. Sweep is the additional counterclockwise turn. Both angles must be greater than 0° and less than 360°. For a start 30° below +X, enter 330°.
3. Check the preview and choose **Add Dimensioned Arc**. The sketch contains one circular arc and three construction lines that hold its angular dimensions. Finish the sketch.
4. Use the arc as a [Sweep](solid-modeling.md#sweep-around-a-half-turn-or-longer-bend) or [Path Pattern](solid-modeling.md#pattern-a-body-along-a-sketch-curve) guide. To change its shape, edit the driving dimensions or the named parameters you entered.

In [Suhail Travel Gauge](../Examples/collections/inspection.md#156-suhail-travel-gauge), a single angle drives both a curved rail and the positions of 13 index shoes. See [Dimensioned Arc through MCP](mcp.md#drive-a-guide-arc-with-dimensions).

## Sketch a belt path

Build a drive like [Algedi](../Examples/collections/gears.md#174-algedi-belt-drive) with an uncrossed belt around two parallel shafts. MacCad joins the two pulley arcs with straight tangents. Each time you resize a pulley or move its center, the tangency points and contact length update.

1. Start a sketch perpendicular to the shafts. Press **⌘K** and choose **Dimensioned Belt Path**.
2. Enter the first center at **X = −54 mm**, **Y = 0 mm**. Set **Pulley 2 toward** to **Right**. Use **68 mm** for **Diameter 1**, **36 mm** for **Diameter 2** and **104 mm** for **Center distance**. Leave at least 0.001 mm between pulley rims.
3. Check **Path length** for about **373.829 mm** and choose **Add Dimensioned Belt Path**. The centerline is construction geometry. To review the length later, edit the sketch and open **Driving dimensions**.
4. Finish the sketch. In **Extrude**, use **New Body**, a distance of **12 mm**, **Thin Wall**, **Wall Thickness** of **3 mm** and **Wall Side → Outside**. This puts the full thickness outside the contact path.

Use the same named dimensions for the pulleys and the path. The readout measures the inner contact surface. It excludes stock thickness, stretch and tension. For automation, see [Sketch a belt path with MCP](mcp.md#sketch-a-belt-path).

## Sketch a keyhole slot

Make a removable cover like the [Phecda Keyhole Panel](../Examples/collections/panels.md#172-phecda-keyhole-panel). The screw head passes through the large opening. Slide the cover to seat the shank in the neck.

1. Start a sketch on the panel face. Open **Dimensioned Keyhole** in the precision tools, or search for **mounting slot**.
2. Set **Head center X** and **Head center Y** where the screw enters. Choose **Top** for **Slot toward** if the cover will slide down over a fixed screw. You can also point the neck right, down or left.
3. Try **Head diameter** of **13 mm**, **Neck width** of **6 mm** and **Center distance** of **14 mm**. Check the preview. The round end has a 3 mm radius and the opening measures 23.5 mm from end to end.
4. Choose **Add Dimensioned Keyhole**, finish the sketch and cut through the panel. Edit the sketch to change the head radius, neck width or distance between centers. You can also drive each length with a formula.

For an 11 mm head on a 5 mm shank, this leaves 1 mm of radial clearance at entry and 0.5 mm on either side of the seated shank. To try the same profile in a plan, see [Sketch a keyhole slot with MCP](mcp.md#sketch-a-keyhole-slot).

## Sketch a dimensioned arc slot

1. In an open sketch, press **Command-K** and choose **Dimensioned Arc Slot**. Enter the X and Y coordinates of the center of the circular path.
2. Set the **Path Radius** to the distance from that center to the center of either rounded end. **Width** is the full distance across the slot. The inner and outer radii are the path radius minus and plus half the width.
3. Enter the **Start Angle** counterclockwise from sketch +X and the **Sweep** counterclockwise from that starting ray. Each must be greater than 0° and less than 360°. Use 330° to start 30° below +X. The slot may cross +X.
4. Choose **Add Dimensioned Arc Slot**. The four arcs form a closed profile with tangent ends. The construction lines let you edit the path radius and angles. Enter named parameters to drive the shape. A slot must retain a positive inner radius and its end caps must stay apart on sweeps greater than 180°.

In [Algol Timing Plate](../Examples/collections/fixtures.md#147-algol-timing-plate) two sketches drive six cuts each. The named angle `track_arc` sets the span between each pair of rounded ends. See [Arc Slot through MCP](mcp.md#sketch-an-arc-slot) to build a track from a plan.

## Sketch a D shaft or matching bore

1. In a sketch, press **Command-K** and choose **Dimensioned D Shaft**. Pick **One Flat** and a side, or **Two Flats** and the orientation of the parallel edges.
2. Enter **Center X**, **Center Y** and the original round **Diameter**. **Center to flat** measures the perpendicular distance from the shaft axis to the machined surface. A smaller value cuts deeper. Leave at least 0.001 mm between each flat and the center and between each flat and the original rim.
3. Choose **Add D Shaft** or **Add Double-D Shaft**. Extrude the profile for a shaft or use **Cut** for a socket. To make a matching bore with 0.25 mm clearance, increase the diameter by 0.5 mm and the center-to-flat distance by 0.25 mm.

In [Aldebaran Twin Coupler](../Examples/collections/hardware.md#148-aldebaran-twin-coupler) the shaft and both sockets share a named dimension. See [D shafts through MCP](mcp.md#sketch-a-d-shaft-or-double-d-bore) for the profile fields.

## Sketch a keyed shaft or bore

1. Open **Dimensioned Keyway** under **Precision tools** in Sketch, or find it with Command-K. Enter the center, shaft diameter, key width, and side.
2. Set **Center to floor**, the distance from the center to the flat bottom of the slot. For a **shaft**, place the flat inside the circle where both side walls can reach the rim. With a 20 mm diameter and a 6 mm width, try a **7 mm** offset. Choose **Add Dimensioned Keyway**, then finish the sketch and **Extrude** it.
3. For a **bore**, use a flat beyond the circle. With the same diameter and width, use a **12 mm** offset. **Cut** this sketch through the hub to make a round opening with a rectangular recess.

The opening must be narrower than the diameter. Leave at least 0.001 mm between the center and the flat. For a shaft, leave at least 0.001 mm of straight wall at either side of the slot. For a bore, extend the flat at least 0.001 mm beyond the radius.

In [Regor Keyed Hub](../Examples/collections/hardware.md#158-regor-keyed-hub) the key, shaft and bore share a width parameter. Each slot includes a different allowance. See [Keyways through MCP](mcp.md#sketch-a-keyed-shaft-and-matching-hub).

### Turn a keyway

In [Celaeno Keyed Rotor](../Examples/collections/hardware.md#187-celaeno-keyed-rotor), one parameter moves the shaft slot, the recess in the hub and the red key. Change `key_angle` from **25 deg** to **115 deg** to turn the key a quarter turn and keep the rotor fixed.

1. Create an angle parameter named `key_angle` under **Model → Parameters…**. Start at **25 deg**.
2. In the shaft sketch, search for **Angled Keyway**. Under **Keyway on**, choose **At Angle**. Enter `key_angle` as **Key angle**. MacCad measures counterclockwise from +X to the midpoint of the flat. Use the **Right** preset for 0°. Custom angles must be greater than 0° and less than 360°.
3. Use **43 mm** for shaft diameter, **10.3 mm** for key width and **16.9 mm** for center to floor. In the hub sketch, keep the center, width and angle. Increase the diameter to **43.4 mm** and the floor distance to **26.1 mm** to cut the outward recess.
4. Make the key with a center-anchored [rotated rectangle](#rotate-a-rectangle-about-its-anchor), **9 mm** wide and **10 mm** high. Set its angle to `key_angle`. With the shaft at the origin, set the rectangle center to `21.5 mm * cos(key_angle)` and `21.5 mm * sin(key_angle)`. That leaves **0.1 mm** between the key and each floor.

[Turn both keyways through MCP](mcp.md#turn-a-keyway).

## Sketch a splined shaft or bore

Use **Dimensioned Splined Shaft** to draw a straight-sided drive profile. The first tooth points along +X by default. Each tooth has parallel sides, a circular tip and a circular gap at its root.

1. In a sketch, open **Precision tools** or press Command-K and search for **Dimensioned Splined Shaft**. Set the center and choose **4–16 teeth**. The count is fixed when you add the profile.
2. Set **Root radius** to the radius at the bottom of a gap. Set **Tip radius** to the outer radius. Set **Tooth width** to the distance between the parallel sides. For an eight-tooth shaft, start with **12 mm**, **15 mm** and **4 mm**.
3. Choose **Add Splined Shaft** and finish the sketch. **Extrude** it to make a shaft. To cut a matching hub, make a second profile and use **Cut → Through All**. Keep the same tooth count and orientation. Allow for clearance at the tips, roots and sides.
4. Use a named length to drive both widths. In [Sargas Spline Coupling](../Examples/collections/hardware.md#160-sargas-spline-coupling), the sleeve has **0.18 mm** more radius at the tips and roots. Its recesses are **0.24 mm** wider, leaving **0.12 mm** on either side.

Leave at least 0.001 mm between root and tip radii and between neighboring teeth at the root. If the teeth meet, reduce the width or increase the root radius.

### Turn a splined shaft

Use [Alzirr Indexed Coupling](../Examples/collections/hardware.md#186-alzirr-indexed-coupling) to align a splined shaft with a hub. A red dot marks the first tooth. The right-hand gauge shows the matching recesses without the shaft in the way.

1. Create an angle parameter named `clocking` under **Model → Parameters…** and give it a value of **12 deg**.
2. In a sketch, search for **Indexed Splined Shaft**. Choose **8 teeth**, a **14 mm** root radius, a **19 mm** tip radius and a **6 mm** tooth width. Under **Orientation**, choose **Tooth Angle** and enter `clocking`. The angle runs counterclockwise from +X to the centerline of the first tooth.
3. For the matching bore, use **14.2 mm**, **19.2 mm** and **6.3 mm** with the same tooth count, center and angle. The extra width leaves **0.15 mm** on each flank.
4. Preview a change to **32 deg**. The tooth and recess move together by 20°. Check **Clearance** on the assembled pair.

Use **Tooth Right** for zero. A custom angle must be greater than 0° and less than 360°. With eight teeth, each 45° step brings the next tooth into the same position. [Drive the matching profiles through MCP](mcp.md#turn-a-splined-shaft).

## Offset a sketch plane

1. Start a sketch on a datum, planar face, or construction plane, or edit an existing sketch. In **Plane offset**, enter a signed length or a named parameter expression. Positive offsets follow the displayed normal.
2. Press Return to place the draft at that offset, or drag the value or its arrows to adjust the placement. Dragging a linked offset adds an adjustment to its expression. Switch to **Solid** to see the shifted outline against the committed geometry. Return to **Sketch** to continue editing.
3. Choose **Finish Sketch** to apply the offset and rebuild downstream features. A face-supported sketch follows edits to its support. A named offset also follows edits in **Parameters**.

## Sketch halfway between two faces

1. Choose **Pick Sketch Plane → Midplane**, or search for **Sketch on Midplane** with Command-K. Pick two parallel faces from the same body or from different bodies. Use the body and face menus to select faces that are hidden from the current view.
2. Confirm the face separation and the plane in the viewport, then choose **Open Sketch**. The first face sets the initial normal, and the sketch follows the midpoint as its faces move.
3. Select the sketch and choose **Replace Midplane Faces** to change either support. If a support is lost, **Replace Reference** opens the same picker. **Finish Sketch** saves the new references and keeps the existing sketch dimensions.

## Sketch at an angle

1. Choose **Pick Sketch Plane → At Angle** or search for **Sketch at Angle** with Command-K. Pick a planar face and a straight boundary edge. The **Hinge edge** menu lists the edges that can support the plane.
2. Enter a signed angle from −180° to 180° or use a named angle parameter. Drag the angle or its arrows to turn the guide. A drag adds an adjustment to a linked expression. The arrow shows the positive hinge axis for the right-hand rule. At 0°, the sketch lies on the reference face. Choose **Open Sketch**, then **Finish Sketch** to save it.
3. Select **Edit Angled Plane** to change the angle or either reference. Use **Replace Reference** after a support is lost. **Finish Sketch** keeps the existing sketch dimensions on the new plane.

## Sketch through three vertices

1. Choose **Pick Sketch Plane → Through Three Vertices**, or search for **Sketch Through Three Vertices** with Command-K. Click solid corners or choose a body and vertex for each slot. The first vertex is the sketch origin, the second sets +X, and the third lies on the +Y side.
2. Choose **Look at Plane** to check the preview, then **Open Sketch**. Use **Plane offset** in the sketch editor for a signed distance or a named length expression. Choose **Finish Sketch** to save the plane and profile together.
3. The sketch and any features built from it follow upstream changes to the selected vertices. Use **Edit Plane Vertices** to change a corner or **Replace Reference** if a corner becomes unavailable.

## Repeat curves in a sketch

1. Select whole curves in Sketch and choose **Pattern** in the sketch toolbar. Choose **Rectangular** or **Circular**, or open either layout directly through Command-K. You can repeat profile and construction curves together.
2. For **Rectangular**, set the columns, rows, signed spacing and [Grid Angle](#rotate-a-rectangular-sketch-pattern). For **Circular**, set the instance count, center, and signed sweep. Enter center coordinates or use **Pick Center** on the sketch. A full turn spaces the copies evenly, and a partial turn places the last copy at the entered angle. Counts include the original. All fields accept named expressions.
3. Review the automatic preview, then choose **Apply Pattern**. **Finish Sketch** rebuilds features that use the profile. Edit the original curves to update the copies, or choose the pattern under **Sketch Patterns** to change its placement. **Make Independent** releases the copies for direct editing. **Remove Pattern** removes the copies and keeps the original curves.

A circular pattern rejects a coincident copy, including a half-turn of a line centered on the pivot. The inspector identifies the instance and keeps the last valid preview visible while you correct the sweep or center.

### Rotate a rectangular sketch pattern

The [Rukbat Vent Panel](../Examples/collections/panels.md#196-rukbat-vent-panel) has two banks of horizontal slots. Change `slant` from **15°** to **−15°** to reverse the slope of each bank. Every slot stays horizontal.

1. Sketch a horizontal **Slot** with **4 mm** width and **15 mm** between centers. Select its two straight edges and both semicircles.
2. Choose **Pattern → Rectangular**. Enter **4** columns and **4** rows, with **22 mm** column spacing and **8 mm** row spacing.
3. Enter **15°** for **Grid Angle**. The first slot stays put. The next column steps about **21.25 mm** right and **5.69 mm** up. The next row steps **2.07 mm** left and **7.73 mm** up.
4. Choose **Apply Pattern**, then **Finish Sketch**. To change the angle, edit the sketch and choose the grid under **Sketch Patterns**.

Positive angles turn both grid directions counterclockwise from their original axes. Make one spacing negative to reverse just that direction. To keep a bank centered as it tilts, drive the original slot’s coordinates with formulas as in **Left bank** and **Right bank**. [Inspect and edit grid angles through MCP](mcp.md#rotate-a-rectangular-sketch-pattern).

## Rotate curves in a sketch

1. In **Sketch → Select**, select the whole curves you want to turn. Choose **Rotate** in the sketch toolbar or find **Rotate Sketch Curves** with Command-K.
2. Enter the angle and pivot coordinates, or choose **Pick Pivot** and click a point in the sketch. Positive angles turn counterclockwise. A horizontal or vertical constraint limits the turn to multiples of 90°.
3. Choose **Preview** to compare the original and proposed positions. Choose **Apply Rotation**, then **Finish Sketch** to rebuild the part. The rotated curves keep their identities, and fixed-point expressions follow the rotated coordinate axes.

## Scale curves in a sketch

In Sketch Select, select whole curves and choose **Scale Sketch Curves**. Enter a factor and pivot coordinates or click **Pick Pivot**. A factor of 0.5 halves the selected lengths and radii. **Preview** compares the original and scaled geometry and shows any change to downstream solid volume. **Apply Scale** updates the sketch, including compatible driving dimensions and their named formulas. Linked offsets and patterns rebuild using their authored distances. Finish the sketch to rebuild its solids.

In Rotate or Scale, **Pick Pivot** shows the original sketch so you can snap to its points. Press Escape to restore the preview, or pick a new pivot and run **Preview** again.

## Project geometry from an earlier solid

Choose **Project Edge** in the Sketch toolbar to link a straight edge, circle, arc, or supported single-span spline from an earlier solid. Circular edges must lie in a plane parallel to the sketch. Click the edge in Solid or select it by name, then use **Look at Projection** to inspect it face-on. Choose **Construction** for guides or **Profile** for geometry you plan to extrude or cut. **Add Linked Edge** preserves access to the projected endpoints, centers, control points, and line midpoints.

Projected curves are dashed on the canvas and marked **Linked** in **Projected Edges**. Select the edge name to find its curve in the sketch. **Show Source** highlights the original solid edge at its position in the feature history. Choose **Back to Sketch** or press Escape to return to the same draft and selection.

For an edge that MacCad can trace to an editable source sketch, open the edge’s menu and choose **Finish & Edit Source Sketch…**. Finish or cancel any drawing gesture first. MacCad applies pending dimension edits through the normal sketch checks before opening the source sketch. Finishing a change to that source rebuilds the linked curve and dependent features. Use **Replace Edge…** to repair the link with a compatible curve or **Make Independent** to keep the current curve and edit it directly.

When you edit or replace the sketch's support plane, **Open Sketch** refreshes the linked curves and solves their constraints on the proposed plane. If a projection fails, MacCad identifies the link. With a usable original sketch, adjust the proposed plane or cancel and repair the link in the original sketch. When the original sketch is blocked, the editor opens for link repair on the replacement plane.

Choose **Project Face Boundary** on a sketch parallel to an earlier planar face. Select the face and choose **Add Linked Boundary** to bring its outline and openings into the sketch together. The default **Profile** mode can form a new solid. The linked edges follow edits to the source. If an edge, such as the other end of an extrusion, would repeat an existing projected curve, the entire boundary is rejected and the sketch stays editable. Use the sketch ledger to switch any linked curve between Profile and Construction.

### Replace or detach a linked boundary

Edit the receiving sketch and find **Projected Edges**. With no linked curves selected, **All** acts on every projection in the sketch. If the sketch contains more than one boundary, select the curves of the one you want, including its openings. The **Selected** menu shows how many links will change.

- **Replace Boundary…** previews a parallel face from an earlier solid. The projected outline and openings must match the selected curves one to one. An opposite cap can list edges in reverse order. MacCad keeps the sketch's curve IDs, endpoints and construction flags. Choose **Replace Boundary** to accept the new links.
- **Make Independent** keeps the current geometry and removes the selected source links and their automatic locks. Later source edits leave these curves in place. Other projections stay linked.

Each operation takes one sketch Undo step. Finish the sketch to rebuild downstream features. Try the [Eclipse Aperture Stack](../Examples/collections/products.md#30-eclipse-aperture-stack) to compare linked and independent openings.

## Close a gap in a profile

Open the source sketch through **Edit Profile** on the failed feature, or edit the sketch directly. In **Select**, MacCad marks the two open endpoints and shows a dashed closing line when the profile is one continuous chain of straight lines or circular arcs. Construction geometry stays outside the profile.

In **Missing Closing Edge**, choose **Preview** to check the proposed closure and any solid that uses the sketch. Choose **Add Missing Closing Edge** to join the ends in one Sketch Undo step, then choose **Finish Sketch** to rebuild the model. **Cancel** discards the preview so you can adjust the sketch before trying again.

Branched or disconnected outlines, crossing closures, and sketches with circles or splines can be repaired with the regular sketch tools.

## Trim, extend, and finish corners

Use **Trim** in the sketch toolbar to remove a line, arc, circle, or spline span at its intersections. The canvas highlights the span. Point on Curve follows the surviving guide if the point is on exactly one retained span. If the cut would remove a driving dimension or relation, choose **Trim and Remove Constraints** or **Keep Span**. After editing the sketch while a review is open, click the span again to review the cut against the current geometry.

Use **Extend** to lengthen a line or circular arc to the first boundary it reaches. Click the endpoint of an editable line or arc to preview the added span. If the pointer is equally close to several editable endpoints, select the exact endpoint in **Entities** and choose **Preview Selected Endpoint**. Projected and linked curves can provide a boundary. Confirm with **Extend Endpoint**. If the edit would remove constraints, the preview names them and asks you to confirm that change. Use Sketch Undo to restore the prior geometry and dimensions.

Trim and Extend try to keep a new endpoint attached to the intersecting boundary. The constraints list shows **Coincident** for an endpoint join or **Point on Curve** for the interior of a single line, arc, or circle. An accepted relation keeps the endpoint on that boundary when you edit it later.

Choose **Sketch Fillet** to round a profile corner before extruding it. Pick its two straight sides, enter a **Radius** or a named parameter, and choose **Preview**. The canvas shows the tangent arc and marks the two spans it replaces. If shortening the lines removes a driving constraint, the inspector names it and asks you to **Apply and Remove Constraints**. After applying, edit the radius in the sketch ledger or change its named parameter.

Choose **Sketch Chamfer** to bevel a profile corner. Pick two meeting lines, choose **Equal** or **Two Distances**, and enter the setbacks along the chosen lines. The preview shows the bevel and marks the removed spans. **Apply Chamfer** records one Sketch Undo step. If the new bevel affects downstream references, **Finish Sketch** opens a review. Edit the setbacks later through the construction-line dimensions in the sketch ledger or by changing their named parameters.

## Mirror curves and offset outlines

Select the curves for a symmetric layout, then choose **Mirror** in the sketch toolbar or search for **Mirror Sketch**. Pick a straight line as the axis, review the preview, then choose **Apply Mirror**. Select all curves involved in the constraints you want to copy. The independent copies retain compatible constraints and share any named dimensions. If an oblique axis cannot preserve a horizontal or vertical constraint, MacCad identifies it before applying the mirror.

Turn on **Link to Source** to keep the reflected curves tied to the originals and the mirror line. Edit the originals or move the line to update the copies. Under **Linked Mirrors**, choose a mirror to replace its axis. **Make Independent** keeps the reflected geometry and releases it for editing. **Remove Mirror** keeps the originals and removes the reflected curves.

Choose **Offset Outline** to copy a closed boundary inward or outward. Click a curve on the boundary and enter a positive distance or named parameter. With **Link to Source** enabled, the copy follows edits to the original circle, line, or arc outline. Choose **Apply Offset**, finish the sketch, and extrude between the outlines to make a wall or rim. Reopen the sketch and select the link under **Outline Offsets** to edit its distance or direction. Use **Make Independent** to edit the copied curves directly.

## Preview sketch changes

Offset Outline, Mirror, and both Sketch Pattern layouts preview automatically when the required inputs are present. Keep editing while MacCad checks the model. Apply becomes available after the latest preview passes. **Preview** and Return in a numeric field run the check immediately.

If an input fails, the inspector explains the problem and keeps the last valid preview visible. Choosing a different offset boundary or pattern layout clears that preview. When the operation rebuilds an existing solid, choose **Show Solid Preview** to inspect the proposed bodies while editing the settings. Choose **Back to Sketch** or press Escape to return to the sketch. Apply records one sketch edit, and **Finish Sketch** commits the rebuild to the document.
