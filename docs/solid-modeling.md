# Solid modeling

[MacCad README](../README.md)

[Parameters](#dimensions-and-parameters) · [Configurations](#compare-product-configurations) · [Finishes](#solid-appearance) · [Patterns](#pattern-a-solid) · [Assembly motion](#connect-bodies-and-check-motion) · [Shell](#shell-an-enclosure) · [Sheet metal](#fold-and-unfold-sheet-metal) · [Loft](#loft-between-sketches) · [Sweep](#sweep-a-solid-tube-or-duct) · [History and repairs](#edit-feature-history-and-repair-references)

## Choose a modeling tool

Press **⌘K** in the Solid workspace to find a command. For an existing part, select the operation in the feature history and use **Edit Feature**. The [visual tour](whats-new.md) shows changes on finished models.

| Design task | Start here | Decide what moves or stays fixed |
| --- | --- | --- |
| Bend a tube or twist a blade | [Spatial Sweep & Loft](#sweep-a-profile-along-a-3d-sketch) | Define a [3D route](sketching.md#draw-a-3d-sketch) and choose the starting orientation. |
| Join sections on inclined planes | [Loft sections](#loft-between-tilted-sections) | Match corners and optionally guide two edges. |
| Sculpt a curved panel | [Surface](#sculpt-a-panel-from-boundary-curves) | Control the edges, corner depths and [curvature at each join](#compare-curvature-across-a-join). |
| Raise lettering on a dial or crown | [Wrap on Cylinder or Cone](#wrap-on-a-cylinder) | Use text or link a sketch. [Repeat the relief on a taper](#wrap-on-a-taper). |
| Reshape a solid without its sketches | [Edit faces](inspection-and-exchange.md#rework-a-step-solid) | Move or tilt a plane, link it to a guide face, resize a bore or heal a group of openings. |
| Rebuild drilled stock from STEP | [Recover Plate](#recover-a-drilled-plate-from-step) | Inspect the drilling on both faces and preserve bolt circles. |
| Recover an editable spindle from STEP | [Recover Turning](#recover-a-turned-part-from-step) | Link equal diameters or give every seat its own control. |
| Turn a hollow shaft or fit a roller bearing | [Stepped Shaft and Bearing Cartridge](#start-a-stepped-shaft-or-bearing-cartridge) | Change the journal diameter and length. Keep the through-bore independent and let the races follow the seat. |
| Add a seal, retaining ring and slotted nut | [Shaft Hardware](#fit-a-seal-retaining-ring-and-locknut) | Lengthen the drive end while keeping the seal on the shoulder. |
| Fit a gear to a shaft | [Bore keyway](#cut-a-bore-keyway), [integral hub](#extend-a-gear-hub) or [spoked web](#make-a-spoked-gear) | Rotate the keyway, extend the hub or change the spoke count while preserving the tooth profile. |
| Mesh two gears or drive a rack | [Spur Gear](#build-a-spur-gear), [Internal](#build-an-internal-ring-gear) or [Gear Rack](#build-a-gear-rack) | Match [module and pressure angle](#match-pressure-angles). Position the axes, adjust [phase and tooth thinning](#set-tooth-clearance-and-phase), then [measure interference](inspection-and-exchange.md#choose-a-clearance-check). |
| Wind wire, tubing or strip | [Helical Coil](#wind-a-helical-coil) | [Taper](#taper-a-coil) changes diameter. [Variable pitch](#vary-the-pitch-of-a-coil) changes spacing. [Hollow Tube](#wind-a-hollow-tube) sets the bore. [Rectangular Strip](#wind-a-rectangular-strip) gives independent width and thickness. |
| Repeat separate parts | [Body Pattern → Helical](#pattern-bodies-along-a-helix) or [Path Pattern](#pattern-a-body-along-a-sketch-curve) | Use angular and axial steps around an axis, or distribute a count along a [connected path](#follow-connected-curves). Use [Fixed Pitch](#set-a-fixed-pitch) to keep earlier copies in place. |
| Populate an irregular hole layout | [Sketch Point Pattern](#pattern-a-body-at-sketch-points) | Select the first screw and reuse the hole centers to place the rest. |
| Form a wall from a finished face | [Shell → Thicken Face](#thicken-a-face) | Duplicate the original first to keep it. Choose [Symmetric](#center-a-wall-on-a-surface) for a centered wall or [Two Sides](#set-independent-wall-distances) for separate offsets. |
| Form a wall from a sketch | [Thin Extrude](#extrude-a-thin-wall-from-a-sketch-path), [Thin Revolve](#revolve-a-thin-wall) or [Sweep](#sweep-a-solid-tube-or-duct) | Choose which [side of the path](#choose-which-side-of-the-path-gets-material) or [side of the swept section](#choose-which-side-of-the-sweep-section-grows) grows. |
| Leave a gap in a circular part | [Revolve](#choose-an-axis-for-revolve) | [Center the turn](#center-a-revolve-on-the-sketch) on the sketch or set [two independent angles](#set-independent-angles-on-a-revolve) to hold one edge in place. |
| Blend an edge with changing curvature | [Fillet](#fillet-with-two-endpoint-radii) | Start with the two ends. Add [one intermediate radius](#add-a-middle-radius) or [up to eight stations](#vary-the-radius-at-several-stations) to shape the edge between them. |

## Model in named components

Choose **Model → Add Component…** or **Add Component** in Command Search. Give the component a name, then start a sketch or modeling feature. The named component owns that feature and any bodies it creates. Existing projects start with their geometry in **Root**.

Click a component in the navigator to activate it. Selecting one of its sketches, features, or bodies also activates it when you are browsing. Use **Active Component** to show only its rows or **Project** to see the complete timeline. In the adaptive workspace, Control-click a component in **Assembly** to rename or move it. Expand its disclosure triangle to see individual bodies.

In **Project**, feature and sketch rows show their component names. Enter a component name in the navigator filter to find its features and bodies.

Use the eye beside a component to hide or show its solids and sketch overlays. Select **Isolate** by the model to fit that component and its visible descendants. A branch containing only 3D sketch paths can also be isolated. Hidden children stay hidden. Hiding the last visible item in an isolated branch returns you to the previous view. **Exit Isolation** restores the earlier camera, and **Show All Components** clears the temporary component view settings. The eye controls on individual body and sketch rows set saved visibility. STEP and STL use the saved body visibility for **All Visible**.

Profile and stock pickers for ordinary modeling operations show choices from the active component. To cut a plate in another component, activate the plate's component and use a sketch in that component. Boolean tool selection can use solids from across the project. Use the usual Preview and Apply workflow for modeling edits.

The native document saves component names and ownership. Renaming a component or updating one of its bodies preserves the body's identity. Undo and Redo include component creation and renaming. Reopening starts in **Root**.

### Move a component

Choose **Model → Move Component…** or use the move control beside its name. Enter the absolute XYZ position and rotation about the component's authored origin. MacCad rotates X, Y, then Z before applying the world translation.

In the regular Solid view, drag an arrow to translate along a world axis or drag a ring to turn about the component's origin. If an axis is hard to reach, orbit for a clearer view. Click the viewport and press X, Y, or Z to select a translation axis. Press Shift with an axis key to select a rotation ring. Use the arrow keys for 1 mm or 1° steps and Shift-arrow for 10 mm or 10° steps. Escape during a drag restores the starting values.

Releasing a handle or finishing a series of keyboard steps checks the proposed pose against the native model and opens the placement review.

Choose **Preview** to compare **Current** and **Proposed** at the same scale. **Back to Placement** returns to your entered values. **Apply Placement** saves the pose in one Undo step. An upstream feature edit rebuilds the solid in its authored coordinates and then applies the saved pose. Inspect, draw, and export the placed result from the project view.

New linked sketch projections follow the relative pose of the source and destination components. Earlier design links replay in their authored coordinates. If a move makes a linked circle oblique to the sketch plane, Preview identifies the affected sketch.

### Align a component to geometry

In **Move Component**, choose **Align to Component**. Pick a source on the moving component, then pick the matching destination on another visible component. Use the Solid viewport or the named **Source** and **Destination** menus. Orbit for a clearer view, or use the menus to choose a reference that another body covers.

- **Faces** align two planar faces and preserve the component position along the destination plane. The normals oppose by default. **Match Face Normals** points them in the same direction. A positive **Gap** moves the source plane along the destination's outward normal. Press Return or leave the field to commit the gap.
- **Edges** bring the midpoints of two straight edges together and match their directions. **Reverse Edge Direction** points the source edge the other way.
- **Points** bring two solid corners together and preserve the component's rotation.

Choosing the destination checks the exact placement and opens **Current** and **Proposed**. **Back to Placement** lets you adjust the references or options. **Apply Placement** saves the static pose in one Undo step. Use **Free Move** to return to the numeric controls and viewport handles, or **Cancel Placement** to discard the proposal.

## Preview and apply

Read the status beside the tool name. **Preview ready · Not applied** means you can inspect the result before committing. **Showing last valid preview** means the shape still reflects an earlier input. Correct the highlighted field and wait for the preview to update before applying.

![An invalid extrusion distance with the previous shape still visible and Edit Distance in the toolbar](screenshots/workspace-correction.png)

**Try it.** While editing a fixed-depth extrusion, enter a negative distance. Click **Edit Distance** in the toolbar, enter a valid depth and preview again. For other numeric errors, look for **Go to Field**. When available, **Show Inputs** returns to the original geometry. **Cancel** discards the edit.

- Use **Model** to revolve a sketch around a construction line, combine active bodies, finish edges, or move and rotate a body. Choose the result mode and target in the inspector, then preview and apply. Drag across a numeric modeling value or its adjacent arrows to scrub it. Click the value to type. Option makes fine steps on dimensions and angles. Shift makes coarse steps on dimensions, angles, and counts. Once a preview is active, later edits update it automatically. Use **Show Inputs** in hole and edge commands to return to picking the original geometry.
- A feature with several output bodies reports their total volume in Preview and after Apply. Expand **Result bodies** to see each volume. Select a body in the navigator to inspect its dimensions. A command that edits one body asks you to choose a target when the selected feature has several outputs.
- New and changed bodies appear amber in shaded and Blueprint previews. If a command changes a hidden body, its result appears temporarily in Preview. The inspector reports how many bodies the command removes.
- Click a visible sketch outline to select it. In **Extrude**, **Cut**, or **Revolve**, click an outline to choose that profile. In **Revolve**, the selected profile's amber construction lines can also be picked as the axis.
- Choose **Edit Profile** beside the profile selector to revise a sketch while drafting an **Extrude**, **Cut**, or **Revolve**. **Cancel Sketch** restores the operation and its preview. If the draft contained a rejected input, it restores the previous preview and keeps Apply disabled. **Finish Sketch** saves the sketch and returns to the same operation settings. Choose **Preview** to evaluate the revised geometry.
- After an upstream sketch edit causes a saved **Extrude**, **Cut**, or **Revolve** to fail, select the failed feature to see the flagged curves. **Fit Selection** frames them. If the source sketch is hidden, the diagnostic reveals it while the failed feature is selected. Choose **Edit Feature → Edit Profile** to carry the error and curve highlights into the sketch editor.
- Click the cursor button beside **Target** to pick the body to modify. In Boolean, **Pick Tools** selects the other bodies. The target is blue and the tools are amber. The menus can also assign named hidden bodies. In Section view, clicking a cut surface in body-picking mode selects the body it came from.
- After Preview, the target picker shows the input bodies. Escape returns to the preview when the inputs are unchanged. If the new target cannot produce a result, the last valid preview stays visible and **Apply** stays disabled. When a finish needs replacement edges, MacCad shows the new target until you fill those edge slots.
- An invalid number or selection is marked in the inspector. If a new input or solid fails, MacCad keeps the last successful preview visible and labels it **Previous preview**. **Apply** becomes available again after the current inputs produce a valid solid. A rejected sketch constraint highlights its dimension and affected geometry while keeping the last solved shape.
- When a dragged value reaches its limit, drag back through the extra travel to lower or raise it again. Returning to the starting value during the drag restores its original expression and preview.

## Drag a modeling tool onto geometry

Drag **Extrude** from the toolbar into a closed region of a visible sketch. The viewport names the target at the pointer. If the sketch has several regions, MacCad uses the one you drop inside. Drop into the material around a hole to preserve the opening.

Drag the **Fillet** or **Chamfer** icon next to **Hole** onto a visible sharp edge. The drop opens the normal preview with the picked edge and its body already selected. Edit the depth, radius, or distance in the inspector, then choose **Apply**. Press Escape to cancel. You can also click the toolbar controls or use **Model** and choose the inputs in the inspector.

## Act on a part in the viewport

Select a part to show its available actions. Right-click the part for the full menu, or press **Shift-F10** with viewport focus to use the current selection. Double-click a supported cylinder or fillet to [change its dimension](#edit-a-face-on-the-model). Double-click a flat face or choose **Edit Base Feature** to open the original Extrude or Revolve, even after a later operation moves or cuts the part. **Sketch on Face** opens a sketch on a selected persistent planar face. A section cap supports part actions through the body it cuts.

**Hide Part** and **Isolate Part** change the view in this window. Use **Restore Hidden Parts** or **Exit Isolation** to bring geometry back. To save visibility with the document, use the visibility controls in the navigator. Drag with the right mouse button to pan.

**Delete Base Feature…** lists how many bodies the feature creates before asking for confirmation. The source sketch remains in the timeline. If dependent features lose references, review the proposed change before keeping it. Undo restores the feature and its bodies.

## Edit a face on the model

Open a copy of the [Counterbored Mounting Plate](../Examples/02%20Counterbored%20Mounting%20Plate.maccad). Work in **Model** with Section and Blueprint off.

Select one face to see its tools along the bottom of the viewport. **More** holds additional tools and part actions, including **Hide Part** and **Isolate Part**. In a narrow window, look there first if a button is missing.

1. Click the top of the plate away from the holes. A leader connects the selected face to **Depth · 10 mm**. Choose **Edit Depth** and type **17 mm**, or drag the same face upward.
2. Pause after typing. **Live preview** rebuilds the solid and all four counterbores follow the new top surface. Expand **Rebuilt with this edit** to inspect dependent features. For a slower model, turn off **Live preview** and press Return or choose **Preview** when ready.
3. Toggle **Overlay original** to compare the amber original with the proposed solid. Switch between **Current** and **Proposed** for a separate look at each version.
4. Choose **Apply** to keep the edit in one undo step. Choose **Cancel** to return to the original plate.

[![Depth label attached to the top face of the plate](screenshots/direct-depth.png)](screenshots/direct-depth.png)

[![A 17 mm preview with the original 10 mm plate overlaid in amber](screenshots/direct-preview.png)](screenshots/direct-preview.png)

To change the seats instead, cancel the depth preview. Click the cylindrical wall of one counterbore, choose **Edit Counterbore Diameter** and change **10 mm** to **14 mm**. [All four seats widen](screenshots/direct-diameter.png) while the through holes retain their linked diameter.

**Choose the scope of an edit.** The dimension button edits the feature that drives the face. The **−** and **+** buttons step a numeric length by 1 mm or 1/16 inch. For formulas, edit the expression or choose the parameter you want to change. MacCad only offers a driving dimension when it can trace the face to its source.

For a local change, choose **Move Face** on a plane or **Resize Face** on a cylinder. These add a separate feature and also work on supported imported solids. The face editor shows the original outline in cyan and the proposed outline in gold. Check the volume change before choosing **Apply**. To replace a plane, Shift-click a second plane and choose **Model → Replace Face**. **Sketch**, **Hole** and **Engrave** use the picked plane. **Thread** and **Wrap** appear on eligible walls.

| Select a face | What you can change |
| --- | --- |
| Cylindrical wall | Double-click to edit the diameter of a custom hole, counterbore, circular extrusion, gear bore or hub when MacCad can identify its driver. |
| Fixed-depth extrusion end | Drag the selected face along the extrusion direction. On a two-sided extrusion each end controls its own depth. Symmetric extrusion changes the total depth. |
| Flat blind-hole floor or counterbore seat | Drag into the part to deepen the cut. |
| Constant-radius fillet | Select the rounded face and click **Radius**, or double-click the face. The edit applies to all edges in that fillet feature. |

Drag elsewhere to orbit. If you are looking directly down the drag axis, orbit to an oblique view. When a dimension uses a named parameter, click the value and choose the parameter or feature formula explicitly. A parameter change can affect several parts. For locked or linked sketch circles, unsupported faces and imported geometry, use the source sketch or the appropriate feature command.

### Align a depth to a neighboring face

Make a flush fixture in [06 Modular Pin Fixture](../Examples/06%20Modular%20Pin%20Fixture.maccad). The pins start 12 mm above the plate.

1. Select the plate’s top between the pins. Drag upward until the depth reads **22 mm**. A dashed guide connects the new surface to a pin top. Hold **Option** during the drag to move freely.
2. For the same result without dragging, choose **Edit Depth → Align to parallel face** and pick the **22 mm** entry. The menu shows the new driving dimension. On a symmetric extrusion that is the full thickness.
3. Check the overlay. The plate should now meet all twelve pin tops. Choose **Apply**, then press **⌘Z** to restore the original plate.

![The fixture base previewed at 22 mm with a dashed guide to a pin top.](screenshots/depth-alignment.png)

Alignment sets the depth once. It leaves the original feature in control and creates no permanent constraint. The menu groups coplanar targets and offers up to 24 planes from nearby visible solids. Hide distracting parts to narrow the search. A face driven by a formula or shared parameter keeps its expression and does not snap.

Through MCP, use `maccad_edit_face` with the document, revision, `operation: "alignDepth"` and the authored `support` selector from `maccad_get_topology`. Read `targets` for each candidate’s `depthMM` and signed `travelMM`. Repeat the call with its `alignmentFace` and `preview: true`. To apply, send the same request with `preview: false` at the original revision.

## Engrave a planar face

Put a part number on a plate or sign a dial like [Aurelia](../Examples/collections/clocks.md#218-aurelia-chronograph). Choose **Model → Engrave Text…**. Click a flat face or choose a row in the inspector and press **Use Face**. You can also select a face with a persistent reference before opening the tool. Enter a short single-line inscription, choose a typeface and set the cap height and cut depth in millimeters. Adjust the horizontal and vertical offsets from the face centroid along the local sketch axes. A positive angle turns the text counterclockwise in that plane.

**Check Fit** evaluates the cut and reports the volume removed. If lettering misses the stock, crosses a hole or breaks through, move it or reduce the size or depth. **Engrave** adds a face-supported **Lettering** sketch and an **Engrave** cut in a single undo step. Select either feature and use **Edit Engraving…** to regenerate the text. The stored contours reopen without a font installation. Choose a replacement if the original font is unavailable when editing.

The tool uses individual glyph outlines and straight segments for curves. Keep the inscription within 40 UTF-16 units and 1,024 segments. Choose lettering that needs no complex shaping. For a cylindrical wall, choose [Wrap on Cylinder or Cone](#wrap-on-a-cylinder). Offsets locate the original outline, which subsequently follows the face’s sketch frame. Use the engraving editor for changes to keep the outlines and text together.

## Wrap on a cylinder

For a graduated scale, a raised diamond grip or a repeating ornament, see [Sestante Tuning Dial](industrial-design.md#change-the-scale).

[Verona Dial](../Examples/257%20Verona%20Dial.maccad) uses two wraps. The brass name ring carries raised letters and the green scale has recessed ticks. Each wrap changes the solid itself, so the detail travels with a STEP export.

1. Select a smooth outside cylindrical face with two complete circular rims. Choose **Model → Wrap on Cylinder or Cone…**.
2. Choose **Text** for an inscription or **Sketch** to link an earlier closed profile. Set the typeface and cap height for text. For a sketch, draw in developed millimeters with the origin at the desired anchor. Horizontal distance follows the circumference and vertical distance follows the axis. Edits to the sketch rebuild the relief.
3. Choose **Emboss** to raise the surface or **Deboss** to cut into it. Enter a positive radial depth. Keep the complete outline between the rims and narrower than a full turn. Avoid crossing or touching contours. A hole inside a letter stays open.
4. Set **Around axis** to place the lettering. On an upright cylinder, −90° faces −Y and 0° faces +X. **From mid-height** slides it along the axis. **Rotate outline** tilts it on the unrolled surface.
5. Choose **Preview** to check the outline and volume change. Choose **Apply**. To revise, select the **Wrap** feature in history and reopen **Model → Wrap on Cylinder or Cone…**.

The tool supports up to 128 contours with 1,024 vertices in total. Curved source outlines are sampled before mapping to the cylinder. Use a separate uninterrupted wall for a second wrap, or combine the outlines in one sketch. [Drive the same edit through MCP](mcp.md#wrap-on-a-cylinder).

## Wrap on a taper

[Torino Crown](../Examples/262%20Torino%20Crown.maccad) uses two different walls. Raised letters follow the cylindrical blue band, and one outlined motif repeats around the brass frustum.

1. Pick a complete, uninterrupted external conical or cylindrical face. Choose **Model → Wrap on Cylinder or Cone…**. Choose **Text** or link an earlier closed **Sketch**.
2. Set **From mid-height** in millimeters along the axis. The horizontal size is measured around the circumference at this height. The vertical size follows the wall’s slant. The design narrows toward the small end of a taper.
3. Use **Zero direction** to project +X, +Y or +Z onto the plane perpendicular to the shaft. Avoid a direction parallel to the shaft. **Reverse axis** swaps the ends and reverses the positive angle direction. This works on shafts outside the standard planes.
4. Set **Scale** or **Mirror horizontally**. The **Origin** anchor preserves the source coordinates. **Left**, **Center** and **Right** align the corresponding point at the middle of the scaled outline’s height. **Rotate outline** then turns it around that anchor.
5. Select **Measure depth normal to wall** for a constant depth perpendicular to the sloping surface. Leave it off for radial depth. Keep both the base and the top of the relief inside the rims and clear of the apex.
6. Choose **Pattern → Copies per row** from 1 to 120. Keep the outlines clear of one another across the seam. Stay within 1,024 source vertices and 2,048 repeated vertices. Choose **Preview**, orbit the result with the slider or choose **Top**, then **Apply**. Reopen the same feature to change the number of copies. [Try it through MCP](mcp.md#wrap-on-a-taper).

## Program a wrapped pattern

Open [Orfeo](../Examples/collections/music.md#266-orfeo-music-box). Its brass drum carries ten tracks of pins, one for each tine. A single **Wrap** controls all 120 possible pin positions. Fifty are deliberately empty.

1. Select the final **Wrap** and choose **Model → Wrap on Cylinder or Cone… → Pattern**. Change **Copies per row** for the number around the wall and **Rows** for the number along its axis. Their product can be at most 120, including empty cells.
2. Keep **Full turn** for equal spacing around the wall. Turn it off to set a signed **Pitch** for a partial arc. The first copy stays at the placement angle. The last must fall short of a full turn.
3. Set **Axial step** in millimeters. Rows straddle the axial offset. A negative step reverses their order. Each row on a cone measures outline width at its own radius.
4. Set **Phase per row** to advance each track around the wall. Try one copy per row and an increasing phase for a single spiral of marks. **Stagger alternate rows** adds half a pitch to every second track. **Rotate per row** progressively turns the outline itself in its own plane.
5. Select a cell to leave it empty or restore it. Cell numbers count around each row from 1 before advancing to the next row. Use **Restore all** to fill every position. In Orfeo, restore all pins, set phase to zero and choose **Preview**. The pins line up across the barrel. Choose **Apply**.

Keep the complete relief between the rims. Outlines can interlock, but neighboring reliefs cannot touch or overlap, even across the angular seam. Use at most 1,024 source vertices and 2,048 repeated vertices in the occupied cells.

## Dimensions and parameters

- Select a committed feature to see its modeling parameters in the inspector. Drag a highlighted value to preview a change, or click the value to edit it directly. Apply records one feature edit, and Escape cancels the preview. To change the result mode of an Extrude, Revolve, or Sweep, choose **Edit Feature** and change **Result**. Join and Cut update the selected target. The downstream review identifies any later feature that uses a body made unavailable by the change. Switching back to **New Body** restores matching bodies and their references, including after reopening.
- When a later operation moves a body, **Edit Feature** and **Show Inputs** bring its earlier geometry into view if it is offscreen. The first preview brings the replayed result into view. If MacCad reframed the command, **Cancel** returns to the original view.
- Drag a linked modeling value in the feature inspector or active command to add an adjustment to its expression. For example, scrubbing `plate_thickness` from 8 mm to 10 mm gives `plate_thickness + 2 mm`. The named parameter still drives the result after Apply. Dragging back to the starting value restores the starting expression.
- Type arithmetic directly into sketch and modeling dimensions. For example, `1 in / 2 - 4 mm` gives 8.7 mm, `360 deg / 8` gives 45°, and `(6 + 2) / 2` gives a pattern count of 4. A length with no unit uses the document units. To give a fraction its own unit, type `(1 / 8) in`. A committed feature stores the evaluated value.
- Choose **Model → Parameters…** to define a named length, angle, or number. Use a name in a driving sketch dimension or modeling field. For example, define `stock_width` as `60 mm`, use it for the width of a dimensioned rectangle, and enter `stock_width / 6` as the extrusion distance. Drag a value in the parameter ledger to start a live preview, or click it to edit the exact expression. Option makes fine steps and Shift makes coarse steps. Adjusting a computed value adds an offset while keeping its named references. After typing an expression, choose **Preview**, then switch between **Current** and **Proposed** to compare the solid. **Apply** commits the changes in one undo step, and **Cancel** restores the committed geometry.
- Use **Filter parameters** to find a parameter by name. For example, searching for `stock width` shows `stock_width`. Change or clear the filter as you edit different parameters. Preview and Apply evaluate all draft edits together. A parameter link in the **Uses** list scrolls to that parameter and clears the filter if needed. **Add Parameter** remains available above the list.
- Click a parameter name to rename it. **Apply** updates its references throughout the document in one undo step. Click the link count beside a parameter to see dependent parameters, features with linked formulas, and later features that use their results.

### Drive a mechanism with formulas

In the [Alula Scissor Lift](../Examples/collections/mechanisms.md#175-alula-scissor-lift), one angle raises the table and moves the sliding pins. Open **Model → Parameters…** and choose **Functions** (ƒ) for a worked example with selectable expressions. To recreate the lift calculations, add these four parameters in order.

| Name | Kind | Formula | At 24° |
| --- | --- | --- | --- |
| `arm` | Length | `130 mm` | 130 mm |
| `tilt` | Angle | `24 deg` | 24° |
| `span` | Length | `arm * cos(tilt)` | 118.761 mm |
| `rise` | Length | `arm * sin(tilt)` | 52.876 mm |

Use `span` for the horizontal distance between the lower pins and `rise` for the vertical distance between the lower and upper pins. Set `tilt` to **54 deg** and choose **Preview**. The lift gets taller as the pins move closer together. Choose **Apply** to keep the position.

| Function | Input and result | Try it |
| --- | --- | --- |
| `sin`, `cos`, `tan` | An angle gives a number. Bare literals use degrees. | `80 mm * sin(30 deg)` gives 40 mm. Use a named length or include the length unit. |
| `asin`, `acos`, `atan` | A number or ratio gives an angle. | `atan(rise / span)` recovers the arm angle. |
| `sqrt` | Square root of a nonnegative value. Unit powers must be even. | `sqrt(span * span + rise * rise)` gives the 130 mm arm length. |
| `abs` | Magnitude with the same units. | `abs(rise - span)` gives the absolute difference. |

Use lowercase function names. The editor flags invalid values such as `tan(90 deg)`, `asin(2)` or `sqrt(-1)`. For a complete modeling plan see [Use formula functions with MCP](mcp.md#use-formula-functions).

### Repair a missing parameter link

Use **Model → Parameters…**, then remove the parameter and choose **Preview**. Review any affected features before applying the deletion. MacCad keeps the original link in each expression, including when another parameter later uses the same name. Affected features show a repair diagnostic. Independent solids can still rebuild and export, and the part remains saveable.

Under **Missing Parameter Links**, choose **Rebind…** and select a current parameter. MacCad updates the affected parameter formulas, sketch dimensions, modeling inputs, and saved drawing section expressions together. Choose **Preview** to check the result and **Apply** to commit one Undo step. You can also replace an individual expression where it is edited.

### Edit a dimension in the viewport

1. In the shaded Solid viewport, select a visible part or a feature in the navigator. Click its dimension in the top-left of the viewport. Selecting the part shows the latest supported feature on that part. Select an earlier feature in the timeline to edit its dimensions.
2. If the dimension uses a named parameter, choose **Feature formula** to change this feature or choose the parameter to change its shared value. Expand **Affects … model items** to see what follows that value. Open **Parameters** to unlock a parameter or edit the sources of a derived parameter.
3. Enter an expression and choose **Preview**. Switch between **Current** and **Proposed** to compare the native solids. Choose **Apply** to commit one Undo step, or **Cancel** or Escape to close the editor. A failed rebuild keeps the previous preview available and disables Apply.

The viewport editor supports distance Extrude, Revolve angle, custom Hole diameter and blind depth, Fillet radii, and Chamfer distances and angle. Use **Edit Feature Details** for end faces, catalog hole sizes, selection, and other operation settings.

### Drag the Extrude depth

1. Open an **Extrude** with **Fixed Depth** and choose **Preview**. Drag the blue arrow along the sketch normal to change the depth. If the arrow is hidden because you are looking along it, orbit the view.
2. In **Two Sides**, drag either arrow to edit its side. In **Symmetric**, the shown value is the total depth across both sides. With the viewport focused, arrow keys step the selected depth by 1 mm. Hold Shift for 10 mm steps.
3. Release the arrow to keep the proposed depth in the editor. Press Escape during the drag to restore the starting preview. **Apply** commits the checked solid in one Undo step.

Use the inspector to edit a linked depth or to set the termination for **Through All** or **To Face**.

### Check product options

[Mirzam Slotted Crank](../Examples/collections/mechanisms.md#224-mirzam-slotted-crank) has a 16 mm grip for a travel case with 19 mm of headroom. Its 22 mm grip fits a deeper case with 25 mm of headroom.

1. On a copy, press **Command-K**, open **Product Configurations** and select **Travel case** and **Extended grip**. Choose **Compare**. Preview each row to see the height change.
2. Open the **Extended grip** row menu, choose **Edit…**, change `shallow_case` from **0** to **1** and choose **Save Changes**. Compare again. The row explains that `long_grip` excludes `shallow_case`. You can keep an incompatible row for repair. MacCad blocks its preview, application and configuration exports. The valid row still works.
3. Open **Compatibility Rules** and remove the exclusion in the draft. **Option check** now shows that the 22 mm grip exceeds 19 mm of headroom. Choose **Cancel** to leave both rules intact. Set `shallow_case` back to **0** and compare again.

Choose **Add Rule** to compare two parameters. **Must be less than** requires a positive difference. **Must not exceed** allows equality. Both require matching parameter types. **Requires** and **Excludes** take two Number parameters with 0 for off and 1 for on. When the first is on, the second must be on for **Requires** or off for **Excludes**.

Choose **Apply Rules** to store up to 32 checks together in one undoable edit. Rules follow renamed parameters and flag deleted references. They run when rebuilding saved configurations. Direct edits to the working model remain independent. Run **Compare** for the geometry check after the option check.

### Compare product configurations

1. Define the part's dimensions in **Parameters**. Use the lock control on parameters that should keep their current definitions across variants.
2. Open **Product Configurations** with Command-K. Choose **Save Current…** to save the unlocked formulas under a name. Select a saved configuration to edit its name and formulas or recapture it from the current model.
3. Select up to eight saved configurations and choose **Compare**. Each row shows its rebuilt bodies, sizes, and volumes or reports what needs repair. Select a successful row and choose **Preview** to inspect it in the viewport.
4. Choose **Apply** to switch to the previewed variant in one undoable edit, or **Cancel** to close comparison. Save the document to keep the configuration list.

Parameter renames carry through to saved formulas. Newly added parameters keep their current values when a variant is recalled. After removing a captured parameter or locking it, recapture any affected configuration you want to reuse. A document can store up to 16 configurations.

In [Monarch](../Examples/collections/lathe.md#204-monarch-toolroom-lathe), compare **32 mm stock** with **40 mm stock**. Both rows should show 567 bodies. MacCad shares unchanged display meshes across the live document and its previews. Multi-row comparisons share a budget of 250,000 extra display triangles and 64 MiB of additional mesh data. For a large assembly such as Tempesta, select just one row and choose **Compare**. A single row can add up to 1,000,000 display triangles and 256 MiB.

After each selected configuration compares successfully, choose **Export STL Archive…** to save a ZIP. Each variant includes a separate binary STL for every active solid, including hidden bodies, in its modeled position. The manifest records the variant formulas and native and STL measurements in millimeters. Export keeps the current design and comparison available. If a distant part loses too much coordinate precision in STL, move it closer to the origin and compare again, or use STEP for that geometry. Archives are limited to 64 MiB.

### Edit a design table

Open **Product Configurations → Design Table…** on a copy of First Plate. Add two rows named Light and Heavy. Set `plate_thickness` to **8 mm** and **12 mm**. Choose Finish and use **Add Column** for Plate. Pick Turned Aluminum for Light and Turned Brass for Heavy. Add density values of 2700 and 8500 kg/m³ if you want mass to change with the finish. Save the table, compare both variants and apply Heavy. Reopen to see the thicker brass plate.

Each row can also turn features or components on or off. An empty choice inherits the current model, so explicitly set both states when switching between variants. Keep dependent features together. The table validates the definitions as a batch. Compare to rebuild the solids and diagnose incompatible geometry before applying a row.

### Derive a family of assemblies

Open [Galvani](../Examples/collections/machine-tools.md#294-galvani-five-axis-machining-center). Choose **Product Configurations → Design Table…**. Production has a 38 mm gauge. Service inherits that gauge and overrides the guard flag. Large taper inherits the guard and sets its own 40 mm gauge.

1. Change Production to **39 mm**. Save the table and compare all three rows. Production and Service now share the new gauge. Large taper remains at **40 mm**. Preview Service to see the entire enclosure branch disappear.
2. Pick a saved row under **Derived from** to inherit its captured dimensions. Click the link next to a cell to use its own formula, or relink it to follow later parent edits. The Design Table keeps the local formula for when you unlink it. The parent must remain in the document until its children are detached.
3. Give each row its own **Part number**. Enter custom **Properties** as one `key=value` pair per line. Child properties override matching parent keys. Use `title` for the sheet title. [Export drawings and BOMs together](shop-drawings.md#export-a-drawing-set-for-multiple-configurations).

Use **Add Column** for assembly and geometry choices.

- **Component** or **Feature** can follow a Number parameter with **If**. Its formula must evaluate to 1 for enabled or 0 for suppressed. A component choice includes all descendants.
- **Joint Position** sets the primary coordinate in degrees or millimeters within the joint's stops. Try **Main pivot** at 0° and 30° in **224 Mirzam Slotted Crank**.
- **Pattern Count** sets a free instance count or the column count of a rectangular pattern. Configure the driving parameter instead if that field already has a formula.
- **Substitute** suppresses a component branch and enables a different branch already positioned in the model. Set up the reverse pair on the independent return row. This does not remap mates to unrelated geometry. Compare both rows and resolve missing supports before exporting.

A blank option follows its parent, then the active model. Use explicit choices on independent rows for repeatable switching. Table edits are applied together. Duplicate part numbers, cycles and conflicting suppression targets are rejected.

### Export one configuration for fabrication

1. Compare the configurations and choose **Preview** on the variant you want to send.
2. Under **Fabrication Package**, choose the **Drawing Body**. MacCad selects it automatically when the variant contains one solid. The drawing uses that body's assembly position and a horizontal section halfway through its world Z extent.
3. Choose **Export Fabrication Package…** and save the ZIP. MacCad rebuilds the variant and verifies the geometry during export. Use **Cancel** in the export progress to stop before publication.

Unzip the archive and open `project.maccad` to continue editing the variant. Keep that package intact because it can contain embedded imported geometry. Use `model.step` for CAD exchange, `stl/` for one mesh per active solid, `drawing.svg` for the selected body's orthographic views, section and verified hole callouts, and `parts-list.csv` for all active solids. The proof in `manifest.json` ties the files to the exported variant and each stable body identity. STEP and STL include hidden solids and use the saved assembly positions.

The fabrication package supports up to 64 solids and a 64 MiB ZIP. If the export reports an invalid body, insufficient mesh precision, or an unavailable drawing annotation, fix the indicated issue and compare again. Some modeled helical parts can exceed the STEP round-trip tolerance. For those parts, use the regular STEP export when you need a STEP file. Export keeps the live model and its history available, and a failed or canceled export preserves any existing ZIP.

## Run manufacturing checks

1. Choose **Model → Manufacturing Checks** or open it from Command Search. Pick **FDM**, **CNC**, or **Laser**, set the thresholds for your setup, and choose **Check**. The report includes active solids at their assembled positions, including hidden solids.
2. Select a finding to highlight its bodies. **Fit Finding** frames those bodies. Use **Show Feature** to locate the authored operation when the finding has one. Closing the inspector restores the previous view and selection.
3. For a supported dimension change, choose **Preview Correction**. Switch between **Show Current** and **Show Preview** to compare the model. Choose **Apply Correction** to keep the verified edit in one Undo step. A correction sets the selected feature field to the proposed value. Its shared parameter definitions and other bindings remain available.

- **FDM** measures downward-facing display facets above each part's own lowest world Z. The overhang angle is measured from the horizontal build plane. Review support structures and bridging separately.
- **CNC** compares authored Hole shaft diameters with the selected tool and marks blind holes deeper than four shaft diameters for reach review. On retained round entrances of single-stock holes, MacCad checks straight tool access in the assembled pose and measures blind floors along the drill axis, including the point of a conical drill. A neighboring cover can obstruct a hole even if you normally machine it before assembly. Check holders, fixtures, through-hole reach, grouped cuts, general pockets and side-wall breakout separately.
- **Laser** checks retained axial extrusions and straight through-cuts. For verified sheet bodies, the trimmed end profiles coincide through the thickness and enclose the expected volume. Review stock, kerf and local web sizes before cutting.

All three reports screen authored shell walls and floors, thin profiles, hollow sweeps and lofts, coils, fitted walls, fit clearances, unmodified extrusion thicknesses and positive-volume solid interference at the current pose. Later cuts can change the actual section. A native clearance preset on single stock also checks for a matching socket-head shaft reaching its seat. Review custom screws, imported fasteners and intentionally empty seats yourself. **Check Incomplete** lists any geometry or limits that prevented full screening. These checks cover the documented geometry and setup assumptions.

### Try the checks on two parts

1. Open [Rounded Aluminum Enclosure](../Examples/04%20Rounded%20Aluminum%20Enclosure.maccad). Run **CNC** with a **4 mm** minimum wall. Select **Thin authored section** to inspect the 3 mm shell. Change the threshold to **3 mm** and run again. The finding clears.
2. Open a copy of [Alphecca Sliding Clamp](../Examples/191%20Alphecca%20Sliding%20Clamp.maccad). Suppress **Slide far**, then run **CNC**. Inspect **Check unused M6 seats** on **Slide holes**. Restore the screw and recheck. Hiding a screw keeps it in the assembly and the review.
3. For MCP, call `maccad_manufacturing_checks` with `action: "review"`, `process: "cnc"`, the current revision and optionally `minimumWallMM` and `toolDiameterMM`. Inspect `manufacturing.findings` for each `nextStep`. Hole findings can carry one-based `positions` and matching world-space `pointsMM`. Check `complete` before accepting a review. Access screening allows 512 entries and 1,024 native segment probes. [Run both exercises on disposable copies](../Scripts/verify-manufacturing-checks.py).

On large assemblies the interference check can rule out separated pins, bores and nested rings even when their bounding boxes intersect. MacCad compares conservative radial bounds around a common axis. Any pair it cannot rule out still needs a native solid comparison. The limit of 256 such comparisons remains in effect. A complete check of the [Sirius impeller](../Examples/collections/flow.md#104-sirius-impeller) includes all 114 solids.

## Solid appearance

To compare finishes, open [Kitalpha Regulator](../Examples/collections/clocks.md#168-kitalpha-regulator) and recall **Emerald dial**. Return to the model, select **Chapter ring**, then choose **Appearance → Anodized Blue** in the inspector. Recall **Emerald dial** again. The same light now falls on a blue metal ring. The green bridge inlays keep their original finish.

The swatches show the color and a preview of the highlights. Choose **Default** to restore the original model or imported color. The assigned finish stays with the body after geometry edits and reopening. Use Mass Properties to enter density separately.

| Finish family | Choices |
| --- | --- |
| Steel, iron and light metals | Steel, Polished Steel, Cast Iron, Aluminum, Brushed Aluminum, Brushed Titanium |
| Warm metals | Brass, Copper, Satin Bronze, Polished Gold |
| Turned metals | Turned Aluminum, Turned Steel, Turned Brass |
| Clearcoat paint | Cobalt Metallic, Garnet Metallic, Pearl White |
| Anodized | Black, Blue, Red |
| Ceramic and enamel | Ceramic Ivory, Racing Enamel |
| Polymers | Plastic, Textured Nylon, Rubber |

**Turned Metals** follow axis-aligned shafts, collars and discs. MacCad estimates the spindle axis from the two nearly equal radial dimensions of the body's bounding box and defaults to Z when the result is ambiguous. Look for concentric tool marks on the end faces and fine bands around the sides. In [Photo Studio](inspection-and-exchange.md#photograph-a-part-with-gallery), rotate the lights to sweep paired highlights across the face. Compare the horizontal [Riverton spindle](../Examples/collections/machine-tools.md#199-riverton-lathe-spindle) and the vertical [Syrma rotor](../Examples/collections/studio.md#177-syrma-trim-rotor).

**Clearcoat Paint** places a glossy transparent layer over the colored base. On the [Merak fairing](../Examples/collections/transport.md#169-merak-fairing), watch the light catch the shoulder as you orbit. The clear layer reflects the color of the lights, even over deep blue or red paint. Zoom in to see fine flakes. Lower **Softbox Reflections** to soften the effect.

![MacCad close-up of parallel brush marks on a titanium washer and fine stippling on a nylon washer](screenshots/titanium-nylon.png)

**Brushed Titanium** and **Textured Nylon** show fine detail as you zoom in. At a distance the grain fades to keep edges clear. The new finishes, including **Satin Bronze**, **Polished Gold**, **Anodized Black**, **Anodized Red**, **Ceramic Ivory** and **Racing Enamel**, require MacCad 0.6.0 or later. [Compare finishes through MCP](mcp.md#compare-body-finishes).

Choose **Custom Finish…** to fine-tune a preset or edit an existing custom finish. A custom finish copies the color, metallic value and roughness. Choose a surface to add machining marks or a coating. Choose an opaque color or type a six-digit sRGB value like **#FFA811**. **Metallic** shifts from painted plastic at 0% toward reflective metal at 100%. Low **Roughness** gives sharp highlights. Raise it for a satin or matte finish. The viewport previews each change. Choose **Apply** to keep it in one undo step or **Cancel** to leave the part alone.

Try the [Pictor sample dial](../Examples/collections/inspection.md#95-pictor-sample-dial) to compare twelve finishes side by side. The color and surface values travel with the document. STEP export retains any original imported colors.

### Finish the Ascari chassis

[![Chicane view of the red nose, gold rim and woven suspension links](../Examples/screenshots/270-chicane.webp)](../Examples/collections/transport.md#270-ascari-front-suspension)

On a copy of [Ascari](../Examples/collections/transport.md#270-ascari-front-suspension), select **Survival cell** and open **Custom Finish…**. Leave **Surface** on **Twill**. Change **Weave angle** from **30°** to **−30°**, then zoom in under a reflection in [Photo Studio](inspection-and-exchange.md#photo-studio). Change **Grain size** to adjust the width of the bundles. **Milled** offers the same controls for the direction and spacing of machining marks.

In the **Motorsport** group, compare **Carbon Twill**, **Slick Rubber**, **Anodized Titanium**, **Forged Magnesium**, **Aurora Pearl**, **Milled Aluminum** and **Rosso Metallic**. Finish changes leave mass and the suspension study unchanged.

### Custom surface textures

In **Custom Finish**, change **Surface** from **Smooth** to **Brushed**, **Turned**, **Textured**, **Metallic flake**, **Polished**, **Anodized** or **Oxidized**. Grain size ranges from 0.25× to 8×. The pattern is anchored in part space. A polished finish tightens reflections, anodizing adds a satin film and oxide patches break up the reflection. The texture changes shading only. Stock, geometry and mass stay the same.

For [Antikythera](../Examples/collections/gears.md#241-antikythera-precision-gearbox) set **Metallic** to 88% and **Roughness** to 35%. Try **#BF7947** with **Oxidized** at 3.5× on the barrel and **Turned** at 4× on the service flange. Finish the inspection bezel in **#0B6768** with **Anodized** at 3×. Open Photo Studio and choose Gallery.

### Match a finish across bodies

Filter the navigator by a body name or component. Scroll down to **Bodies** and open the palette beside the eye. Check the scope and count at the top. A checkmark shows the shared finish. **Mixed finishes** means the bodies have different appearances. Clearing the filter can include **all** bodies, including hidden ones. Choose a preset or **From Document** to reuse a custom finish by its source body. The menu shows one source for each distinct combination of color, metallic, roughness, texture and grain size.

The finish is copied once. You can still adjust any of the bodies independently. **Undo** restores each one's previous finish in a single step. Try [matching all twelve samples on Pictor](../Examples/collections/inspection.md#match-the-pictor-samples).

New **Body Pattern**, **Mirror Body**, **Split Body** and linked instance outputs start with the source body's appearance. Each copy keeps its own setting after that. Editing the source finish later leaves existing copies alone. Temporarily removing a pattern row or hiding a split half preserves its finish for when it returns. **Default** still shows the original model or STEP color.

## Drill a hole or bolt circle

![Choose a flat face from the list or click a drill location directly on the plate](screenshots/workspace-pick-face.png)

**Try the tool first.** Open [First Plate](../Examples/collections/start.md#01-first-plate), clear the selection and press **Command-K**. Type **Hole**, press Return and click the top face where the drill should enter. Set **Diameter** to 5 mm and **Depth** to **Through All**. Choose **Preview** and turn the plate over to see the exit. **Cancel** leaves the plate unchanged.

- To reach a hidden side of a visible part, choose the body in the inspector, select a row such as **Bottom · −Z**, then choose **Use Face**. The row highlights the surface. A hole started this way uses the face centroid when it lies on the face. You can reposition it before previewing.
- **Sketch on Face** and **Engrave Text** use the same picker. Selecting a suitable face first bypasses this step. A selected hole layout sketch still starts a sketch-based hole.
- Press **Escape** while choosing a face to return to your previous selection. If a click misses, try again or choose a row. MacCad only offers flat faces with persistent references on visible solids.

To move an existing hole or pattern to a different entry face, select its feature in History and choose **Replace Face** (**Replace Entry Face** for a To Face hole). Pick a planar face on stock available before the hole. **Preview Repair** rebuilds the part with the saved dimensions and checks downstream features. Choose **Apply Repair** to keep the change in one Undo step. Use **Back to References** to try another face or **Edit Hole** to adjust placement and dimensions. Try [reversing the counterbores on example 02](../Examples/collections/start.md#reverse-the-counterbores-on-example-02).

In the shaded Solid view, select a Hole or a repeated Hole in the feature list. MacCad outlines matching entry rims on the final solid. For a circular pattern, look toward the entry face to see the dashed pitch circle, center and seed marker. The count includes the original seed when its rim survives. Try **Eight crown fixing counterbores** in the Aster example. Use Blueprint to read the drawing callout.

1. Click a planar face where you want the hole and choose **Hole**. You can also choose a face from **Subshape Selection**. Refine **Center X**, **Center Y**, and **Diameter** in the inspector, or click the same face again before previewing. MacCad resolves placement against the chosen entry face and its exact rim, including near a step or on a thin ring.
2. Choose **Blind** for a fixed depth or **Through All** to follow the stock thickness. For a blind hole, choose **Flat** or **Drill Point** under **Bottom**. Drill Point starts at the cylindrical depth and defaults to an included angle of 118°. The angle accepts a named parameter, and the inspector shows **Total depth to tip**. Choose **Counterbore** for a flat seat or **Countersink** for a tapered seat. Enter the entrance diameter and either the counterbore depth or the countersink included angle.
3. Use **Rectangular** or **Circular** in **Pattern** to repeat the hole and its entrance. Set [Grid Angle](#rotate-a-rectangular-solid-pattern), then use **Pick Column** or **Pick Row**. MacCad measures the signed distance from the seed along that grid direction. For a circular pattern, use **Pick Center on Face** to place the orbit center independently of the seed. The guide shows the shaft and entrance outlines at each position. The count includes the seed hole. If the new pick is invalid, the last valid preview returns and Apply stays disabled until you correct the value.
4. For a dimensioned bolt circle, set **Seed Placement** to **Pitch Circle**. Enter **Pitch Diameter** and **Seed Angle** as values or named parameters. The angle starts at the face's local +X and turns toward +Y. Changing **Orbit Center X** or **Orbit Center Y** moves the entire ring. Switching between **Coordinates** and **Pitch Circle** keeps existing formulas when they still place the seed at its current position. If you move the seed, switching converts the new position into the other mode's fields.
5. Choose **Preview**. In **Blueprint**, the leader on a visible entrance rim gives the shaft, depth, entrance dimensions, and the number of pattern positions that cut material. A circular pattern also shows pitch diameter and angular spacing. A rectangular pattern shows the grid size and signed steps. Rotated grids also show the angle and label the steps **Col** and **Row**. The callout lists planned positions and exclusions when they change the cut count. It follows rigid moves and later cuts or edge finishes that preserve the hole cavity. Choose **Apply** to keep the result. Select the Hole in the feature list and choose **Edit Feature** to change its dimensions or pattern.

During an edit, a temporary switch to **Rectangular** or **None** keeps the circular seed placement available. Changing **Placement Origin** during the switch keeps the orbit center in the same place. Returning to **Circular** restores **Pitch Circle** and its formulas when they still fit the seed. If you move the seed onto the orbit center, it stays in **Coordinates**.

For an irregular hole layout, finish a sketch with points, circles, or arcs that locate the holes. The sketch plane can be offset from the entry face and must be parallel to it. Select that face, start **Hole**, and choose **Placement → Sketch Centers**. Choose the **Layout Sketch**, then check the centers you want. **Look at Layout** faces the entry plane and **Edit Layout** opens the linked sketch. The Hole's Diameter and Entrance fields size every opening. Changing the sketch later moves the holes with their selected centers.

If a selected center is deleted, moves off the entry face, or coincides with another, open the Hole with **Edit Feature** or **Replace Reference**. The affected center is flagged in the layout checklist, including when you return from **Edit Layout** after keeping the sketch edit. Choose **Replace Center** on that row and pick an unused point, circle, or arc from the same sketch. The replacement keeps that hole’s position in the selected center order. Preview and apply the repair to keep it.

Use **Change Support** to pick a new entry face. **Back to Hole** restores the previous draft and preview. If the new face makes the center invalid, the last valid cut remains visible and **Apply** stays disabled until the new inputs produce a valid preview.

Set **Depth** to **To Face** to stop at a planar face on the target or another earlier body. Use **Pick End Face** in the viewport and **Fit End Face Bodies** to frame the available stock. The picker shows the target even when hidden. Use **Choose End Face** for a face on another hidden body. Set **End Offset** to leave material with a positive value or extend past the face with a negative value. To measure inward from the hole's entry plane, choose the entry face as **End Face** and enter a negative offset. The offset is measured perpendicular to the face and accepts a named length parameter. Every included copy stops on the same offset plane, so a sloped face can give different depths across a pattern. The plane follows the referenced face through model edits, and Blueprint shows the signed offset. For a blocked end reference, **Replace Reference** opens the end-face picker with the entry face still assigned.

With a counterbore, the sloped plane must clear the entire flat shoulder. MacCad checks the 0.001 mm minimum shaft depth beyond the entrance across the narrower shaft at each included position.

Set **Placement Origin** to **Face Centroid** when the hole or bolt circle should follow the face as the stock moves or changes size. Switching origins keeps the current positions. Use **Center Hole on Face** for a single hole or **Center Pattern on Face** for a circular pattern, or enter offsets from the centroid. The blue cross marks the reference origin. On a ring, the centroid can lie in the opening. A centered bolt circle still places its seed at the pitch radius.

To leave individual positions undrilled, choose **Pick Positions** and click the visible hole centers in the viewport, or uncheck them in **Pattern Positions**. Use the list for centers behind another body or a section cap. An × marks each omitted position. Choose **Done Picking** to keep the selection changes, or press Escape to restore the previous selection. The seed stays included. Omissions follow their row and column or circular instance number when the dimensions change. If a smaller pattern hides an omitted position, growing it again restores that omission. While editing, the rectangular and circular patterns each remember their omissions when you switch modes. **Restore All** clears the current pattern, and **Apply** saves its omissions.

After **Preview**, the **Cut positions** count shows how many copies remove material. Expand **Pattern Positions** to see which rows cut, miss the stock, coincide with the seed, or are omitted. A checked position can still miss the stock. While MacCad is evaluating an edit, the list keeps your omission choices and waits for a valid preview before showing which positions cut.

![MacCad showing a flange with six countersunk holes and its editable circular pattern parameters](screenshots/bolt-circle.jpg)

### Drill through stacked stock

1. Select the planar face where the drill enters. Choose **Model → Hole**, set **Depth** to **Blind** or **Through All**, then under **Entry & stock** choose **Hole Scope → Stacked Stock**.
2. Use **Pick Additional Stock** to toggle bodies in the viewport and **Done Picking** to keep the selection. Press Escape during picking to restore the previous list. **Add Body** includes hidden stock by name. A stack can contain the entry body and up to 63 additional bodies.
3. Set the bore diameter, entrance, and any pattern or sketch-center layout. Depth and entrance geometry start at the one **Entry Face**, even across gaps between plates. With **Sketch Centers**, a center can land outside the entry face if the drill cuts another selected body at that position.
4. **Preview** lists material removed from each body. Every selected body must be cut, and every active position must cut somewhere in the stack. If a body or position misses, fix it before **Apply**. The last valid preview remains available while you edit. Apply updates all selected bodies in one undoable feature.

When you edit the Hole, change the depth, dimensions, or stock selection in the same inspector. **To Face** uses the single entry body. Switching back to **Blind** or **Through All** during the edit restores the selected additional stock.

### Drill from a sketch plane

1. Finish a sketch with points, circles, or circular arcs at the desired hole centers. Select it and choose **Model → Hole**, or open **Model → Hole from Sketch Plane** and choose the layout in the inspector. A sketch on a datum, a raised construction plane, or a supported face can be used.
2. Check the centers to drill. **Plane Normal** sends the drill along the plane’s positive normal. **Reverse** sends it the other way. The arrows start at the selected centers and point in the drill direction.
3. Choose the diameter and **Blind** or **Through All**. The blind depth starts at the sketch plane, including any air gap. A blind hole can have a flat bottom or a drill point.
4. Set **Entrance**. For a **Counterbore**, enter the opening diameter and depth. For a **Countersink**, enter the opening diameter and included angle, then check **Countersink depth**. The seat starts once at the sketch plane. To get the full seat in the top plate, place the sketch directly on its surface. The blind depth must extend at least 0.001 mm past the seat.
5. Choose **Capture Intersecting Targets** to fill **Stock Bodies** with the earlier bodies the cutter would enter, including hidden bodies in the active component. Capture accounts for the seat, direction, depth and drill point. You can also pick stock in the viewport or use **Add Body** to choose it by name.
6. Check the per-body volumes in **Preview**, then **Apply**. Each chosen center must remove material somewhere in the selected stock, and each selected body must be cut. Apply saves the chosen bodies in the Hole feature. Use Capture again to refresh the list after changing the layout, entrance or depth. A failed depth, direction, or stock edit leaves the last valid preview available.

Editing the source plane or moving its selected centers moves the holes on replay. To repair a missing plane, choose an earlier solved sketch and reselect the centers in **Edit Feature**. For **To Face** depth, start the Hole on a face.

Try [Sulafat Lens Mount](../Examples/collections/products.md#189-sulafat-lens-mount). Change `seat_diameter` from **10 mm** to **13 mm**. The six flat-bottom seats stay **4 mm** deep, and the six 90° seats deepen from **2 mm** to **3.5 mm**. Only the Ø6 mm shafts reach the backplate. See [the MCP walkthrough](mcp.md#drill-seats-from-a-sketch-plane).

### Use a fastener hole size

In **Hole Size**, choose a metric coarse, UNC, or UNF size. Use **Preset Type → Clearance** for a normal clearance bore or **Tap Drill** for a smooth pilot bore before tapping. For example, M3 clearance is 3.4 mm, while the 1/4-20 UNC tap drill is 0.201 in (5.1054 mm). Both presets use the catalog diameter in either document unit system. Depth, entrance, and placement remain editable, including sketch centers and rectangular and circular patterns.

Choose **Custom Diameter** to keep the current size as a free dimension, or type or scrub the diameter to switch to Custom as you edit. A drawing adds the preset name when MacCad verifies that the Hole cut the matching bore and that the bore is still present. The ordinary dimension and entrance callouts remain available for geometry with uncertain preset attribution.

### Fit a socket head

Try [Marfik Clamp](../Examples/collections/fixtures.md#190-marfik-clamp). Set `lift` to **12 mm** to raise one screw out of its counterbore. The three other screw heads stay flush with the cap.

1. Choose a planar face or a layout sketch on the surface where the top of the head should sit. Start **Hole** and choose **M6** in **Hole Size**.
2. Set **Preset Type → Socket Head Clearance**. MacCad gives the head and shank the same radial clearance and uses the catalog head height as the seat depth. For M6, that produces a **Ø6.6 mm** shaft hole and a **Ø10.6 mm** counterbore **6 mm** deep. Both leave **0.30 mm** per side around the matching blank.
3. Choose **Through All** or a **Blind** depth beyond the seat. For stacked plates, check the stock list. A sketch plane above the first plate consumes some of the seat depth.
4. **Preview** and **Apply**. Changing **Hole Size** later updates both diameters and the seat depth. Use **Customize Counterbore** to keep the current values and edit the seat separately.

These dimensions describe a nominal fit to [MacCad’s socket-head blank](#insert-a-socket-head-fastener-blank). Check the actual hardware and required tolerances before machining. See [socket-head clearance through MCP](mcp.md#fit-a-socket-head).

## Insert a socket-head fastener blank

1. Choose **Model → Socket Head Fastener Blank** or search for it with Command-K. Choose a **Fastener Size** from the same metric and Unified inch catalog as Hole.
2. Enter **Length Below Head**. It accepts values from 0.1 to 1000 mm and named lengths. With no seat selected, the underside of the head sits on the XY plane. The shank extends along −Z and the head extends along +Z.
3. Choose **Preview**, then **Apply**. The blank is a separate solid with a nominal smooth shank, cylindrical head, and blind hex socket. Use **Edit Feature** to change the size or length. Use the blank for fit and clearance work and the **Thread** tool when the model calls for a helical cut.

### Seat a fastener

In [Alphecca Sliding Clamp](../Examples/collections/fixtures.md#191-alphecca-sliding-clamp), change `station` from **22 mm** to **38 mm**. The red jaw carries two M6 screws with it. Each screw follows a hole rim, so it needs no separate X or Y parameter.

1. For a through hole, select its circular entry edge. For a counterbore, select the small circle where the shaft hole meets the flat floor. Choosing the top lip places the head on top of the plate.
2. Choose **Model → Socket Head Fastener Blank**. Check **Seat Rim**, then choose the fastener size and length. MacCad centers the shank on the circle and puts the underside of the head on the adjoining flat face.
3. Leave **Axial Offset** at zero for seated contact. A positive offset lifts the head away from the face. Use **Rotation** to turn the hex socket or **Flip Fastener** to reverse the shaft direction.
4. **Preview** and **Apply**. Measure clearance against the plate to check the fit. The rim controls placement. The size and length remain independent.

If an edit removes the original rim, edit the fastener and choose another full circle next to one planar face. **Use Origin** detaches the fastener. An open arc or the transition between a cone and a cylinder cannot define a flat seat. See [seated fasteners through MCP](mcp.md#seat-a-fastener).

## Place fasteners through plates

Use **Model → Place Fasteners…** to find a socket-head screw that passes through one or more touching plates. The nominal screw, washer and hex nut use the same sizes as the standard parts catalog. The preview checks for overlap with the assembly, including hidden parts.

1. Extrude a 60 × 40 mm rectangle by 12 mm. Drill two **M6 Clearance** through holes, 30 mm apart, along the centerline. Both should be Ø6.6 mm.
2. Select the circular entry edge of one hole and choose **Model → Place Fasteners…**. You can also pick a body and rim inside the panel. The suggested M6 screw has **0.30 mm radial clearance**. Choose a specific size for nonstandard holes or to distinguish UNC from UNF threads with the same diameter.
3. Enable **Head washer**, **Hex nut** and **Match coplanar holes on this body**. With a 1.6 mm washer, a 5 mm nut and two spare 1 mm pitches, the minimum length below the head is 20.6 mm. The suggested 22 mm screw projects 3.4 mm beyond the nut.
4. Choose **Preview in Model**. Inspect both sets, then keep the change. The six new solids share one undo step. The screw and washer follow the entry rim, and the nut follows the exit rim. Change the plate to 13 mm and recheck the remaining projection.

For a counterbore, select the small rim on its floor. A Ø12 mm washer cannot sit inside a Ø10.6 mm recess. Omit it or change the recess before previewing. Matching covers up to 16 holes with the same diameter, seat plane, direction and bore depth. Resolve unequal grip lengths separately. Blind holes, threaded geometry and interrupted rims need individual review.

Automatic grip includes contiguous plates with equal coaxial through bores in the authored pose. Enter a longer grip to allow for additional material. This adds a fixed offset to the nut. Length and size remain editable values, so recheck them after changing the design. Confirm available screw lengths, real thread engagement, preload and tool access separately. [Place fasteners through MCP](mcp.md#place-fasteners-through-plates).

## Model a thread

1. Finish a shaft or a pilot bore with a continuous cylindrical wall. For an M10 × 1.5 example, start with a 10 mm shaft or an 8.5 mm pilot bore and allow 6 mm for the engagement. Open **Model → Thread** or use Command Search.
2. Choose the target body and its **Cylindrical Wall**. Under **Start Rim**, choose either end of that wall. The rim menu shows each center's world coordinates. The inspector identifies the internal or external form and shows the stock diameter and available length.
3. Choose a metric coarse, UNC, or UNF size, or choose **Custom Diameter & Pitch**. Catalog internal threads match the **Tap Drill** pilot for that size. Catalog external threads match its nominal shaft. Set **Hand** and **Threaded Length**. For a custom size, diameter and pitch accept named lengths.
4. Catalog sizes and left-hand threads use **Entry Relief**. The selected rim must open onto the part surface with enough material around it. Enter a **Start Offset** to move the groove inward. The first groove center lies at the offset plus 0.55 pitch from the rim. Relief threads accept lengths from one to 12 pitches and reserve 0.55 pitch for runout at both ends. A custom right-hand thread with relief off uses the rim-to-depth workflow and accepts up to 32 pitches.
5. Choose **Preview**, then **Apply**. Named lengths can drive the offset and engagement. A rejected size, offset, or replacement reference keeps the last valid preview visible and disables **Apply** until a current preview succeeds. Use **Export STEP** to exchange the modeled 60° thread surfaces. The preset dimensions are nominal.

For a blocked Thread, choose **Replace Reference**. MacCad opens the picker for the unavailable body, wall, or start rim. A rim repair keeps the selected wall and the thread dimensions. Pick a circular end rim in the viewport or use **Choose Rim**, then preview and apply the repair.

## Build a spur gear

1. Press **Command-K** and choose **Spur Gear**. The gear starts at the component’s XY origin and grows along +Z. By default its first tooth points along +X.
2. Choose **Teeth** (12–60) and **Module** (0.5–5 mm). The pitch diameter is the tooth count times the module. At zero [profile shift](#shift-an-external-gear-profile), the tips add two modules to that diameter and the roots subtract 2.5 modules. At 20°, use 18 teeth or more for an unshifted gear.
3. Enter **Face Width** and a **Bore Diameter**. Use zero for a solid center. A bore must leave at least 0.1 mm between its edge and the tooth roots. Check the calculated diameters, then preview and apply.
4. To position a pair, use the same module and pressure angle for both. Start with half the sum of their pitch diameters as the center distance. For an even tooth count on the right, rotate the right wheel through half a tooth pitch (180° divided by its tooth count) to put a gap opposite the left gear’s first tooth. Use **Move / Rotate** for placement.

[Mizar Spur Drive](../Examples/collections/gears.md#142-mizar-spur-drive) places two module 2 mm gears 52.2 mm apart, with the 32-tooth wheel turned 5.625°. Both widths use the same named parameter. Open the [MCP walkthrough](mcp.md#create-and-edit-a-spur-gear) to automate a gear.

The involute flanks use fitted curves with sharp roots. The default profile has zero tooth thinning and no root fillets. Check clearance through the required travel before relying on a fit.

### Cut a bore keyway

Keyways, hubs and spokes work on external spur, helical and herringbone gears.

Open [Alphard Keyed Gear](../Examples/collections/gears.md#211-alphard-keyed-gear) and recall **Keyway** to see how the slot passes straight through the hub while the teeth reverse direction halfway down the face.

1. Press **Command-K**, choose **Spur Gear**, expand **Teeth** and select **External**. Under **Hub & Bore**, set a **Bore Diameter** and turn on **Bore Keyway**.
2. For Alphard’s **22 mm** bore, enter **6 mm** for **Keyway Width** and **3 mm** for **Radial Depth**. The flat of the slot sits 14 mm from the shaft axis, 3 mm beyond the bore radius.
3. Set **Keyway Angle** to **55°**, then choose **Preview** and **Apply**. Positive angles turn from local +X toward +Y. The angle is independent of tooth **Phase**.

The slot stays straight on spur, helical and herringbone gears. Width and depth must each be at least 0.001 mm. Keep the width at least 0.001 mm below the bore diameter and both outer corners at least 0.1 mm inside the tooth roots. To return to a round bore, edit the gear, turn off **Bore Keyway** and apply.

### Extend a gear hub

Use an **Integral Hub** to give a gear more contact with the shaft without widening its teeth. [Thuban Hub Drive](../Examples/collections/gears.md#212-thuban-hub-drive) pairs a steel pinion with a brass wheel. The pinion extends on both sides. The wheel sits flush on one side.

1. Press **Command-K**, search for **Integral Hub**, choose **Spur Gear** and select **External**. To match the pinion, enter **22 teeth**, a **2.5 mm** module, a **16 mm** face width, a **24°** helix angle, **0.15 mm** tooth thinning and a **14 mm** bore.
2. Expand **Hub & Bore** and turn on **Integral Hub**. Enter **26 mm** for **Hub Diameter**, **3 mm** for **Start Extension** and **12 mm** for **End Extension**. The pinion now spans 31 mm from Z = −3 to Z = 28. The teeth still run from Z = 0 to Z = 16.
3. For the matching [bore keyway](#cut-a-bore-keyway), use **4 mm** width, **2 mm** radial depth and **60°**. Choose **Preview**, then **Apply**. The bore and slot pass through both ends.

Set either extension to zero for a flush face. Each nonzero extension can be 0.1–1,000 mm. Keep the outside of the hub at least 0.1 mm inside the tooth roots and leave at least 0.1 mm around the bore and the outer corners of the keyway. Turn off **Integral Hub** to return to two flush faces.

### Make a spoked gear

Open [Denebola Spoked Drive](../Examples/collections/gears.md#213-denebola-spoked-drive) and recall **Open web**. The brass wheel has six straight spokes. Its rounded windows pass straight through the wheel even though the teeth follow a helix.

#### Compare six and eight spokes

1. In the [adaptive workspace](getting-started.md#navigate-the-adaptive-workspace), return to **Model**, select **Bodies → Center wheel** and click **Edit Gear**.
2. Under **Web**, replace the **Spokes** expression `arms` with `8`. Wait for **Preview ready**. The inspector shows **Spokes 6 → 8**.
3. Switch between **Current** and **Proposed** above the viewport. The brass wheel gains two spokes. The keyway, teeth and neighboring gears stay in place.

![Denebola with the proposed eight-spoke center wheel and a summary of the change from six spokes](screenshots/workspace-denebola.png)

Choose **Apply** to keep a fixed count of eight on this wheel. To keep the formula, choose **Cancel**, then **Model → Parameters…**, set `arms` to **8** and choose **Preview → Apply**.

If the toolbar says **Showing last valid preview**, correct the highlighted field before judging the shape. Try entering **17** spokes to see the validation message, then return to **8**.

#### Build a spoked wheel from scratch

1. Press **Command-K**, search for **Spoked Web**, choose **Spur Gear**, expand **Teeth** and select **External**. For Denebola’s center wheel, set **44 teeth**, a **2 mm** module, **10 mm** face width, **22°** helix angle, **0.12 mm** tooth thinning and a **12 mm** bore under **Hub & Bore**.
2. Open **Web** and set **Style** to **Spoked**. Enter **6** for **Spokes** and **5 mm** for **Spoke Width**. Set **Inner Diameter** to **31 mm** and **Outer Diameter** to **72 mm**. These circles mark the inside and outside edges of the openings.
3. Set **Corner Radius** to **2.4 mm** and **Spoke Angle** to **18°**. The first spoke turns from local +X toward +Y. The tooth phase and keyway stay in place. Choose **Preview** and **Apply**.

Choose 3–16 spokes. Allow at least 0.1 mm for spoke width, corner radius, stock below the tooth roots and clearance around the bore, keyway or [hub](#extend-a-gear-hub). If corners crowd together, reduce their radius, narrow the spokes or use fewer spokes. Choose **Solid** in **Web** to fill the openings.

### Mesh two helical gears

[Mirzam Helical Drive](../Examples/collections/gears.md#181-mirzam-helical-drive) has a brass pinion and a steel wheel on parallel shafts. Change one angle to lean their teeth in opposite directions. The transverse dimensions are measured in the XY plane, so changing that angle leaves the pitch circles and center spacing fixed.

1. In **Model → Parameters…**, add an angle called `helix` with a value of **20 deg**. Search for **Helical Gear** with Command-K to open **Spur Gear** and choose **External**.
2. Give the pinion **20 teeth**, a **2 mm** module, **20°** pressure angle, **16 mm** face width and **10 mm** bore. Use **0.14 mm** tooth thinning. Enter `helix` for **Helix Angle** and leave **Phase** at zero.
3. Give the wheel **30 teeth** and the same module, pressure angle, width, bore and thinning. Set **Helix Angle** to `-helix` and **Phase** to **6°**. Phase locates the first tooth at the start face. On the wheel, 6° is half a tooth pitch.
4. Move the wheel **50 mm** in +X relative to the pinion. Use **Measure → Interference** to check the two bodies at the chosen pose. You can also [build an equal-size pair through MCP](mcp.md#mesh-two-helical-gears).

**Helix Angle** measures tooth inclination at the pitch cylinder. Positive angles give a right-hand helix. Viewed from +Z, the tooth turns counterclockwise from the start face to the end face. Negative angles give a left-hand helix. Enter **0°** for straight teeth.

**Face Twist** is the rotation from end to end. It depends on face width and pitch radius, so the smaller gear turns farther over the same width. MacCad accepts helix angles up to **45°** in either direction and limits total face twist to **90°**. Reduce the angle or the width if the preview reaches that limit. For an [internal ring](#build-a-helical-ring-gear), match the pinion’s signed helix angle.

### Make a herringbone gear

[Rotanev Herringbone Drive](../Examples/collections/gears.md#182-rotanev-herringbone-drive) pairs a brass center wheel with two steel pinions. Trace one tooth from the front rim. It turns toward the center, then returns to its starting angle at the back rim. The two halves form one solid with no center groove.

1. Search for **Herringbone** with Command-K. In **Spur Gear**, choose **External**, turn on **Herringbone** and set **Helix Angle** to **28°**. The small diagram shows the direction of the tooth as if the pitch cylinder had been unrolled.
2. Set **24 teeth**, a **2 mm** module and **26 mm** face width. **Center Twist** reads about **16.5°** and **Face Twist** is **0°**. The 90° twist limit applies to each half.
3. For a mating pinion, use **18 teeth** and **−28°** with the same module, pressure angle and face width. Align the two center planes. Set the wheel’s **Phase** to **7.5°** and leave the pinion at **0°**. Set the shafts **42 mm** apart along X. Rotanev uses **0.14 mm** of tooth thinning on each gear.
4. Drive the wheel with an angle named `helix` and the pinions with `-helix`. Change its sign to reverse all three chevrons. At zero the teeth run straight. The formulas and herringbone setting stay in place so you can restore the chevrons with a single edit.

[Build and inspect one herringbone gear through MCP](mcp.md#make-a-herringbone-gear).

### Shift an external gear profile

Use **Profile Shift** to fit a smaller pinion into a gear train or change the tooth thickness while keeping the pitch diameter fixed. A positive coefficient thickens the tooth at the pitch circle and moves both the tip and the root outward. A negative coefficient does the reverse. Internal gears keep their standard profile.

1. Choose **Spur Gear** in Command Search. With **External** selected, enter **2 mm** for **Module** and **20°** for **Pressure Angle**. Set **Profile Shift** to **0.30**, then set **Teeth** to **12**. The same pinion at zero shift would fail the undercut check.
2. Read **Shift Distance**. The coefficient has no units. Multiplying 0.30 by the 2 mm module gives a radial shift of 0.60 mm. The pitch diameter stays at 24 mm. Check the tip diameter of 29.2 mm and the root diameter of 20.2 mm.
3. Pair the pinion with a 36-tooth external wheel of the same module and pressure angle. Give the wheel an equal and opposite shift. With a shared number parameter called `pinion_shift`, use `pinion_shift` on the pinion and `0 - pinion_shift` on the wheel. Start with the axes **48 mm** apart. Set the wheel phase to **5°** so a gap faces the pinion tooth.
4. Try [Menkent Twin Pinion](../Examples/collections/gears.md#165-menkent-twin-pinion). Use **Measure → Interference** on the wheel and each pinion after an edit. A positive gap applies to that pose. Check other positions separately.

Coefficients range from −0.5 to +0.5. With tooth count `z` and pressure angle `α`, the minimum to avoid undercut is `1 − z × sin²(α) / 2`. If the tips get too narrow, reduce the positive shift or tooth thinning. A negative shift can also reduce the largest bore that fits. [Shift a pinion through MCP](mcp.md#shift-a-pinion-profile)

### Match pressure angles

When pairing a **Spur Gear** with another gear or a **Gear Rack**, give both the same **Module** and **Pressure Angle**. The angle controls the slope of each rack tooth and the shape of each gear flank. Changing it leaves the pitch diameter and rack length fixed.

1. In **Model → Parameters…**, add an angle named `mesh_angle`. Start at **20°**, the default for existing models.
2. In both features enter `mesh_angle` under **Pressure Angle**. Compare **Base Pitch** in the two previews. This is the spacing between successive tooth contacts along the line of action. For a 2 mm module at 20°, expect about **5.904 mm** on both parts.
3. Try values from **14.5° to 25°**. Smaller angles require more teeth or a higher profile shift. At 14.5° use at least **32 teeth** on an unshifted external gear. No supported ring gear fits that angle. At 15° a ring needs at least **59 teeth**.
4. After a change, use **Measure → Interference** to check the actual gap. Equal base pitches alone cannot confirm clearance.

Try [Hadar Index Drive](../Examples/collections/mechanisms.md#159-hadar-index-drive) or [set the angle through MCP](mcp.md#match-the-pressure-angle).

### Set tooth clearance and phase

**Tooth Thinning** removes a length along the pitch circle, half from each flank. The limit is one quarter of the module. At the nominal center distance the two gears’ reductions add to give their nominal circumferential backlash. The shortest distance between surfaces in one pose is a different measurement.

**Phase** rotates the teeth by up to one turn either way about +Z. At 0° the first tooth points along +X. For a pair of external gears, multiply the driver’s angle change by the driver’s tooth count divided by the other gear’s tooth count and reverse the sign. Include the starting alignment in the formula.

In [Procyon Satellite Gears](../Examples/collections/gears.md#143-procyon-satellite-gears), the 36-tooth sun uses `sun_angle`. Each 18-tooth satellite uses `10 deg - 2 * sun_angle`. A circular Hole pattern on each gear uses the same expression for its seed angle so the pockets follow the teeth. These parameter edits rebuild a pose. They do not check collisions between poses.

### Build an internal ring gear

Choose **Spur Gear** and select **Internal**. Enter **34–60 teeth**, a **Module** of 0.5–5 mm, and the axial **Face Width**. **Rim Thickness** measures the radial stock outside the tooth roots. Enter 0.1–1,000 mm or a length parameter. The opening is defined by the inward-facing teeth.

For a 54-tooth ring with a 2 mm module, the pitch diameter is 108 mm. The tips lie on a 104 mm diameter and the roots on a 113 mm diameter. A 9 mm rim gives a 131 mm outside diameter. Increasing the rim leaves all the tooth surfaces in place.

For a pinion of the same module and pressure angle inside the ring, start with half the **difference** of their pitch diameters as the axis separation. Use **Phase** to face a gap toward a tooth. Check clearances at multiple positions, especially with small tooth counts. The fitted involute flanks and sharp roots describe nominal geometry.

In [Ankaa Planetary Drive](../Examples/collections/gears.md#157-ankaa-planetary-drive), three pinions run on fixed centers between a sun and the ring. See [Internal ring gears through MCP](mcp.md#create-an-internal-ring-gear).

### Build a helical ring gear

In [Dabih Planetary Drive](../Examples/collections/gears.md#195-dabih-planetary-drive), three steel planets mesh with the blue ring and the brass sun. With all axes pointing along +Z, **the ring and planets use the same signed helix angle**. The sun uses the opposite angle.

1. In **Model → Parameters…**, create an angle named `helix` set to **25 deg**. Choose **Model → Spur Gear** and set **Gear Type** to **Internal**. Set **54 teeth**, **2 mm** module, **20°** pressure angle, **20 mm** face width, **10.5 mm** rim thickness and **0.14 mm** tooth thinning. Enter `helix` for **Helix Angle**.
2. For one continuous helix leave **Herringbone** off. To match Dabih, enable it on every gear. Align their center planes so the turns reverse at the same height. The outer rim stays cylindrical.
3. Build an **External** planet with **18 teeth**, **9 mm** bore and **10°** phase. Keep the same module, pressure angle, width, thinning and `helix`. Move it **36 mm** in +X. For the full set, use a circular **Body Pattern** with **3** positions about the origin.
4. Center an **18-tooth** sun with a **10 mm** bore at the origin. Set **Phase** to **0°** and **Helix Angle** to `-helix`. Use **Measure → Interference** to check the planet against each neighbor.

Change `helix` to **−25°** in Dabih. The teeth reverse their lean between the end faces. Set it to **0°** to compare straight teeth. [Build the gear set through MCP](mcp.md#build-a-helical-ring-gear).

## Build a gear rack

1. Press **Command-K** and choose **Gear Rack**. The rack lies along X with the pitch line at Y = 0. The teeth face +Y. **Face Width** extends along +Z.
2. Set **Teeth** (2–120) and **Module** (0.5–5 mm). Each pitch is π times the module. **Toothed Length** is the tooth count times the pitch. Even counts center a gap and odd counts center a tooth.
3. Enter **Base Thickness** for the material below the roots. The tooth tips sit one module above the pitch line and the roots sit 1.25 modules below it. **Tooth Thinning** reduces the tooth width at the pitch line.
4. Enter **Travel** to position the center of the toothed span at Z = 0. A positive value moves it right in Top view. Leave **Helix Angle** at zero for straight teeth. Preview and apply.

Pair a rack with a [spur gear](#build-a-spur-gear) of the same module and [pressure angle](#match-pressure-angles). Place the center of the pinion one pitch radius above the rack’s pitch line. Align a pinion tooth with a rack gap. In [Mintaka Opposed Racks](../Examples/collections/gears.md#144-mintaka-opposed-racks) the pinion pitch radius is 24 mm. Its **Phase** formula `stroke / 24 mm * 1 rad` converts a length into a rotation. Both racks use `stroke` as **Travel**, and the rear rack has a 180° placement rotation.

The rack has straight flanks and sharp roots. A parameter edit sets one position. Check for collisions at the positions you need. See the [MCP example](mcp.md#create-and-edit-a-gear-rack) for the same setup with one rack.

### Mesh a helical rack

In [Kochab Rack Drive](../Examples/collections/gears.md#183-kochab-rack-drive), one angle controls the brass rack and both pinions. Open a copy and recall **Chevron** to inspect the V-shaped teeth.

1. Set **Helix Angle** between −45° and 45°. With the pinion on the +Y side and both widths along +Z, give the rack and pinion the **same signed angle**. A positive angle moves a rack tooth toward +X as Z increases. At the bottom of the pinion the tooth moves in the same direction.
2. For a single helix, **End Shift X** is the face width times the tangent of the angle. For a chevron, select **Herringbone** on both parts and match their widths and starting planes. The tooth reverses at half width and returns to its starting X. At 24° over a 20 mm face, **Center Shift X** is 4.452 mm.
3. Check **Overall Length** before adding mounting holes. The backing stays square and grows by the absolute shift on the side the teeth lean toward. The two [mounting extensions](#extend-a-gear-rack) add stock beyond that envelope.
4. Change `helix` to `0 deg` in **Model → Parameters…**. The teeth straighten and the backing shortens from 120.983 to 116.531 mm. The pinion centers stay fixed. Check clearance between the rack and each pinion at the new setting.

See [Mesh a helical rack through MCP](mcp.md#mesh-a-helical-rack) for a scripted example.

### Extend a gear rack

Leave space for screws without shifting the teeth. In [Rasalas Rack Slide](../Examples/collections/gears.md#171-rasalas-rack-slide), the left end holds a round hole and the right end holds a slot.

1. Edit **Gear Rack** and find **Mounting Extensions** below **Travel**. Enter **Left Extension** and **Right Extension** independently, from 0 to 1,000 mm. Each adds flat stock below the tooth roots.
2. Check **Toothed Length** and **Overall Length**. For 16 teeth at module 2, the teeth occupy about 100.531 mm. Extensions of 18 and 26 mm give 144.531 mm overall. With **Travel** at zero, **Left End X** is −68.265 mm and **Right End X** is +76.265 mm.
3. Make the hole or slot as a separate cut. To adjust it with the rack, share a length parameter between the extension and the sketch. Rasalas sets the slot’s center distance to `right_pad - 12 mm`, leaving each end center 6 mm from its edge of the pad. Keep `right_pad` above 12 mm for this slot.

Set an extension to zero to remove the extra stock. Check downstream cuts still fit before applying. [Extend a rack through MCP](mcp.md#extend-a-gear-rack).

## Wind a helical coil

1. Press **Command-K** and choose **Helical Coil**. The coil winds around the component’s Z axis. The center of the first end lies in the XY plane.
2. Enter **Mean Diameter** at the wire centerline and **Wire Diameter** for the round section. A 32 mm mean diameter and 5 mm wire produce a 27 mm inside diameter and a 37 mm outside diameter.
3. Set **Pitch** to the axial distance per turn. **Turns** accepts fractional values from 0.25 through 40. For example, 6 turns at 10 mm give a **Rise** of 60 mm between the end centers. **Overall Height** includes the wire beyond those centers. **Wire Length** follows the centerline.
4. Choose **Hand** and **Phase**. Viewed from +Z, a right-hand coil travels counterclockwise as it rises. Phase rotates the starting point counterclockwise from +X. Set phase to 90° to start on +Y.
5. Choose **Preview**, then **Apply**. Use **Edit Feature** to change a dimension or bind it to a parameter. Keep the wire at most half the mean diameter. If adjacent turns would touch, increase pitch or decrease wire diameter. A pitch just above the wire diameter can still put the sloping turns in contact.

The ends are cut perpendicular to the wire. The tool models the winding with plain ends. It does not simulate forces or calculate spring rates. In [Capella Spring Press](../Examples/collections/mechanisms.md#149-capella-spring-press) the two coils and the moving crosshead share one pitch parameter. See [Helical Coil through MCP](mcp.md#create-and-edit-a-helical-coil) for a fractional-turn example.

### Wind a rectangular strip

A strip spring can have a wide radial face and closely spaced turns. Try [Hamal Strip Spring](../Examples/collections/hardware.md#167-hamal-strip-spring) in MacCad 0.6.0.

1. Choose **Helical Coil → Section → Rectangular Strip**. This section uses a cylindrical winding with constant pitch.
2. Set **Mean Diameter** to **36 mm**, **Strip Width** to **8 mm** and **Strip Thickness** to **2 mm**. Width runs radially. Thickness runs across the other side of the rectangle, perpendicular to the winding’s centerline. The center opening measures **28 mm** across.
3. Enter **6 mm** for **Pitch** and **5.25** for **Turns**. The end centers are **31.5 mm** apart. **Strip Length** measures about **594.60 mm** along the centerline.
4. Increase **Strip Thickness** to **3.5 mm**. **Overall Height** grows from about **33.50 mm** to **35.00 mm**. Check the end clearance against the retainer before applying.

Width and thickness each accept 0.2 to 50 mm, up to half the mean diameter. The ends are square to the winding, so the outer corners project slightly beyond the nominal outside diameter. MacCad checks for contact between turns at the inside corners. If the pitch is too small, increase it or reduce thickness. [Wind a strip through MCP](mcp.md#wind-a-rectangular-strip).

### Vary the pitch of a coil

In **Helical Coil**, choose **Variable** under **Pitch**. **Start Pitch** and **End Pitch** are the local rates of rise in millimeters per turn. The rate changes evenly as the wire winds. Either end can be tighter.

1. Set **Start Pitch** to **7 mm**, **End Pitch** to **21 mm** and **Turns** to **6**. The **Average Pitch** is 14 mm and the end centers are **84 mm** apart.
2. Swap the two pitch values. The tight turns move to the opposite end while the rise stays fixed. Equal values give evenly spaced turns. Choose **Constant** if you only need one pitch control.
3. Use **Variable** with either a cylindrical or a tapered winding and with wire or hollow tubing. Both pitch values must fall between **0.25 and 500 mm**. MacCad uses the smaller pitch for a conservative clearance check. If the change is too abrupt, add turns or reduce the pitch difference.

In [Diphda Spring Strut](../Examples/collections/hardware.md#164-diphda-spring-strut), the end pitch follows `28 mm - start_spacing`. See [Variable pitch through MCP](mcp.md#vary-coil-pitch).

### Taper a coil

In **Helical Coil**, choose **Tapered** to give a solid wire or hollow tube two centerline diameters. The first end lies at Z = 0. The mean diameter changes evenly over the number of turns.

1. Set **Start Mean Diameter** and **End Mean Diameter** between 2 and 500 mm. Use a smaller end to wind inward and a larger end to flare outward. Equal values produce a cylinder while keeping both dimensions editable.
2. Keep the wire or tube outside diameter at most half the smaller mean diameter. A taper can let successive turns nest. MacCad checks a conservative lower bound on the spacing, including the radial change per turn. If the preview rejects a close fit, increase pitch or reduce the section diameter.
3. Compare **Wire Length** or **Tube Length** and **Overall Height**. The length follows the changing centerline. The height accounts for the tilt of both end faces. **Outer Diameter Limit** and **Inner Diameter Limit** bound the winding using the larger and smaller mean diameters plus or minus the section diameter.
4. Preview and apply. Use **Measure → Interference** to check mating parts at the sizes you need.

In [Almach Twin Helix](../Examples/collections/surface.md#163-almach-twin-helix), one named end diameter changes both tubes while the start diameter and pitch stay fixed. See [Taper a coil through MCP](mcp.md#taper-a-coil).

### Wind a hollow tube

Choose **Hollow Tube** in **Helical Coil**. **Tube Outer Diameter** measures across the tube itself. **Mean Diameter** measures across the coil at the centerline of the tube. Set **Wall Thickness** to grow the wall inward. The tube bore equals its outside diameter minus twice the wall thickness. Leave at least 0.01 mm of wall and a 0.02 mm bore.

Both ends are open with circular rims. **Tube Inner Diameter** gives the bore. **Coil Inner Diameter** gives the space around the central axis. Changing only the wall thickness keeps the coil envelope fixed. Switch back to **Solid Wire** to fill the bore.

Try [Arcturus Counterflow Coil](../Examples/collections/cooling.md#150-arcturus-counterflow-coil) to edit the walls of two nested tubes, or [create a tube through MCP](mcp.md#wind-a-hollow-tube).

## Build a lead screw and matching nut

1. Choose **Model → Lead Screw** or search for **Lead Screw** with Command-K. Choose **Trapezoidal** (30°) or **Acme** (29°), one to four starts, and right or left hand. Enter the shaft diameter, pitch, and length. The lead shown in the inspector is the pitch times the number of starts.
2. Choose **Preview**, then **Apply**. For an 8 mm lead, try an 8 mm diameter, 2 mm pitch, four starts, and an 18 mm shaft length.
3. Select the original screw and choose **Model → Matching Nut**. The nut inherits the screw's profile, pitch, diameter, starts, and hand. For the example, enter a 10 mm nut length and 0.1 mm radial clearance. Choose **Preview**, then **Apply**. MacCad checks the thread flanks and creates the nut beside the screw with reliefs at both ends.
4. Use **Edit Feature** to revise either solid. Lengths and clearance accept named parameters. When a shaft edit stays within the pair's allowed ranges, the nut rebuilds from the new shaft dimensions. Use **Insert Reusable Part → All Bodies** to copy the linked model.

Use a 0.5–6 mm pitch and a diameter from three pitches to 50 mm. The shaft is 5–14 pitches long for one or two starts and 5–10 pitches long for three or four. The nut is 4.75–8 or 4.75–6 pitches long respectively, with 2.5–10% of one pitch as radial clearance. Leave at least one pitch between the shaft and nut lengths. Create the nut while the original shaft is available in the timeline, then add moves or other modeling features.

## Pattern a sketch cut

1. Start a sketch on a datum or planar face. In **Precision tools**, use **Positioned Circle** for a round opening or **Dimensioned Slot** for a straight slot with semicircular ends. For a slot, choose the direction, first cap center, distance between cap centers, and width. Its overall length is the center distance plus the width. The slot's anchor, construction length, and cap radius remain editable driving dimensions and accept named parameters.
2. Finish the sketch. Choose **Model → Cut**, select the target body, and use **Through All** for holes that should stay open when the stock thickness changes. Use **Reverse** to cut into stock from its outward-facing top plane, or **Both Directions** to cut through both sides of a sketch plane. Use **Fixed Depth** for blind pockets.
3. In **Pattern**, choose **Rectangular** for rows and columns at a [Grid Angle](#rotate-a-rectangular-solid-pattern) to the sketch axes, or **Circular** for a bolt circle or radial slots. Amber outlines show the layout before Preview. For a circular pattern, enter the center coordinates or use **Pick Center on Sketch Plane** and click in the viewport. The pick snaps to nearby sketch points, including the origin. Use a 360° sweep for a full ring or a smaller signed sweep for an arc whose last position lands at the entered angle. The count includes the original.
4. Preview and apply the cut. You can edit the pattern and depth as one feature, undo it as one action, or build later operations on its resulting edges.

## Reuse contours from one sketch

1. Open **Extrude**, **Cut**, or **Revolve**, choose your sketch, and set **Profile Geometry** to **Selected Contours**. Use the contour checkboxes or choose **Pick Contours** and click their outlines in the viewport. You can pick a closed loop with an unused open branch or connector at one of its corners. Choose **Done Picking** to return to the preview controls.
2. Select an outer contour and any enclosed contours that should become holes. Separate open geometry can stay in the sketch. Use Preview to check the result, then Apply.
3. Start another feature from the same sketch to use a different set of contours. Each feature follows edits to its chosen curves. If a selected loop becomes unavailable, use **Replace Reference** and expand the unavailable curves list to see what changed. **Remove Unavailable Curves** keeps complete selected contours. Choose any replacement contour and preview the repair before applying.

For a turned shaft, draw the blank and groove sections in one sketch with a straight construction axis. Use the blank contour in **Revolve → New Body**, then use the groove contour in **Revolve → Cut** with the same axis.

## Model a region bounded by intersecting curves

1. Draw two overlapping circles, or add a divider across an outline made from lines and arcs. Leave the boundaries as regular sketch geometry and finish the sketch.
2. Open **Extrude**, **Cut**, or **Revolve** and set **Profile Geometry** to **Selected Region**. Choose a region from the area list or click **Pick Region** and click inside it in the viewport. For an enclosed opening, pick the material around the opening to keep it hollow.
3. For overlapping circles, click inside their shared lens. Review the curved preview and choose **Apply**. Edit a source circle’s radius to see the result rebuild. Use the same sketch in another feature to model a different region. If an intersection disappears, use **Edit Feature** to choose a replacement region.

Selected Region uses lines, circles, and arcs. It keeps circular edges exact, including circular openings. Separate overlapping edges and curves that just touch away from a shared endpoint. Use **Whole Sketch** or **Selected Contours** for closed spline contours. Construction geometry and standalone points stay outside region boundaries.

## Recover a drilled plate from STEP

Change the bolt circle on a supplier’s part without redrawing its hole layouts. Start with the [Chertan STEP file](../Examples/exchange/233-chertan.step) in MacCad 0.11.0 or later.

1. Choose **File → Open STEP…**, open Chertan and choose **Model → Recover Plate…**. Use the **Body** menu if the document has several solids.
2. Click one of the twelve countersinks around the center bore. MacCad highlights all twelve and shows the 78 mm pitch diameter, 15° phase and parameter names. Use the list to select an **Underside** group. Dashed circles show the recesses drilled from below, projected onto the same top view.
3. Keep **Link margins** on so mirrored rows follow opposite edges. Keep **Infer bolt circles** on for centered patterns of five or more identical, evenly spaced holes. Turn it off for rows and columns instead. Changing these options rebuilds and verifies the copy.
4. Choose **Preview Copy** and then **Apply Plan** in the new document. Under **Model → Parameters…**, set `pitch_diameter_1` to **84 mm**. All twelve countersinks move outward by 3 mm. Save the copy under its own name.

[![Verified Chertan plate with the bolt circle selected](screenshots/chertan-recovery.png)](screenshots/chertan-recovery.png)

The result is a blank on XY, one layout per drilled face and one Hole feature per group. MacCad places the reconstructed solid back on the source for comparison and rejects any remaining material in either direction. The original stays open. Use a rectangular blank with parallel through or flat-bottom blind holes, optionally with one counterbore or countersink each. Pockets, side holes, rounds or chamfers can prevent a match.

[Try the finished example](../Examples/collections/fixtures.md#233-chertan-fixture-plate), [check the web around the bolt circle](mcp.md#find-a-bolt-circle-that-clears-both-faces) or [build an adapter for a second pattern](mcp.md#design-an-adapter-between-two-bolt-circles).

## Recover a turned part from STEP

Build an editable spindle from a single imported solid. MacCad cuts an axial section, revolves it and checks the result against the source in both directions. The copy starts at X = 0 with an XZ sketch, named dimensions and a full Revolve. The original stays open.

1. Choose **File → Open STEP…** and open [Proxima](../Examples/exchange/231-proxima.step). Choose **Model → Recover Turning…**. If you have several bodies, select one in the Body menu.
2. Under **Diameters**, click the top of the rightmost cooling rib in the section or choose **Outer land 7** in the list. The amber marks show the six corners of the three Ø66 mm ribs. Switch to **Stations** to trace an axial position through the wall and bore.
3. Turn off **Link equal lands** to give each cylindrical run a separate dimension. With linking on, equal outer lands share a parameter and equal bores share another. Corners keep their own diameters. Check which features light up before accepting the inferred links.
4. Turn linking back on. Choose **Preview Copy** and review the new document. Choose **Apply Plan**, then change **Model → Parameters → land_diameter_7** to **67 mm**. All three ribs grow together. The chamfer at X = 23 stays at 66 mm. Save the copy under a new name.

[![Proxima's axial section in Recover Turning](screenshots/proxima-recovery.png)](screenshots/proxima-recovery.png)

Choose a single solid with a closed half section of 3–64 straight edges. Steps, bores and straight tapers work. Fillets, threads, cross holes and keyways prevent exact recovery. Check the intended fit, material and tolerances separately. See [how to run the same recovery through MCP](mcp.md#recover-an-editable-turning-from-step) or [compare the finished example](../Examples/collections/machine-tools.md#231-proxima-spindle).

Have several sizes of one part? [Recover a family through MCP](mcp.md#recover-a-family-from-step-samples) and use [Product Configurations](#compare-product-configurations) to move between them.

### Review a proposed change to one configuration

Open [Shaula](../Examples/collections/machine-tools.md#232-shaula-mandrel-family) and [ask your MCP client to fit Extended to the fixture](mcp.md#repair-one-saved-size). Keep the proposal open. The active model stays on Standard.

When **Review Modeling Plan** lists the proposed changes, choose **Compare Size…**. Drag the divider over the two rear seats or switch to **Side by Side**. Check the length, rear diameter and total volume change. Choose **Done** to return to the plan. **Cancel** discards the proposal. **Apply Plan** changes only the saved size. If the MCP client is enforcing additional checks at Apply, have it apply the plan with those checks.

[![Saved and proposed Extended mandrels with the two changed dimensions](screenshots/shaula-review.png)](screenshots/shaula-review.png)

### Plan a mill setup

Open [Chertan](../Examples/collections/fixtures.md#233-chertan-fixture-plate) and choose **Model → Recover Plate… → Plan Mill Setup…**. MacCad recognizes rectangular stock with perpendicular circular through or blind cuts, counterbores and countersinks on either broad face. It rebuilds the geometry and checks both solid differences before offering the panel.

1. Enter the travel, rectangular blank, flat end mill, holder, countersink and jaw sizes. Distances are millimeters. The countersink uses its included angle and shares the flute and reach limits. Jaws sit along the two Y edges. Use zero jaw width for an open setup. Name the profile and choose **Profiles → Save profile** to reuse it locally.
2. Click **Play cuts** or drag the slider. The diagram tracks the stock and finished circular footprints by operation. Dashed circles open from below. Coordinates stay in the top view during the flip. Use the table to inspect depths. A plain through bore can share either setup. A blind pocket or recess fixes the entry face.
3. Reduce the flute length to **1 mm**. All 13 cuts following preparation exceed it. Restore **18 mm**. The 182 × 122 × 17 mm blank loses **89.86 cm³**. The total includes squaring and facing and agrees with the difference between blank and solid.
4. Inspect **thickness** with ±0.02 mm limits. Record **16.01** and **16.03**. Only the first reading passes. Choose **Save Sheet…** before closing. Open the [offline sheet](../Examples/studies/233-chertan-mill.html) in a browser to scrub the operations or print the final setup and all readings.

Playback illustrates nominal operations. The checks cover stock, travel, feature diameter, depth, angle, slender cuts and simple jaw envelopes. They omit tool paths, lead-ins, deflection calculations, fixture geometry beyond the jaws and machine code. [Use the same screen through MCP](mcp.md#plan-and-inspect-a-milled-plate).

### Plan a lathe setup

Open [Proxima](../Examples/collections/machine-tools.md#231-proxima-spindle) and choose **Model → Recover Turning… → Plan Lathe Setup…**. Check the sample machine and change the stock, insert width, boring bar and reach to match your shop. The orange envelope shows round stock. Select an operation to highlight the corresponding edge on both sides of the axis. Left and right refer to the ends of the section diagram.

A land must fit within the specified reach from one end. On a bore the bar must also fit through the intervening diameters. A short rectangular groove triggers a warning if the insert is wider. The panel flags excessive swing and stock length separately. It estimates the total removed volume from the difference between the blank and the verified solid. Review tool holders, workholding, allowances and collisions separately.

Choose the diameter, enter a reading and symmetric tolerance, then choose **Record**. Choose **Play cuts** to watch the faced billet take shape operation by operation. Use **Profiles** to save or load the machine, tooling and stock. Choose **Save Sheet…** before closing to keep readings and [play the section offline](../Examples/studies/231-proxima-lathe.html). For an automated inspection record, [export the setup through MCP](mcp.md#record-a-turning-inspection).

### Simulate stock removal

[Open Proxima](../Examples/collections/machine-tools.md#231-proxima-spindle) and choose **Model → Recover Turning… → Plan Lathe Setup… → Simulate…**. Press **Play** or scrub the time bar. The blue section shows the billet after the completed cuts. Amber areas still need material removed. The mint outline shows the intended profile. **Save frame…** exports an 1800 × 900 PNG.

![Proxima during turning with the finished profile and remaining stock](screenshots/proxima-stock.png)

- Select a cut in **Operation sequence** to jump halfway through its first station. Move it with the arrows. Facing is automatic on oversize round stock. Check the listed approach before moving an internal cut ahead of a bore closer to the entry.
- Change **Grip mm** to **70** on Proxima. Select a flagged external cut to see where the insert envelope reaches the chuck. **Reset sequence** restores the original order and grip.
- For [Chertan](../Examples/collections/fixtures.md#233-chertan-fixture-plate), choose **Model → Recover Plate… → Plan Mill Setup… → Simulate…**. The top view keeps the original part coordinates. The side view looks across the active station with the entry face up. The dashed circle shows the holder. Bottom entries use dashed outlines. A recess needs its pilot first. Squaring must precede the other cuts.

![Chertan during milling with a top view and active tool section](screenshots/chertan-stock.png)

Change **Estimate…** in the setup panel to use your own rates. The simulation charges a setup at every side change, including a return to the same face after a flip. Initial facing adds one operation and one setup on an oversize turning. At 1× the cycle plays in 30 seconds. Cycle time uses the effective removal rate and overhead per station. The material totals assume every cut completes even when the checks flag a problem.

The displayed profiles model nominal material removal. Each turning pass advances along a cylinder or taper. Each milling station cuts the full circular footprint to increasing depth. The cutter orbit illustrates the approach. MacCad screens the cutter and holder envelopes against the two Y jaws, and external insert width against the grip at the opposite lathe end. A nonpositive margin means the envelopes touch or overlap. Check fixtures, stock support, pilot access and actual machine paths separately. No machine code is generated.

### Plan machining and inspection

Turn [Proxima](../Examples/collections/machine-tools.md#231-proxima-spindle) into a setup packet. Select the spindle and choose **Model → Recover Turning… → Plan Lathe Setup…**. For [Chertan](../Examples/collections/fixtures.md#233-chertan-fixture-plate), use **Model → Recover Plate… → Plan Mill Setup…**.

1. Choose **Size stock to fit… → Round up to 5 mm**. The lathe adds 2 mm to diameter and 4 mm to length before rounding. The mill adds 2 mm to each edge dimension and 1 mm to thickness. Each dimension rounds independently. You can still type the exact blank on hand.
2. Record any measurements against the recovered dimensions. **Limit ±** applies a symmetric tolerance. Use the approved drawing for limits. Unmeasured checks stay blank on the inspection plan.
3. Choose **Simulate… → Auto sequence**. The planner groups cuts by entry side. It turns lands before grooves and orders bores from each entry. On a mill, it opens pilots before counterbores and finishes each face with countersinks. Review the warnings and adjust the sequence with the arrows.
4. Use **Setup & inspection…** to compare the dimensioned section or top view, actual operation order, remaining tool reach, flagged conditions and gauge suggestions. Match each mill group to the inspection table. G2 uses the `group_2_…` inspection keys. Choose **Save PDF…** to print all sheets. Utilization is the finished volume divided by purchased stock volume.

Compare your result with the [Proxima spindle setup](../Examples/drawings/231-proxima-setup.pdf) or [Chertan plate setup](../Examples/drawings/233-chertan-setup.pdf). At a 5 mm stock increment, the spindle uses 26.4% of its blank and the plate uses 62.2%.

For a lathe, try **Nose R** of **0.6 mm**. The simulation offsets the nose from the contact point along the profile normal. Where a square groove admits the selected insert, the review reports the material a round nose leaves in both corners. Returning to **0** models an ideal sharp tool. On a mill, the side view shows the active flute and shank. Countersink reach includes the point projecting into the pilot. The jaw check uses the cone at the jaw height. A positive reach margin only covers the modeled approach.

These sheets cover verified straight-sided turnings and rectangular plates with circular features. Stock totals and estimates use the nominal finished geometry, including when an insert leaves corner stock. Verify workholding, machine travel, clearances, tolerances and cutting paths separately. MacCad does not generate machine code.

#### Simulate through MCP

Use `maccad_simulate_stock` with the document handle, current revision and a single body ID in either the `turning` or `plate` catalog. Add these fields to examine Proxima at 60% of the estimated cycle.

```json
{
  "process": "lathe",
  "fraction": 0.6,
  "chuckGripMM": 70
}
```

For Chertan use `"process":"mill"` and omit `chuckGripMM`. Optional `latheMachine` or `millMachine` takes the corresponding recognition tool’s machine object. Pass the same `costing` as for the [batch estimate](#estimate-the-cost-of-a-batch). Return the complete `sequence` in a new order to compare setup counts and costs. ID 0 is an automatic facing pass and stays outside the editable sequence.

Inspect `steps` for times, stations, warnings and contacts. `frame` reports elapsed seconds, tool position, stock remaining and excess volume in mm³. For the lathe, tool X starts at the left face and Y is radius. For the mill, X and Y are in the top frame and depth is measured from the entry face. Pass an absolute PNG `path` for an image at that fraction. Replacing a file requires `overwrite:true`. [Run both examples with disposable copies](../Scripts/verify-stock.py) using Python 3 and the path to the app executable.

To export a complete setup packet, use these additional arguments on Proxima. Supply an absolute output path in a writable directory.

```json
{
  "process": "lathe",
  "autoSequence": true,
  "stockPitchMM": 5,
  "noseRadiusMM": 0.6,
  "path": "/tmp/Proxima-setup.pdf"
}
```

`autoSequence` and a manual `sequence` are mutually exclusive. `stockPitchMM` replaces the supplied machine's stock sizes and retains its other settings. Omit `noseRadiusMM` and use `"process":"mill"` for Chertan. Inspect `plan.suggestedSequence`, `plan.utilizationPercent` and `plan.features` for the proposed order, yield and tool reach at each cut. Check `steps[].grooveResidualMM3` for modeled groove corner stock. On countersinks, `frame.tool.depthMM` measures depth to the pilot rim and `tipDepthMM` reaches the cone point.

Use `plan.inspection` to obtain dimension keys, nominal values, datums and suggested instruments. Repeat the request with `readings` containing `dimension`, `actualMM`, `lowerMM` and `upperMM` for each measurement. Limits are signed offsets from nominal. The PDF and the returned checks include each recorded result.

### Estimate the cost of a batch

Use **Estimate…** on either setup panel. MacCad suggests tools from the actual diameters, depths and groove widths. Check the steps flagged for travel, approach, interference or flute length. A failed inspection takes priority over the setup screen. A passing screen covers only the modeled conditions.

Start with [Chertan](../Examples/collections/fixtures.md#233-chertan-fixture-plate) and compare a single plate with **10**. Preparation, top and bottom setups each take 15 minutes at the sample rate of 90 per hour. Sharing those setups saves **60.75 per plate**. On [Proxima](../Examples/collections/machine-tools.md#231-proxima-spindle), compare the recommended groove width with the selected insert and review the boring approach separately.

Use one currency throughout. Supply your own blank price per cm³, shop rate per hour, minutes per setup, effective removal in cm³/min, station overhead in seconds and fixed batch tooling cost. Each piece consumes a full blank. Cycle time combines the removed volume divided by the removal rate with overhead per cut location. **Save Sheet…** preserves the assumptions and totals alongside operations and readings. Verify workholding, feeds, paths, finishing and scrap independently before preparing a quote.

With MCP, request `readings:[]` on `maccad_recognize_plate` or `maccad_recognize_turning` to see the sample `shop.estimate`. For custom rates, add this object to the document, revision and body arguments.

```json
{
  "costing": {
    "quantity":10, "stockPerCM3":0.04, "hourly":90, "setupMinutes":15,
    "removalCM3PerMinute":12, "secondsPerStation":8, "toolingPerBatch":0
  }
}
```

Read `screening`, `review`, `tooling`, `cycleMinutes`, `costPerPart` and `batchCost` together. Pass the same rates and machine settings to `maccad_export_mill` or `maccad_export_turning` with `setupOnly:true` for the lathe. Use an absolute HTML path.

## Choose an axis for Revolve

1. Finish a closed profile or a [thin wall path](#revolve-a-thin-wall) and open **Model → Revolve**. Choose **Sketch X** or **Sketch Y** to turn about a local axis through the sketch origin. Choose **Construction Line** to use a straight line in the sketch instead.
2. To follow an existing solid edge, choose **Reference Edge** and select a straight edge in the profile's plane from the **Edge** menu or with **Pick Axis Edge**. **Fit Axis Choices** frames the eligible edges in the viewport. Orbit the view or use the menu if another solid covers the edge. If an upstream edit moves the edge, Revolve follows it. If the edge becomes unavailable, **Replace Reference** opens the picker for the bodies at that point in history. You can also choose an eligible edge by name.
3. Use a negative angle to turn in the opposite direction. **Preview** and **Apply** use the same axis for New Body, Join, or Cut.

When you replace a reference edge after Preview, the picker shows the input geometry. Escape restores the preview. If the replacement crosses the profile, the last valid result stays visible and **Apply** stays disabled until the inputs are valid.

### Center a revolve on the sketch

In **Revolve → Direction**, choose **Symmetric**. You can also search for **Symmetric Revolve** to start with 90°. Enter the full **Total Angle**. A 90° sector starts 45° before the sketch and ends 45° after it. With **Show Inputs**, the two amber outlines show the limits of a partial turn.

For a symmetric sweep, changing the sign swaps the start and end faces while keeping the same material. A sketch attached to the start face follows that face. A full 360° turn keeps its seam at the original sketch and has no end faces. If you need to restore a missing end face, return to a partial angle.

**One Direction** starts the sweep at the sketch. In either mode, patterns use the original sketch plane for their center and spacing.

Try [Deneb Segmented Chuck](../Examples/collections/machine-tools.md#141-deneb-segmented-chuck). Its six shoes are spaced every 60°. A **Total Angle** of 54° leaves a 6° gap between neighbors.

### Set independent angles on a revolve

Choose **Two Sides Revolve** in Command Search or set **Direction → Two Sides** in Revolve. The signed **Forward Angle** sets which way the profile turns from the sketch. Enter a positive **Reverse Angle** to sweep the other way. Both can use named angles.

With 130° forward and 50° reverse, the solid runs from −50° to +130°. Changing just the reverse angle to 170° moves the start face to −170°. **Show Inputs** displays the two end outlines. At 360° total, the ends merge and the seam lies on the sketch. Larger totals are rejected.

Try [Dubhe Cutaway Motor](../Examples/collections/mechanisms.md#145-dubhe-cutaway-motor). Its sleeve, liner, rim, trim and five cooling fins share one reverse angle so the cutaway opens on one side. See [Two Sides through MCP](mcp.md#set-two-independent-revolve-angles).

## Revolve a thin wall

Draw one path. MacCad creates the wall on the [chosen side](#choose-which-side-of-the-path-gets-material), closes the ends and turns the resulting section about your chosen axis.

1. Sketch a single connected path of lines and tangent arcs, open or closed, or one circle. Mark the axis and other guides as construction geometry. Use the whole path for the wall.
2. Search for **Thin Revolve** or choose **Model → Revolve → Cross Section → Thin Wall**. Enter the total **Wall Thickness** as a length or a named parameter. Line corners are mitered.
3. Choose an axis and signed angle, then **New Body**, **Join** or **Cut**. Preview the result in Section. If the wall crosses the axis or closes a tight bend, reduce its thickness or move the path.

For a sleeve, draw a vertical line 12 mm from **Sketch Y**. Revolve it through 360° with a 2 mm wall. The centered wall gives an inside diameter of 22 mm and an outside diameter of 26 mm. Change the wall to 4 mm to obtain diameters of 20 and 28 mm.

Try [Altair Rolled Bellmouth](../Examples/collections/surface.md#139-altair-rolled-bellmouth) for a path with tangent arcs. Edit **Bellmouth** to see how one thickness controls the straight neck, flare and curled rim.

## Pattern a revolved cut or join

1. Draw a closed section. In **Revolve**, select the sketch and axis, set the revolve angle, and choose **Cut** or **Join** with the target body.
2. Choose **Rectangular** to move the profile and axis together along a [rotated grid](#rotate-a-rectangular-solid-pattern), or **Circular** to rotate both about a center in the sketch plane. Use **Pick Center on Sketch Plane** or enter its coordinates for a circular layout. A full turn spaces copies evenly. A partial signed sweep places the last copy at the entered angle. The count includes the original.
3. Check the profile and axis guides, then **Preview** the material added or removed. **Apply** saves the layout, revolve angle, and target as one feature. Counts, spacings, center, and angles accept named parameters.

## Pattern an additive extrusion

1. Finish a boss or rib sketch, open **Extrude**, and choose **Join** and its target body. A sketch on the target’s face can start at the face when the sweep and stock form one connected solid. For other sketches, set a start and direction that overlap the stock and extend beyond it.
2. Choose **Rectangular** or **Circular** in **Pattern**. Set the signed spacings or circular center and sweep. The viewport shows all positions before Preview. Use **To Face** on a sloped face to give each copy the height it needs to reach the same plane.
3. Check **Material added**, then choose **Apply**. The same target body contains the complete array. Edit the extrusion to change the layout, pitch, or depth together.

## Repeat an existing machining feature

1. Select a single-center **Hole**, a fixed-depth **Extrude Cut**, or a fixed-depth **Extrude Join** in the timeline. Choose **Repeat Feature** from its menu or the **Model** menu. A Join source updates one body. Cut sources retain their original stock scope.
2. Choose **Linear X**, **Linear Y**, or **Circular**. Count includes the original and ranges from 2 to 32. Set [Grid Angle](#angle-a-linear-feature-repeat) to turn a linear row away from its source axis. A negative spacing reverses the direction. A full circular sweep spaces positions evenly. A partial sweep puts the last position at the signed angle.
3. Enter dimensions or named parameters, or drag in **Arrangement Plan**. For a linear repeat, drag the square on the first copy along the dashed line to set spacing. For a circular repeat, drag the crosshair to place the center and the square to set the signed sweep. **Look at Source Plane** faces the source in Solid. **Pick Center on Source Plane** places a circular center by clicking in Solid.
4. Enable **Replace formulas when placing** if you want a drag or viewport pick to replace a protected value. A drag replaces only dimensions it changes, using millimeters or degrees. Press Escape during a drag to restore the starting arrangement and keep editing.
5. Choose **Preview** after typing, or release a drag to check the layout with OCCT. The previous solid stays visible while you drag and until the new arrangement succeeds. If a copy overlaps, misses the stock, or creates an invalid solid, adjust the arrangement. Choose **Apply** to save the verified pattern as one timeline feature.

Changing the source sketch or source machining dimensions updates the copies. Suppress the Repeat Feature to inspect the source alone. If the source is suppressed, deleted, or changes to a different operation, restore it or open **Edit Feature** and select another compatible source. The layout follows shared rigid moves of the source stock.

### Angle a linear feature repeat

Use **Repeat Feature** when you already have a hole, pocket or boss in the timeline. On [Acamar Cooling Bridge](../Examples/collections/cooling.md#198-acamar-cooling-bridge), one joined fin and one cut produce thirteen matching fins with recessed inlays.

1. Choose the source feature, then **Model → Repeat Feature**. Choose **Linear X** or **Linear Y** to set the starting direction on the source plane.
2. Set **Spacing** and **Grid Angle**. Positive angles turn the selected direction counterclockwise when looking at the source plane. With **Linear X**, a 30° angle and 20 mm spacing place the next copy 17.32 mm along X and 10 mm along Y. The feature stays parallel to the original.
3. Use **Arrangement Plan** to check the row. Dragging the spacing handle follows the angled line and leaves the angle unchanged. Choose **Preview**, then **Apply**.

The angle can be a value from −360° to 360° or a named parameter. The repeat pivots around the original feature. In Acamar, the seed sketches also use `slope` to keep the middle fin centered as the row swings.

## Rotate a rectangular solid pattern

To put a row of controls on a slope while keeping their markings level, give the openings and the controls the same **Grid Angle**. Try it on [Furud Index Plate](../Examples/collections/fixtures.md#197-furud-index-plate).

1. Choose **Rectangular** in **Body Pattern**, **Hole**, **Extrude** or **Revolve**. Set the column and row counts and the signed distances between neighbors. The count includes the seed.
2. Enter **Grid Angle** from −360° to 360° or use an angle parameter. At 0°, columns follow local X and rows follow local Y. Positive angles turn the column direction toward local Y. The row direction turns with it. A negative step reverses travel along that direction.
3. Choose **Preview**. The grid pivots about the seed and each copy keeps its orientation. A skipped position keeps its row and column number. Choose **Apply** to save the pattern.

Furud uses the same XY plane, 22 mm column step, 19 mm row step and `rake` angle for two cuts and four body patterns. To keep the 4 × 3 array centered about the origin, the seed sketches also use `rake`. Their centers are offset by half the grid span in each direction. Change `rake` from 20° to −20° and recall **Rake**. All twelve pins still line up with their bores and the white marks stay horizontal.

## Pattern a solid

1. Select a body and choose **Model → Body Pattern**. Choose **XY**, **XZ**, or **YZ**, or use **Pick Planar Face**. A face can belong to the source or a separate body. **Choose Face** also lists earlier faces on hidden bodies.
2. For **Rectangular**, set the counts, signed steps and [Grid Angle](#rotate-a-rectangular-solid-pattern). For **Circular**, enter the instance count, center, and signed sweep. The center uses world datum coordinates or face coordinates measured from the face centroid. **Look at Pattern Plane** faces the plane and frames the selected support face. If Blueprint comparison is active, pick and snap to the centroid in the shaded pane. A full turn spaces the bodies evenly, and a partial sweep places the last body at the entered angle.
3. Choose **New Bodies** for independent copies or **Join Source** to make one connected solid. Joined copies can meet along faces or overlap, including in a chain where each copy meets its neighbor. The count includes the source.
4. Choose **Preview**, then **Fit Pattern** above the Apply row to frame the result. **Join Source** reports the material added and keeps the source body’s name. If the layout leaves a gap or adds no material, the last valid preview stays visible while you adjust the pattern. The result follows edits to the source or selected face.

With **New Bodies**, changing the **Source** or switching between **Rectangular** and **Circular** creates separate copies. Restore the earlier source and layout to recover each matching copy’s saved name and visibility.

### Pattern bodies along a helix

1. Select the seed body. Choose **Model → Body Pattern** and select **Helical**. Use a datum plane or pick a planar face. The pattern axis passes through the chosen center, normal to that plane.
2. Enter **Instances**, including the seed. Set **Angle per Step** and **Axial Step**. Each step rotates by that angle and advances by that distance along the axis. Reverse either sign independently. An XY pattern with 21 instances, 27° and 4 mm gives 20 steps, 540° of rotation and 80 mm of rise.
3. Use **Keep Orientation** if each copy should stay parallel to the seed as its center follows the helix. Skip positions to leave gaps. All remaining copies keep their original angular and axial positions.
4. Choose **New Bodies** or **Join Source**. A joined pattern needs enough contact between copies to form one connected solid. Preview the pattern and choose **Apply**.

In [Antares Helical Rotor](../Examples/collections/flow.md#151-antares-helical-rotor), change the angular step while the axial step stays fixed. See [helical patterns through MCP](mcp.md#pattern-a-body-along-a-helix) to create or edit a pattern by formula.

### Skip body copies

In **Body Pattern**, open **Pattern Positions**. Clear the checkboxes for gaps in a row, grid or circle. The seed stays in place. Keep at least one copy. Preview the remaining copies before applying, especially with **Join Source**, which still needs one connected solid.

A gap keeps its row and column or circular position when you edit the count or pitch. Shrink the pattern past a gap and its checkbox becomes a restore button. Grow it again and the gap returns. Select **Restore All** to clear every gap. With **New Bodies**, restoring a copy brings back its saved identity and appearance. Review downstream features that depend on a skipped copy.

Try [Libra with two vacant sockets](../Examples/collections/fixtures.md#leave-two-sockets-empty).

### Keep circular copies parallel

Choose **Circular → Keep Orientation** to move the center of the source’s world-aligned bounding box around the circle while keeping all copies parallel to the original. The center follows edits to the source bounds. Pick an orbit axis away from that center. A centered pattern would place every copy on the source.

Use a datum or a planar support. The option works for a signed partial sweep and a complete circle. Leave it off when the parts should turn with the orbit. Editing the checkbox preserves the existing positions’ body IDs for **New Bodies**.

On [Libra](../Examples/collections/fixtures.md#107-libra-socket-carousel), compare the slots in Top view. They all point the same way with **Keep Orientation** selected. Clear it to see a quarter-turn at the third socket.

## Pattern a body at sketch points

The [Wezen Valve Cover](../Examples/collections/flow.md#192-wezen-valve-cover) uses the same sketch to drill 16 holes and place 16 socket-head screws. Increase `spread` from **26 mm** to **32 mm** to move the four innermost screws and their holes together.

1. Finish a layout sketch with points, circles or arcs. For fasteners, use the layout for [Hole from Sketch Plane](#drill-from-a-sketch-plane) and [seat one fastener](#seat-a-fastener) in the first hole.
2. Select the solid you want to repeat. Search for **Sketch Point Pattern** with **⌘K** and choose **Layout Sketch**.
3. Choose **Seed Reference** at the source position. Check the other positions under **Copy Centers**. The first center represents the original. Each additional center creates one copy. Choose 2 to 100 distinct centers in total.
4. Choose **New Bodies** to keep the copies separate or **Join Source** when they form a single connected solid with the original. Check **Preview** and **Apply**.

The source stays in place. Each copy moves by the distance and direction from the first center to its own center, keeping the original orientation and any offset from the sketch. To make the whole set follow a moving first hole, attach the source to that hole. Check **File → Parts List…** to see the original and its unmodified copies on one [quantity row](shop-drawings.md#parts-list). Changing one copy’s geometry gives it a separate row. See [sketch point patterns through MCP](mcp.md#pattern-a-body-at-sketch-points).

## Pattern a body along a sketch curve

1. Position the original body at the start of a guide. Choose **Model → Path Pattern**. Select a **Path Sketch** and a non-construction **Curve**, or click a line, arc, circle or cubic spline in the viewport.
2. Enter **Instances**, including the original. MacCad measures equal distances along the curve. Open curves include both endpoints. A circle starts on sketch +X and stops one step short of repeating the original.
3. Choose **Follow Tangent** to rotate each copy and its offset with the path. Choose **Keep Orientation** to keep the same offset and orientation throughout the pattern. **Reverse Direction** starts at the other end of an open curve or goes clockwise around a circle. The source stays put, so reposition it if you want it centered on the new starting point.
4. In **Pattern Positions**, skip copies to leave gaps. The preview marks skipped positions with crosses and leaves the spacing unchanged. Use **New Bodies** for individual parts or **Join Source** for copies that touch or overlap to form one solid. Choose **Preview**, then **Apply**.

In [Alhena S-Curve Conveyor](../Examples/collections/mechanisms.md#152-alhena-s-curve-conveyor) four patterns share a spline and a count. The outer collars follow the turning slats because their offsets rotate with the tangent. See [Path Pattern through MCP](mcp.md#copy-a-body-along-a-sketch-curve).

### Follow connected curves

In **Path Pattern**, turn on **Connected Curves**. For an open path, choose an end curve as **First Curve**. For a loop, choose the curve where the pattern should begin. Use 2 to 16 lines, arcs or splines that meet at their endpoints in one sketch. Remove branches before tracing the path.

Check **Path Length** and **Spacing on Path** in the editor. Spacing carries through each joint. A copy exactly on a corner follows the outgoing curve. The last copy on an open route uses the arriving direction. A loop reserves one full interval between the last position and the first. **Reverse Direction** on a loop keeps the starting point and changes the direction of travel.

MacCad remembers the individual curves when you apply the pattern. After extending a guide, edit the pattern and choose **Retrace** to include the new curves. Preview the new positions before applying.

In [Bellatrix Indexing Loop](../Examples/collections/mechanisms.md#153-bellatrix-indexing-loop) the shoes, collars and pivots all follow the same six curves. See [Connected curves through MCP](mcp.md#follow-connected-sketch-curves).

### Set a fixed pitch

In **Path Pattern**, choose **Instances**, turn on **Set Pitch** (**Fixed Pitch** in 0.5.0) and enter **Pitch** as a length or a parameter. The first position holds the original. Each subsequent position advances by that distance along the path, including any position you skip. Adding a position leaves earlier copies where they are.

For example, five positions at a pitch of 20 mm occupy 80 mm of the path. On an open path, **Unused Length** measures the distance left at the end. On a loop, **Seam Gap** measures the distance along the path from the last position back to the first. Leave at least 0.001 mm at the seam. This check measures positions, so use the clearance tools to check whether the actual parts fit.

Turn off **Set Pitch** to distribute the same count evenly across the whole path. Try [Electra Contact Rotor](../Examples/collections/mechanisms.md#154-electra-contact-rotor) or [set the pitch through MCP](mcp.md#set-a-fixed-pitch).

### Vary path pattern pitch

Use **Vary Pitch** to spread carriers out as they travel along a guide. This option requires MacCad 0.6.0 or later.

1. In **Path Pattern**, choose at least three **Instances**. Turn on **Set Pitch**, then **Vary Pitch**.
2. Enter **Start Pitch** for the distance from position 1 to 2, and **End Pitch** for the last interval. MacCad increases or decreases each successive interval by the same amount. With five positions and pitches of 8 and 14 mm, the gaps are 8, 10, 12 and 14 mm. Position 5 is **44 mm** along the route.
3. Check **Travel** and **Unused Length** before applying. On a closed path, check **Seam Gap** instead. Skipped positions consume their intervals. Keep at least 0.001 mm between positions and across the seam.
4. To keep both ends in place, keep the count and the sum of the two pitches constant. In [Tarazed Spacing Track](../Examples/collections/fixtures.md#166-tarazed-spacing-track) the first pitch is `entry_pitch` and the last is `pitch_sum - entry_pitch`. Swap the values by changing just `entry_pitch`. **Reverse Direction** instead changes which way MacCad follows the guide.

Turn off **Vary Pitch** to use the start pitch throughout. If that pitch no longer fits, reduce it or turn off **Set Pitch** to distribute the positions evenly. [Set variable spacing through MCP](mcp.md#vary-path-pattern-pitch).

## Move and rotate a body in the viewport

Select one visible solid and start **Move / Rotate → By Axes**. Drag an **X**, **Y**, or **Z** arrow to move along a world axis. Drag a colored ring to adjust its matching Rotation field around the selected **Rotation Pivot**. Release to rebuild the native Preview, then choose **Apply** to commit the change in one Undo step. Dragging a linked field adds an adjustment to its expression.

Press Escape during a drag to restore the previous draft. Orbit to expose an end-on arrow or an edge-on ring. Use the inspector fields while Blueprint or Section is open. After typing a move, choose **Preview** to place the handles on the current native result. For a **Body Centroid** pivot, Preview calculates the exact center of mass before the rings appear.

## Move bodies together

1. Choose **Model → Move Bodies…** or search for **Move Bodies** with Command-K. Check at least two visible solids. The checklist identifies bodies whose placement is controlled by an assembly relationship.
2. Choose **World Origin** or enter a shared **World Point**. Enter rotations in degrees and signed translations in the document units. MacCad rotates every solid about that point in X, Y, Z order, then applies the same translation.
3. Choose **Preview**, compare **Current** and **Proposed**, then choose **Apply Move**. MacCad creates one editable Move / Rotate feature for each body. One Undo reverses the entire placement.

If a part belongs to a rotated or translated component, its individual move stores the shared pivot in that component’s coordinates. This keeps the same physical center when you edit the angle later. If the local coordinates exceed the supported range, MacCad combines the rotation offset and translation into one displacement.

## Place a linked instance

Select a source solid and choose **More Body Tools → Create Linked Instance…** in its inspector or **Model → Linked Instance…**. Each feature creates one placed copy. Enter its rotation, pivot, and signed displacement, using named parameters if needed. Choose **Preview** and **Fit Source and Instance**, then **Apply**. Each instance has its own body name, visibility, and placement. Select its **Linked Instance** feature to change its placement or find the source in **References**.

Edit an upstream source feature to rebuild all instances that depend on it. To add machining shared by the instances, choose **Edit Source Before Instances…** from the source body or a Linked Instance feature. MacCad opens feature insertion with the source selected. Add the source operation, preview the downstream rebuild, and keep the change. With **Continue Body History** enabled, the linked copies take the revised source shape and keep their placement. Apply later features directly to a placed body for changes specific to that instance.

### Make a placed instance independent

1. Select the placed body or its **Linked Instance** feature and choose **Make Independent…**. You can also find it with Command-K.
2. Compare **Current** and **Proposed**. Choose **Make Independent** to keep the copy or **Cancel** to keep the link.
3. Edit the copied sketch, extrusion, machining, or placement in Features. In **Parameters**, MacCad adds `_copy` to the copied parameter names and updates the formulas that use them. The placed body keeps its name and appearance, and its dimensions follow the copied history after you save and reopen.

Use this workflow for a standalone distance extrusion, its local Cuts, Holes, Fillets, Chamfers, and rigid moves, or a standalone STEP body. If the source uses another body's geometry, or a required reference cannot be verified on the copy, MacCad reports the issue and keeps the link.

## Build a fitted part

1. Select a source solid and choose **Model → Build Fitted Part…**, or search for **Build Fitted Part** with Command-K. Choose **Open Enclosure**, **L Bracket**, or **Adapter Sleeve**. The enclosure opens along the source's local +Z, the bracket has a base and a back on local −Y, and the sleeve is open at both local Z ends.
2. Enter **Clearance** and **Wall thickness**. Both fields accept named length expressions. The fit uses the source's rectangular bounds in its local axes. Use **Preview** and **Fit Source and Part** to check the result, then **Apply** to add a separate body. **Cancel** keeps the current model.
3. To change the shape, dimensions, or source, use **Edit Feature** on the **Fitted Part** row. To add or remove material on the source, choose **Insert Before…** on the fitted feature and keep **Continue Body History** enabled. The fit rebuilds from that source version.

With **Follow Source Position** on, the part follows both rigid source moves and the source's applied assembly pose. Turn it off to hold the current pose while the fit still rebuilds from source dimensions. You can then move it independently, make it the moving body of a joint, or link its edges into a sketch. To reuse a saved fit together with its source, use **Insert Reusable Part → All Bodies**.

## Connect bodies and check motion

Choose [**Smart Joint**](assembly-motion.md#smart-joints) to find a bore, seat a screw, mesh gears or constrain planes. The steps below describe manually placing motion joints using face centers.

1. Open **Model → Assembly Motion…** or search for **Assembly Motion** with Command-K. Choose **Add Joint**, then **Fixed**, **Hinge**, **Slider**, [**Helical**](assembly-motion.md#create-a-helical-joint) or a [joint with independent axes](assembly-motion.md#move-independent-axes).
2. Choose a fixed body and planar face, then a moving body and planar face. Use the pick button beside each face to select it in the viewport, or choose it from the list. At zero the faces meet with opposed normals. The fixed face's centroid is the pivot, its outward normal is the positive axis, and a persistent outer boundary sets how the faces turn in their planes. New joints prefer straight outer edges and match their directions in the original model coordinates, starting with positive X, then Y and Z. Reopening a saved joint preserves its recorded edge.
3. For a hinge, enter the signed angle and travel limits. For a slider, enter signed distance and limits in the document's units. For a helical joint, enter the angle, angle limits and signed lead per turn. Drag the slider or enter an exact value and choose **Preview**. Bodies connected downstream follow the movement. Overlapping solids are highlighted, and the inspector lists each verified pair and its shared volume.
4. Set **Minimum gap** and choose **Check Travel** to test the motion from the saved position to the draft, including hidden bodies. Leave zero for volume overlap alone. A positive gap flags contact and any separation below that value. Use **Gap against** to limit the minimum to a particular body, including a hidden one. Choose a stationary part to check moving parts against it, or a moving part to check its separation from the rest of the assembly. Both choices keep overlap checks active for every pair involving a moving part. **Quick** checks both ends and three evenly spaced points. **Adaptive** also checks the intervals between poses. It targets likely encounters and narrows the interval before the first observed overlap or gap violation.
5. Review the first violation, the body pair and the measured gap or shared volume. **Preview This Position** replaces the draft position with that sample. The preview highlights bodies that actually overlap. Choose **Apply** to save the current draft or **Cancel** to discard it.

### Orient a joint with two edges

Use **Fixed Edge** and **Moving Edge** in Assembly Motion to choose the orientation at zero. MacCad aligns their directions while keeping the two face centers together and their normals opposed. The directions beside the edge numbers use each part's original coordinates. A hinge then applies its angle and a slider applies its travel.

Choose **Automatic** to let MacCad pick a new direction. Only supported edges on the outer boundary are eligible. For a circular edge the direction points from its center to its start. Use **Preview** to check the whole moving branch before **Apply**. If a later edit removes the chosen edge, select a replacement on the same face.

Try a quarter-turn with the [Hydrus camera](../Examples/collections/products.md#101-hydrus-vision-head). Leave the fixed side on +X and choose a moving edge pointing along +Y. The lens turns from +X toward −Y.

### Interpret a travel check

**Reading the result.** Quick can miss a close approach between positions. Adaptive reports how many intervals it verified. With zero gap, a clear path rules out positive shared volume within the geometric kernel’s precision and faces can still touch. With a positive gap, a clear result means every interval met that threshold. MacCad checks the threshold without computing the exact smallest gap along the path.

Try [Ara](../Examples/collections/inspection.md#61-ara-clearance-tower). Change **Lift** from 6 to 106 mm and require a 1 mm gap. Quick misses the brass feeler. Adaptive shows a violation near 40.084 mm even though the solids never overlap. Repeat with 0.3 mm to verify the path.

Adaptive varies one control with the rest of the draft held fixed. It checks every pair involving a moving body, including its descendants. The bounds assume rigid translation along the slider or screw axis and rotation about a fixed hinge or shaft axis. For a helical joint, they combine rotation with constant axial travel per turn. MacCad checks the solved placements against those motions. It encloses the full swept path, including the bow of a rotating arc. Where those bounds come too close, it can still verify an interval if the native solid separation exceeds the maximum combined displacement plus the requested gap.

For a straight extrusion moving along its axis past a stationary part, Adaptive can extend the end profile through an entire interval and check that swept solid. The profile retains through holes. This works with planar sides parallel to travel and cylindrical walls along that axis.

Try [Tucana](../Examples/collections/machine-tools.md#65-tucana-linear-stage) with **Traverse** set to 106 mm. The shuttle slides along a 20 mm spindle inside a 20.2 mm bore. At a 0.1 mm minimum the four intervals clear. At 0.11 mm the gap already falls short in the starting position.

#### Check a transverse slide

A solid convex polygon with 3 to 16 straight sides can slide in any direction parallel to its end face. Adaptive joins the two end positions of the outline to form the full swept solid, then checks it against each stationary part. This works for oblique rails, even when the parts’ bounding boxes overlap. Sideways motion of a concave or perforated part uses the general checks.

For a tapered shoe, wedge or other convex solid with up to 32 flat faces and 90 straight edges, the slide can also run at an angle to all the faces. Adaptive takes the forward faces at the end of travel, keeps the trailing faces at the start and fills in the sides. It checks the enclosed volume against the original volume plus the projected area times travel. If it cannot verify the shape, it falls back to the general checks.

On [Aludra](../Examples/collections/machine-tools.md#114-aludra-precision-slide), the orange hexagon rides between two steel rails. Set **Traverse** to **125 mm** and check **Datum rail** at **0.125 mm**. All four intervals clear. At **0.13 mm** the shoe is already too close at the starting position.

When a solid round pin slides sideways past a parallel extrusion, Adaptive checks where the pin center passes closest to each line, circular arc and corner of the end profile. It also checks crossings of thin walls and through holes. Either the pin or the extrusion can move. The motion must be perpendicular to the pin axis. For diagonal travel, two parallel cylinders have a separate check. Other profiles use the general interval checks.

A round pin or a tube with one concentric through bore can also slide sideways past other stationary solids. The outside sweeps two semicircles joined by straight sides. The part of the bore that stays empty is the overlap of the two end openings. Once the stroke reaches the bore diameter, no open area remains inside the sweep.

Try [Umbra](../Examples/collections/inspection.md#122-umbra-bore-gauge). The 56 mm opening travels 32 mm around a fixed 23.6 mm hollow probe. Set **Scan** to **62 mm** and **Gap against** to **Hollow probe**. A minimum of **0.20 mm** clears both ways. Set **0.21 mm** to flag the starting position.

For two parallel tubes sliding sideways, Adaptive checks where their axes come closest. If one fits inside the other, the narrowest gap inside the bore occurs at an endpoint. If the smaller tube crosses the larger wall, Adaptive also searches for a position within that wall. These checks include a constant axial separation when the end faces sit at different heights.

On [Umbra’s outboard probe](../Examples/collections/inspection.md#find-the-tight-spot-between-samples), the ring and the small brass tube have a 0.125 mm outside gap at **Scan 42.37 mm**. The five Quick positions fall on either side of this minimum.

#### Check a diagonal slide

When a pin or tube travels diagonally past a parallel pin or tube, its radial clearance and the separation of its end faces change together. Adaptive finds the closest position along each interval. It checks the outer walls, the ends and any concentric through bores. A passage through the middle of a bore can be clear even when the rims collide partway through the stroke. The axes must remain parallel.

Open [Acrux](../Examples/collections/inspection.md#128-acrux-incline-gauge) and check **Climb** to **74 mm** against **Reference bush**. At **42.37 mm** the radial and axial gaps are each about **0.0884 mm**. The straight-line distance between the rims is **0.125 mm**. Quick misses the shortfall at **0.13 mm**.

#### Inspect a rounded stop

On the [Centauri comparator](../Examples/collections/inspection.md#100-centauri-comparator), set **Scan** to 132 mm and check a 0.21 mm gap against **Gauge shoe**. The five Quick poses miss the rounded nose. In **Sampled Positions**, the first shortfall is near 61.919 mm. The tightest gap occurs a little later, at 62.37 mm.

**Concentric rotation.** A turn preserves the gap between a rotating and stationary body if either body is rotationally symmetric around the motion axis. MacCad recognizes centered circular walls, cones, toroidal faces and end planes normal to the axis. A keyway or off-center hole breaks that symmetry. A translating screw nut still needs its own travel check.

Try the [Circinus dial](../Examples/collections/clocks.md#66-circinus-rotary-dial). Choose **Gap against → Bezel**. The perforated rotor has a constant 0.2 mm radial gap to the smooth bezel even as the holes rotate. The remaining assembly still participates in collision checks.

**Perforated rotors and bezels.** A drilled ring can still clear a rotor for the full turn. For parts with planar faces and parallel cylindrical walls, Adaptive can bound how far each body reaches from the hinge. On a straight extrusion it can also find a safe inner radius around an empty center. If the radial ranges stay farther apart than the required gap, the turn clears for that pair. If they overlap or a shape is unsupported, MacCad continues with its other checks.

In [Sextans with a drilled bezel](../Examples/collections/inspection.md#84-sextans-drilled-bezel), the moving pin reaches a radius of 57 mm and the 24-hole **Plinth** starts at 57.25 mm. Try **Gap against → Plinth** at 0.24 mm and 0.26 mm. Select **Ground stop** instead to check the closer flat face.

**Orbiting pins.** For two solid circular pins with flat ends and axes parallel to the hinge, the axial spacing stays constant. The pin centers come closest at an endpoint or when their radial directions line up. Adaptive checks those alignments between regular samples. Tilted pin axes and irregular profiles still use general interval checks.

In [Horologium](../Examples/collections/mechanisms.md#71-horologium-pin-indexer), set **Index wheel** to 360° and **Gap against** to **Stop pin**. A minimum gap of 0.24 mm clears the full turn. At 0.26 mm, open **Sampled Positions** to see the first shortfall near 37.02°. At the closest approach of 37.37°, the clearance is 0.25 mm. Choosing the moving **Orbit pin** as the gap target would also include its mounting contact.

**Flat stops and corners.** For a solid round pin and a straight-sided stop, Adaptive looks for the closest point on each edge and corner of the stop profile. It also checks where the center path crosses a thin rib. The pin and the stop extrusion must be parallel to the hinge axis. Either can move. The check supports up to 64 faces and 256 edges in the stop, including polygonal through holes.

Try [Sextans](../Examples/collections/inspection.md#83-sextans-limit-gauge). Set **Index wheel** to 360° and choose **Gap against → Ground stop**. The 54 mm orbit and 3 mm pin radius leave 0.125 mm to the flat face at 123.37°. Check 0.12 mm and 0.13 mm. Only the second requirement falls short.

**Rounded stops and off-center bores.** Adaptive also checks circular arcs, including the curved portion of a fillet and the edge of a through bore. For an axial extrusion, it tests the actual arc between the endpoints and where the pin’s center path crosses the arc. This catches narrow walls even when the pin fits inside the bore at center alignment.

In [Pyxis](../Examples/collections/inspection.md#91-pyxis-corner-gauge), the 4 mm fillet center is 61.125 mm from the hinge. Subtract the 54 mm orbit radius, the 3 mm pin radius and the fillet radius. The remaining 0.125 mm gap occurs inside the arc at 98.37°. Inspect that pose under **Sampled Positions**.

**Offset races.** If a rotating pin runs inside a ring, the smallest gap occurs when the pin center gets farthest from the ring center. For flat-ended cylinders and rings parallel to the hinge, Adaptive checks this position between regular samples. If a pin could pass through a thin ring wall, it also checks where the center separation passes through the middle of the overlap range. Concentric rings can sit off the hinge axis. When the bore is offset from the outer cylinder, MacCad checks a solid pin against both circular edges separately.

In [Antlia](../Examples/collections/hardware.md#80-antlia-offset-race), the pin center follows a 54 mm radius around the hinge. The race center is 3 mm off the hinge axis. At 147.37°, the 3 mm radius pin reaches 60 mm from the race center. The 60.25 mm bore radius leaves a 0.25 mm gap.

**Flat bearing faces.** During pure rotation, two straight extrusions with end faces perpendicular to the spin axis keep the same axial separation. Adaptive can verify flush contact at a zero minimum gap even when the assembly is tilted. A positive minimum still requires space between the bodies. [Try both checks on Mirzam](assembly-motion.md#move-the-mirzam-crank). Helical motion changes axial separation and needs a separate sweep.

For close approaches MacCad subdivides uncertain intervals within a limited work budget. Contact, complex shapes, unavailable poses or unexpected motion can leave ranges **unresolved**. Open **Sampled Positions** to find them and try a shorter range. An observed overlap proves interference, but its position can be later than the first contact.

Reopen **Assembly Motion** to edit a joint. Use **Detach at Current Pose** to keep its verified placement as a Move / Rotate feature, or **Remove Joint** and **Apply** to return the moving branch to its authored placement. To repair a missing anchor, select a current planar face and preview the joint. STEP and STL use the applied assembly positions. Feature and sketch editing use the authored positions, and linked solid-edge sketch projections require independent curves before joints can be added.

### Drive a lead screw and nut

1. Model a lead screw and its linked matching nut. Choose **Assembly Motion → Add Joint → Screw Drive** and select the **Matching Nut**. The linked shaft supplies the axis, hand, and lead. The initial position is a whole pitch at or below the middle of the usable shaft.
2. Enter a signed **Screw Angle** or use the slider. The shaft turns around its own axis and the nut stays oriented while it translates. Positive angles move a right-hand nut toward the shaft origin and a left-hand nut away from it. The inspector shows the current nut position and the available angle range.
3. Choose **Preview** and **Check Travel**. Choose **Adaptive** to check the intervals or **Quick** for five samples. Both checks include descendants of the shaft and the nut. A native overlap check that cannot be evaluated appears as incomplete. Choose **Apply** to save the new pose in one edit or **Cancel** to return to the prior pose.
4. Choose **Detach at Current Pose** to bake both bodies into editable Move / Rotate features in one undoable operation. Use **Remove Joint** and **Apply** to return the pair to its authored positions. If a source or a saved angle needs repair, reopen **Assembly Motion** to select a valid linked pair or bring the angle within the new range.

Save the native document to retain the drive. Use **Insert Reusable Part → All Bodies** to bring the linked assembly into another model.

## Insert a reusable part

1. In the destination document, choose **File → Insert Reusable Part…** or search for **Insert Reusable Part** with Command-K. Choose a saved `.maccad` file.
2. Choose **All Bodies** for the full model, **Selected Bodies** for individual solids, or **Component** and a source name for a complete component. Component includes its unmodeled sketches, even if it has no solids. If its history or an assembly relationship requires another component, Preview identifies the dependency. Choose **All Bodies**, or **Full Model** for a sketch-only source, to keep the complete history.
3. Choose **Preview** to rebuild the source history with fresh identities. Use **Fit Preview** to frame the inserted geometry. The copy starts at the source coordinates, so existing bodies can overlap it. Choose **Apply** to append the copy, or **Cancel** to discard the preview.

The copy has its own editable sketches, features, and named parameters. Component insertion keeps the source's saved position and orientation under a new component that you can place with **Move Component**. MacCad adds a numeric suffix when an incoming component or parameter name is already in use. The open document keeps its own units and camera. **Undo** removes the entire insertion in one step.

## Keep a reusable Part Library

### Save a reusable feature group

Make a spindle housing that has its flange holes but still needs the retainer pattern. Open [16 Spindle Cartridge](../Examples/16%20Spindle%20Cartridge.maccad) and choose **File → Part Library… → Feature Group…**. Select **Flange Mounting Bolt Circle**. The summary should show three features and one solid. Name the group **Housing blank** and save it.

In a new document insert **Housing blank** at the origin and apply the preview. Change `mounting_pcd` from **88 mm** to **90 mm**. The holes move outward **1 mm** each. The original cartridge stays unchanged.

You can choose several operations from different branches. MacCad includes each operation’s required sketches, upstream solids, sibling outputs and named formulas. If one selection already depends on another, their common history is copied once. Later machining and assembly joints stay in the source. The library stores an independent copy of the resulting bodies. Inserting it creates editable features with fresh IDs and preserves any unrelated parameters in the destination. Use Undo to remove the entire insertion.

For MCP, pass `revision`, `name` and a nonempty list of distinct solid operation IDs as `featureIDs` to `maccad_save_library_part`. Use `featureIDs` alone without `componentID` or `bodies`. The result includes the saved part ID, feature names and parameter names. Preview `maccad_insert_library_part` with that `partID`, then apply the plan. Run [the exercise](../Scripts/verify-feature-group.py) against a Debug build with the scratch wrapper.

### Save bodies or a component

Activate a component and choose **File → Save Component to Part Library…** to save all of its editable history, including unused sketches. A sketch-only component can use this command and appears with a sketch icon. If the component references geometry owned by another component, the capture explains which history must be included.

1. In the source document, choose **File → Save to Part Library…**, select the solids to keep, and enter a name for the copy. Include the active dependencies and both endpoints of internal assembly relationships. MacCad rebuilds the selection’s editable history and named parameters and shows a shaded thumbnail of the group when its meshes fit the thumbnail budget.
2. In the destination document, open **File → Part Library…**. Check the target document name, then choose **Insert at Origin** or drag a saved copy onto the world XY plane in the solid viewport. A saved component places its authored origin there and keeps its rotation, with its bodies and sketches moving together. A body group anchors at the first saved body’s origin in source order. Choose **Fit Preview** to frame the copy, then **Apply** to add its independent history in one undoable edit.
3. Search the library by name. Rename or remove a saved copy from its row. Copies you already inserted keep their own histories. Use **Export MacCad Part…** to save an individual editable `.maccad` package.
4. Use **Export Library Pack…** to back up the library to a `.maccadlib` file. In another MacCad library, use **Import Library Pack…**, review the part names and duplicate names, then apply the import. Each imported part becomes a new saved copy. Cancel the preview to leave the library as it was.

The local library holds up to 50 parts and 25 MiB of part and thumbnail data. Library changes are separate from document history. Store a backup where you keep your project files.

If **Library Needs Recovery** or **Partial Library** appears, you can still insert, export, or remove the verified copies that the library can read. Review the diagnostics and use **Remove…** beside a damaged copy. Use **Refresh** after another MacCad window changes the library. Saving, renaming, and whole-library pack transfer become available once all rows can be read and the library fits its limits. **Reset Library…** clears all saved copies after explicit confirmation. Copies already inserted and documents already exported remain available.

## Mirror a solid

1. Select a body and choose **Model → Mirror Body**. Choose **XY**, **XZ**, or **YZ**, or pick a planar face from the model.
2. Use **Plane Offset** to shift the mirror plane along its normal. A face uses its outward normal. The offset accepts arithmetic and named parameters.
3. Choose **New Body** for a separate mirrored copy or **Join Source** to make one symmetric solid. A joined mirror can meet the source along a shared face or overlap it. For a half model, choose the face at the symmetry boundary or the datum it lies on.
4. Choose **Preview**, then **Fit Mirror** above the Apply row to frame the result. **Join Source** reports the material added. The result follows edits to the source, support plane, and offset. If an offset separates the halves or adds no material, the last valid preview stays visible while you correct it.

Changing the **Source** of a **New Body** mirror creates a separate copy. Returning to an earlier source restores that copy’s name and visibility. Features that reference the earlier copy can rebuild once it returns.

## Split a solid

1. Select a body and choose **Model → Split Body**. The YZ datum starts centered on the target bounds. Choose another datum, an earlier solved sketch under **Sketch Planes**, or **Pick Planar Face**. A hidden sketch can serve as the plane. Use **Center on Target** to center a datum on the current target.
2. Use **Plane offset** to place the split along the displayed normal. A picked face uses its outward normal. A sketch uses its own normal and follows edits to its plane. Its drawn outline does not limit the split.
3. Choose **Keep Both**, **Keep Positive**, or **Keep Negative** under **Sides to keep**. The positive side follows the plane normal. Use **Preview** to check the retained volumes and **Fit Split** above the Apply row to frame the result. Choose **Apply** to keep the split. The negative side keeps the target's name and history. The positive side keeps its own body identity. If a later edit discards a side, restore it or replace the affected downstream references.

**Pick Planar Face** shows the input solid. Press Escape to return to the ready preview. If the new plane misses the solid or lies on its boundary, the last valid split stays visible with Apply disabled. If the sketch reference is lost, open **Edit Feature** and choose another plane.

## Combine or intersect solids

1. Select the body you want to update and choose **Model → Boolean**. Add one or more tool bodies by name with **Add Tool**, including hidden bodies. With **Pick Tools**, click visible bodies to include or remove them, then choose **Done Picking**. Escape restores the previous picks and their ready preview if the other inputs are unchanged.
2. Choose **Union** to combine the bodies, **Cut** to remove all the tool volumes from the target, or **Intersect** to keep the material shared by the target and every tool. Turn on **Keep Tools** to reuse the tools in later features.
3. Choose **Preview** to see the result with the tools hidden. **Show Inputs** brings back the target and assigned tools, including bodies you chose by name while they were hidden. **Fit Operands** frames those inputs. Their saved visibility stays as set. **Apply** keeps the target's identity and consumes the tools unless you chose to keep them. To edit a saved operation, select its Boolean feature. You can replace a tool in its named menu or remove its row.

## Rotate a solid around a pivot

1. Select a body and choose **Model → Move / Rotate**. In **By Axes**, choose **World Origin**, **Body Centroid**, or **World Point** for **Rotation Pivot**.
2. For **World Point**, enter the X, Y, and Z coordinates or named length expressions. **Body Centroid** follows the body’s center of mass before the move, including upstream size changes.
3. Enter the rotations and any translation, then choose **Preview** and check the pivot marker. Rotation runs in world X, Y, and Z order before translation. **Apply** keeps the same body and replays its downstream features.

Switching modes in **Move / Rotate** keeps the current **Target**. If the target lacks a suitable face or rim for alignment, choose the moving body explicitly in the **Target** menu or viewport.

## Scale a solid

Select a modeled or imported body and choose **Model → Scale Body**. Enter a dimensionless **Scale Factor** such as 0.5 to halve its dimensions. **Body Centroid** keeps the center of mass fixed. Use **World Origin** or enter three **World Point** coordinates to scale around a different pivot. **Preview** shows the resized solid and the pivot. **Apply** adds an editable feature to the same body. The factor and world coordinates can use named parameters.

Blueprint scales verified fillet, chamfer, and Hole dimensions with the solid. Shop drawings use the scaled hole sizes, pattern spacing, and rim positions once MacCad verifies that the cavities survived scaling and later modeling.

## Align two planar faces

1. Choose **Move / Rotate → Align Faces**, or search for **Align Faces** with Command-K. Choose the body to move and pick its **Moving Face**. Pick the **Fixed Face** on a second body in the viewport or through the face menu.
2. Choose **Opposed** to face the surfaces toward each other, or **Same Direction** to align their outward normals. The face centroids line up. A positive **Gap** moves the body along the fixed face’s outward normal. **Twist** rotates the body about that normal through the aligned face centers. Both inputs accept named parameters.
3. Choose **Preview**, then **Apply**. The bodies remain separate. The alignment follows both face references when their upstream geometry changes.

While replacing either face, the viewport shows the bodies in their input positions, including hidden bodies already assigned to the alignment. Choose **Fit Reference Bodies** to frame the candidates for the active pick. Escape or selecting the same reference restores the ready preview.

## Align a shaft with a bore

1. Search for **Align Circular Edges** with Command-K, or open that mode in **Move / Rotate**. Choose the moving body, then pick one of its circular rims and a fixed rim on another body. The viewport reveals tangent rims while either picker is active. The rim menus show diameters and include eligible rims on hidden bodies.
2. Check the arrows for both axes. Use **Same Direction** or **Opposed** to orient the moving body. **Axial Offset** moves its rim center along the fixed arrow. **Twist** rotates it around that axis. Both fields accept named parameters.
3. Choose **Preview** to inspect the arrows at the displayed rim positions. If an edit fails, the arrows stay with the last valid preview. **Apply** keeps both rim references and rebuilds the moving body when either input changes. If a rim is lost, choose **Replace Reference**, then **Fit Reference Bodies** to frame the choices. The assigned bodies are available at their earlier positions even when hidden. The other rim stays assigned.

## Shell an enclosure

Choose a method based on which dimensions need to stay fixed.

| Design goal | Shell settings |
| --- | --- |
| Give a box or [polygonal enclosure](#give-a-polygonal-enclosure-a-separate-floor) a thicker base | **Enclosure** (default) with **Independent Floor Thickness** |
| Hold the outside dimensions and remove [one or more faces](#open-several-faces-with-one-shell) | **General Offset → Inward** |
| Build around a [fixed inside fit](#keep-a-fixed-inside-fit) | **General Offset → Outward** |
| Keep the cavity closed | **General Offset → Sealed cavity** with [no openings](#make-a-sealed-cavity) |

### Set up an enclosure

1. Choose **Model → Shell** on a convex polygonal, rounded-rectangle, circular or obround prism without internal openings. Shell also accepts uniformly drafted convex polygons, tapered rectangular or rounded rectangular blanks and circular tapers with coaxial caps. For a tapered enclosure, set the **Draft Angle** when extruding the blank. You can also use **Draft Faces → Select All Walls** on an existing extrusion, or use a two-section **Loft** with corresponding rounded corners on the same axes. Moved and imported STEP bodies can supply these shapes.
2. Choose an eligible face in **Opening** or use the adjacent cursor button to pick it in the viewport. An original extrusion lists **Start Cap** and **End Cap**. Other solids list eligible faces and their areas. **Wall Thickness** is measured perpendicular to the exterior wall, even on a taper. By default the floor uses the same value. Turn on **Independent Floor Thickness** to set a different **Floor Thickness**. Both fields accept named parameters.
3. Choose **Preview**, then **Look at Opening** to face the cavity. Check **Stock Depth**, **Cavity Depth**, and the remaining material volume before **Apply**. The shell keeps the outside dimensions and target body identity. You can use the cavity floor as the support for a later feature such as Hole.

### Fit a lip and groove

The [Rivoli tachometer](../Examples/collections/transport.md#285-rivoli-tachometer) has a continuous locating lip around the blue case. The cover seats on the flat shoulders to either side of the lip. Four screw holes line up with the [mounting bosses](#add-mounting-bosses) inside.

[![The cover lifts away from the locating lip](../Examples/screenshots/285-locating-lip.webp)](../Examples/285%20Rivoli%20Tachometer.maccad)

1. Open a copy. Recall **Locating lip**, then **Groove** to look underneath the cover.
2. Edit **Instrument case • Lip** in History. Under **Lip and Groove**, check **Lip Width** at 1.4 mm and **Lip Height** at 2.4 mm. Both fields use named parameters. Cancel to keep them.
3. Edit **Dial cover • Groove**. It uses the same lip dimensions. **Each Side** adds 0.2 mm twice, for a cut 1.8 mm wide. **At Tip** adds 0.3 mm once, for a cut 2.7 mm deep.
4. Close the editor. In **Model → Parameters…**, change `lip_width` to 1.8 mm and apply. The cut becomes 2.2 mm wide. Both 4 mm walls keep their outer dimensions.
5. Recall **Redline**. Check interference between **Instrument case** and **Dial cover**. The shoulders meet at zero distance with zero overlapping volume.

To make a pair from scratch, extrude two identical profiles with their mating faces in the same plane. Choose **Model → Shell → Enclosure** on each mating cap and enable **Lip and Groove**. Choose **Lip** on one half and **Groove** on the other. Use matching wall thicknesses and enter the same parameter names for the lip dimensions on both halves. Put fit allowances on the groove.

Use a straight, undrafted solid extrusion with a supported enclosure profile. A lip must be shorter than the original extrusion. Leave at least 0.01 mm on each side and below the groove above the floor. These limits protect the geometry. Choose manufacturing clearances for your material and process.

[Edit the pair through MCP](mcp.md#match-two-enclosure-rims)

### Add mounting bosses

Open a copy of [Errai Control Housing](../Examples/collections/products.md#222-errai-control-housing) and recall **Mounting deck**. Six posts support a board above the engraved floor. Each post has four tapered ribs and a blind pilot hole.

1. Edit **Shell**. To start from a blank, choose **Model → Shell → Enclosure**, select the opening and enable **Mounting Bosses**.
2. Set **Columns** and **Rows** for up to 16 posts. X and Y pitch measure center to center in the opening plane. The grid stays centered under the opening. On Errai change **X pitch** from 40 to 36 mm. The two outer columns move 4 mm toward the center column.
3. Change **Wall Thickness** from 2 to 3 mm with **Independent Floor Thickness** off. The floor and post tops rise 1 mm. Each rib thickens from 1.2 to 1.8 mm. Choose **Preview** and **Look at Opening**, then **Apply**.
4. Edit the shell again. Try a **Pilot depth** of 17 mm. With 14 mm posts and the 3 mm floor, the pilot would reach the outside. Preview rejects the change. Cancel to retain the 12 mm pilots.
5. Select **Lettering** and choose [**Edit Engraving…**](#engrave-a-planar-face). Change **MC-222** to **MC-223**. The new part number fits between the posts on the raised floor.

Boss height starts at the inner floor. Pilot depth starts at the top of each boss. Leave at least 0.01 mm underneath and around the pilot. Set both pilot values to zero for solid posts. Rib length measures the reach beyond the post. Set it to zero for plain cylinders. Rib thickness follows 60% of the wall thickness up to one third of the boss diameter. Disable **Mounting Bosses** before switching methods.

[Automate this edit with MCP](mcp.md#automate-mounting-bosses)

### Give a polygonal enclosure a separate floor

Choose **Enclosure** on a straight prism with 3 to 16 sides. The outline can have unequal edges. Each corner must turn outward and each inset edge must still be at least 0.001 mm long. Pick either end of the extrusion. On imported STEP stock, choose the planar end face. Use **Wall Thickness** to offset every side inward, then set a separate **Floor Thickness** to control the depth from the opening.

Try [Apis](../Examples/collections/panels.md#110-apis-honeycomb-cassette). A 34 mm hexagon with 1.5 mm walls gives a 31 mm opening across the flats. With a height of 32 mm, an 18 mm floor leaves 14 mm of usable depth.

### Keep a normal wall on a tapered polygon

Set **Draft Angle** when extruding a convex polygon. Use **Enclosure** and pick the small or large end. MacCad offsets each sloping face by the wall thickness measured perpendicular to that face. A cross section parallel to the opening shows a slightly larger inset. The floor is measured along the extrusion direction.

Use a single draft angle with 3 to 16 sides. Both ends must retain the same set of straight edges. Check the narrow end of the cavity when increasing the wall or changing draft. In [Pleiades](../Examples/collections/products.md#111-pleiades-optical-array), preview a change from −12° to 6° to reverse the taper on all seven hoods.

### Shell a solid with General Offset

Choose **Model → Shell → Method → General Offset**. Pick a face to remove and use **Add Opening…** for additional faces. You can select up to 16 planar, [cylindrical](#open-a-cylindrical-wall) or [conical](#open-a-tapered-wall) faces on one solid. A [curved elbow](#open-a-curved-elbow) takes a single toroidal opening. On spherical stock, pick the [flat base of a dome](#hollow-a-spherical-cap) or [both ends of a sleeve](#open-both-ends-of-a-spherical-sleeve).

Set a uniform **Wall Thickness**. The default **Inward** direction keeps the original outside dimensions and offsets the remaining faces into the part, including the floor. Use **Preview** and **Section** to inspect the interior. If tight corners or narrow necks prevent a valid shell, try a smaller thickness or a different opening.

For a hexagonal socket, extrude a regular hexagon 20 mm, choose **General Offset**, pick the top face and enter 2 mm. The interior floor sits 2 mm above the bottom. Edit the wall thickness to move it along with the side walls.

### Thicken a face

Choose **Model → Shell → Method → Thicken Face** to turn one trimmed surface into a solid. This operation replaces the target body. Duplicate the body first if you want to keep both parts.

1. Choose the **Surface** you want to keep. A flat face with through holes gives you a plate with the same outline and holes. A cylindrical wall gives you a sleeve.
2. Choose **Inward** to grow toward the original material, **Outward** to grow away from it, **Symmetric** to grow equally on both sides, or **Two Sides** to set each distance separately. Thickness follows the surface normal.
3. Enter the thickness for your direction. For a symmetric wall, enter the total across both sides. Choose **Preview**. Inspect the rim and bore in Section before applying. Reduce the thickness if the offset would collapse a curved surface.

Choose a single plane, cylinder, cone, sphere, torus, Bézier face or B-spline face with a persistent reference. A successful result must form one valid solid. The editable history retains the source face and thickness.

### Thicken a spherical face

Select the curved face of a dome, band or sphere and choose **Model → Shell**. MacCad selects **Thicken Face**. Choose a direction and preview. Both skins share the original center. Keep the smaller radius above zero. On a concave face, **Outward** points toward the center.

On a complete sphere, a section through the center shows a closed cavity. On a trimmed face, each rim follows the rays from the center to the original edge. The opening angle stays fixed while the rim moves. To keep the opening planes fixed instead, use **General Offset** and select the [flat ends of the band](#open-both-ends-of-a-spherical-sleeve).

Try [Aquila Spherical Rotor](../Examples/collections/flow.md#137-aquila-spherical-rotor). Its retainer is centered on a 40 mm radius. Increasing the symmetric thickness from 4 to 16 mm changes the radii from 38 and 42 mm to 32 and 48 mm.

### Set independent wall distances

Choose **Thicken Face → Two Sides**. Set positive values for **Inward Thickness** and **Outward Thickness**. Their sum is the wall thickness. Inward points into the original material, so on a bore face the outward distance grows into the hole. Switching from **Symmetric** starts each side at half the total.

In [Callisto Seal Cartridge](../Examples/collections/hardware.md#136-callisto-seal-cartridge), **Independent seal faces** uses a cylinder of radius 38 mm. The inward expression `bore_stock` sets the bore radius to 38 − 2 = 36 mm. The outward expression `rim_stock` sets the outside radius to 38 + 4 = 42 mm. Edit either parameter to adjust one fit while holding the other fixed.

### Center a wall on a surface

Select **Thicken Face → Symmetric** when a sketch or guide describes the middle of a part. A **Total Thickness** of 4 mm places the two skins 2 mm from that reference. On a cylinder with a 20 mm radius, the resulting sleeve has a 36 mm bore and a 44 mm outside diameter. Both offsets must fit the local curvature.

In [Oberon Spring Fixture](../Examples/collections/hardware.md#135-oberon-spring-fixture), edit **Centered leaf** to see the direction and the expression `leaf_gauge`. Change the parameter to move both skins together. The guide remains in the model history and the resulting solid has no internal dividing face. Use [Section](inspection-and-exchange.md#blueprint-and-section) to compare the area and centroid of each leaf.

### Thicken a freeform face

1. Build a [guided rectangular loft](#guide-a-rectangular-loft) and select one bowed side. Choose **Model → Shell**. MacCad selects **Thicken Face** and labels the surface **Freeform**.
2. Choose **Inward** to keep the outside skin fixed. Enter the thickness and preview. Use **Section** through a bend to inspect the gap between the two skins. Thickness is measured normal to the face, so the offset can move in several axes.
3. Apply and pattern the resulting body. In [Tethys Vane Wheel](../Examples/collections/flow.md#134-tethys-vane-wheel) one thickness controls all 18 copies, including the original.

Freeform thickening handles one face with up to 1,024 smooth patches. MacCad samples curvature on each patch and checks the completed solid for self-interference. Tight bends may fold at large offsets. Reduce the thickness or soften the guide if the preview fails. **General Offset** uses a separate list of eligible openings.

### Round the corners of an outward shell

Choose **General Offset → Outward**, select the faces to open and enable **Round outside corners**. The outside blends around convex corners with a radius equal to the wall thickness. The original solid defines the cavity. Clear this option for intersecting walls. The round option requires an open shell.

### Open a cylindrical wall

Start with a ring. Pick the outside cylinder and choose **Shell → General Offset**. With **Inward**, the two ends become flanges connected by a sleeve around the bore. Pick the inside cylinder instead to leave an outer sleeve with inward-facing flanges. **Outward** preserves the space occupied by the original ring. The new ends extend beyond it.

A single open cylinder needs a connection between the ends. Start with a through bore or choose a different opening if Preview reports disconnected ends. Leave enough room for both flanges.

Try [Eridanus](../Examples/collections/hardware.md#93-eridanus-bobbin-rack). The first bobbin starts as a 44 mm long ring, Ø48 mm outside and Ø16 mm inside. **Open outside** removes the cylindrical face at Ø48 mm. A 2 mm wall leaves a Ø20 mm hub between the flanges. Change `reel_wall` to 6 mm. The hub grows to Ø28 mm and the space between the flanges falls from 40 to 32 mm.

### Open a tapered wall

Select the conical face of a tapered ring and choose **Model → Shell**. MacCad selects **General Offset** and lists the opening as **Cone** with a face number. Choose **Inward** to leave two tapered flanges and a connecting sleeve. To keep the tapered outside instead, choose the bore as the opening. The thickness of a retained cone is measured perpendicular to the slope.

Try [Indus](../Examples/collections/mechanisms.md#96-indus-tension-rollers). Each roller starts at Ø64 mm and tapers to Ø40 mm over 48 mm. The Ø20 mm bore stays straight. With **Outward**, each flange extends along the existing taper. Leave room for the smaller end to clear the hub and the pin.

### Open both ends of a spherical sleeve

Revolve a circular arc about a diameter, closing the sketch to the axis at both ends. For **General Offset**, pick the two parallel end planes of the solid. Either selection order works. **Inward** keeps the outside diameter, **Outward** keeps the inside diameter and both rims stay at their original heights. Both spheres must cross each end plane. For an outside radius of 40 mm and planes 24 mm either side of center, the inward wall must be thinner than 16 mm.

Try [Adhara](../Examples/collections/hardware.md#127-adhara-spherical-coupling). Measure at the equator to check the radial wall. The rings on the cut ends are wider because the surface meets each plane at an angle.

### Hollow a spherical cap

Start with a solid dome bounded by one spherical face and a flat base. Select the base and choose **Model → Shell → General Offset**. **Inward** keeps the outer sphere and **Outward** keeps the inner one. The rim stays in the original plane. Both spheres must cross that plane. For example, a spherical cap with radius 10 mm and height 4 mm needs an inward thickness below 4 mm.

Open [Polaris](../Examples/collections/products.md#124-polaris-sensor-dome) and change `skin` from 2 to 5 mm. In **Section**, cut through the center. The shell grows toward the sensor and the outside stays flush with the retaining ring. Use **Measure → Diameter → Face** on the spherical walls. The outside remains Ø72 mm and the inside changes from Ø68 to Ø62 mm. **Wall Thickness** follows the radial line through the pick.

### Open a curved elbow

Make a hollow sweep of a circle along a single circular arc that turns less than 180°. Select the curved outside face and choose **Model → Shell**. Under **General Offset**, the curved face appears as **Torus** followed by its face number. Use this opening alone, with no other removed faces. The bend needs two flat ends perpendicular to its centerline.

- Open the outside to leave a sleeve around the bore with a collar at each end. Open the bore to keep the outside curve instead.
- Choose **Inward** to remove material from the original wall. Choose **Outward** to grow a jacket around the retained surfaces. Leave room between the collars and keep the bend radius larger than the tube radius.
- In [Zosma](../Examples/collections/hardware.md#120-zosma-return-coupling), the tube starts with a 16 mm bore and a 32 mm outside diameter. The outer opening leaves a 2 mm wall. Set `jacket` to 5 mm and section at **Z = 0 mm**. The bore stays fixed and the middle of the elbow grows from 20 to 26 mm across.

### Make a sealed cavity

Choose **Model → Shell → General Offset**, enable **Sealed cavity**, then enter **Wall Thickness**. **Inward** preserves the exterior and any through bores. **Outward** treats the chosen solid as the enclosed space and builds around it. Use **Add Independent Wall…** to vary up to 16 planes, cylinders, cones or tori. Use **Section** to inspect the result.

Start with one solid without a sealed pocket. The offset must leave one connected cavity with no collapsed walls. If it fails, try a smaller thickness. For example, in [Delphinus](../Examples/collections/inspection.md#68-delphinus-float-gauge) the center bore stays open while a sealed chamber runs around the guide.

Try a sealed cavity on a copy of [First Plate](../Examples/01%20First%20Plate.maccad). Set **Inward** and **2 mm**, then give the bottom face an independent thickness of `plate_thickness / 8`. Section the part through the middle. The 1 mm floor leaves a 5 mm void below the 2 mm roof. Edit the shell to **Outward** to keep the original 60 × 40 × 8 mm cavity. Increasing `plate_thickness` to 12 mm now makes a 1.5 mm floor.

For MCP, supply `body`, `method: "sealedInward"` or `"sealedOutward"`, `thickness` and an optional `walls` array to `maccad_shell`. Each entry pairs a `face` selector with a numeric or formula-driven `thickness`. Omit openings. Use `maccad_edit_shell` with the shell's `featureID` to preview a change of direction. Omit `walls` to keep overrides or supply `walls: []` to restore uniform thickness.

### Keep a fixed inside fit

Use **General Offset → Direction → Outward** to build a wall around an existing solid. Start with the space you need inside, including clearance for mating parts. Open the top and enter a wall thickness. On a straight prism the floor extends below the original base, while its inner surface stays put. Open both ends to keep the original length.

For example, a 20 × 14 × 8 mm block with both ends open and 2 mm walls becomes a 24 × 18 × 8 mm sleeve with a 20 × 14 mm passage. In [Borealis](../Examples/collections/inspection.md#57-borealis-gauge-carousel), try thicker walls and measure the gap between a gauge and its sleeve. Check nearby bodies for interference whenever you increase an outside dimension.

### Give each wall its own thickness

Open [Lucca Oil Sump](../Examples/290%20Lucca%20Oil%20Sump.maccad) and recall **Port wall**. Under **Model → Parameters**, change `port_wall` from **12 mm** to **16 mm**. The rear wall grows 4 mm toward the two strainers. The 132 × 86 mm footprint stays fixed. Inspect the cavity in Section or recall **Lift out** to move the strainers clear.

To build the casting from a 132 × 86 × 42 mm block:

1. Choose **Shell → General Offset → Inward**, open the top and enter **4 mm** for **Wall Thickness**.
2. Choose **Add Independent Wall…** and select the floor. Enter **6 mm**. Repeat for the left wall at **10 mm** and rear wall at **12 mm**. Use a named length in any field to keep an override parametric.
3. Choose **Preview** and **Apply**. The cavity measures **118 × 70 × 36 mm** before finishing the corners. Remove any override with its minus button to use the default thickness on that face.

Use up to 16 retained planes, cylinders, cones or tori and sharp joins. Measure a curved wall normal to the surface. Inward offsets shrink an outside cylinder and grow the radius of a bore. Keep connected tangent faces at the same thickness if the preview reports a lost offset. The default applies to all remaining walls. **Outward** keeps the cavity fixed instead. Clear the overrides before rounding the outside corners or switching away from General Offset.

Through MCP, use `maccad_shell` with `method` set to `offset` or `outward`. Give `walls` an array of pairs such as `{"face":{"body":"<body>","cap":"start"},"thickness":"foot"}`. A face can also be a selector for a plane, cylinder, cone or torus from `maccad_get_topology`. For `maccad_edit_shell`, query the stock using `beforeFeatureID`. Omit `walls` to preserve the list, replace it as a whole or pass `[]` to clear it. The preview returns the resolved faces and thicknesses.

### Lighten a pin while retaining heavy end caps

On a copy of [Modular Pin Fixture](../Examples/06%20Modular%20Pin%20Fixture.maccad), select **Seed Pin**. Choose **Shell → General Offset → Sealed cavity**, **Inward**, and **2 mm** for the default wall. Choose **Add Independent Wall… → Cylinder** and enter **1 mm**. The outer diameter stays 10 mm. In **Section** through the pin axis, the void measures **8 × 18 mm**. Change the cylinder thickness to `row_pitch / 12` to narrow the cavity to 7 mm while keeping both 2 mm end caps.

### Open several faces with one Shell

Use **General Offset** to turn a solid prism into a tube. Choose one end in **Opening**, then use **Add Opening…** for the other end. During face picking, Shift-click a plane or cylinder to add or remove an extra opening. Use the minus button beside an additional opening to restore that face. MacCad stores the faces together in one editable Shell.

- To form a U-channel from a block, remove the top and both ends. The two side walls and the bottom share the wall thickness.
- Select up to 16 distinct planar, cylindrical or conical faces on one solid. Leave enough material to make one connected shell. If Preview fails, reduce thickness or remove an opening. Changing the target clears the extra faces.
- In [Hydra](../Examples/collections/flow.md#56-hydra-flow-straightener), nine two-ended shells drive 61 tubes. Each seed starts as a solid hexagon. The shared `foil` parameter changes the inside dimensions.

## Develop a rolled cylinder or cone

[![Volta’s copper lines and steel liner from below](../Examples/screenshots/288-copper.webp)](../Examples/288%20Volta%20Nozzle.maccad)

Open [Volta](../Examples/collections/surface.md#288-volta-nozzle) and edit **Expansion liner**. The two stations of **Nozzle axis** are 180 mm apart. The inside diameter tapers from 240 mm to 88 mm, giving a 195.387 mm slant length. **Preview PDF…** shows a dimensioned diagram. Use **Flat DXF…** for full-size arcs and straight edges.

1. Find **Driving expressions**. The sweep follows `skin_sweep`. Cancel and change the parameter from **275°** to **360°**. The [partial blank](../Examples/drawings/288-liner-275.pdf) covers **106.967°** of a ring. The [closed roll](../Examples/drawings/288-liner-360.pdf) uses **140.030°**. The slant length stays fixed.
2. Edit the liner again. Increase **K-factor** from **0.45** to **0.5**. Both arc lengths increase as the neutral layer moves away from the inside wall. The solid keeps its original diameters and thickness.
3. To preview a cylinder, give both ends the same diameter. The blank becomes a rectangle. Cancel to leave the nozzle unchanged.

For a new part, draw a two-station [3D sketch](skeleton-frames.md). Choose **Model → Rolled Sheet…** and select the axis. **From** and **To** mark the centers of the inside rims. The thickness is normal to the sloping wall. Both end cuts are square to the wall, so the outside rims shift axially on a taper.

**Seam start** rotates around the axis from projected +X, or +Y for an X axis. **Sweep** sets how much of the turn to form. A full turn creates a closed solid with a theoretical seam for development. Choose a smaller sweep for an opening. Enter named expressions for the diameters, thickness, K-factor or angles to keep them linked.

The blank follows the original roll. Allow separately for seam preparation, weld shrinkage, trim and any later machining. DXF export uses MacCad’s sketch limits. Extremely shallow tapers can require arcs beyond its 100,000 mm radius limit. [Develop rolled stock through MCP](mcp.md#develop-rolled-stock).

## Fold and unfold sheet metal

Choose **Model → Sheet Metal**. Select **Strip** for a channel or bracket, or [**Edge Flanges** for a tray](#fold-an-instrument-tray). The first straight run follows X, the width runs along Y, and a positive bend turns the strip toward +Z.

1. Set a width of 60 mm, thickness of 1.5 mm, inside radius of 2 mm and K-factor of 0.42.
2. For a channel, enter a 20 mm first run, a 90° bend followed by 50 mm, and a second 90° bend followed by 20 mm. Measure each run between the tangent points where the straight part meets the curved bend. Change the second bend to −90° for a stepped bracket.
3. Select **Flat** to preview the developed blank, then **Folded** to inspect the bends. The example blank is 98.262 × 60 mm. For each bend MacCad adds the absolute angle in radians multiplied by the inside radius plus K times thickness. K locates the neutral axis through the sheet. Use a value calibrated for your stock and tooling.
4. Choose **Export Flat DXF…** from the editor. **Outline Only** puts the blank perimeter on the CUT layer. **Outline and Bend Lines** adds BEND_UP and BEND_DOWN centerlines. The drawing uses millimeters. Keep the bend layers out of the cutting operation.
5. Choose **Apply** to keep the selected form. Use **Edit Feature** to change it later. Form changes can affect references on later features.

You can drive every dimension with a formula. Width, thickness, inside radius and runs take lengths. Bend angles take angle parameters such as `bend_angle` or `-bend_angle`. K-factor takes a unitless number between 0 and 1. Changing K changes the blank and its bend stations while the folded dimensions stay the same.

Try the [Phoenix heat sink](../Examples/collections/cooling.md#47-phoenix-folded-heat-sink). All eight vertical runs share `fin_wall`. To find the bends that use a parameter, inspect its dependencies. Removing a bend also removes the run immediately after it. The remaining rows keep their formulas.

The strip supports up to 16 parallel bends with a common thickness. The DXF describes this feature alone. Holes, cuts and other operations added later in the history are excluded.

### Fold an instrument tray

Open a copy of [Grus](../Examples/collections/products.md#221-grus-instrument-tray) and recall **Vent field**. The vent rings, mounting holes and four perforated walls come from one Sheet Metal feature.

1. Edit the feature or choose **Model → Sheet Metal → Edge Flanges**. Set **Base length** to 128 mm, **Width** to 76 mm, **Thickness** to 1.6 mm, **Inside radius** to 2 mm and **K-factor** to 0.42. Measure the base between bend tangencies.
2. Open **Edges…**. Each selected edge defaults to 90° upward. Set front and back heights to 18 and 26 mm and both sides to 21 mm. Give each edge 1.6 mm of **Relief** at each end. Removing an edge also removes its holes.
3. To recreate the first front hole, click **Hole** on the front row. Enter **Along** 22 mm, **Rise** 9 mm and **Ø** 9 mm. Along starts at the untrimmed base corner. Looking down from above, follow the perimeter counterclockwise from front left, front right, back right and back left respectively. Rise starts at the upper bend tangent. Use **Punches…** for round holes and patterns on the base. The tray supports 64 round openings in total.
4. Open **Blank Layout…**. Click a cyan line to check the edge and its allowance, or a hole for its flat coordinates. Switch to **Flat** and change thickness to 2 mm. The blank grows from **178.394 × 128.394 mm** to **178.922 × 128.922 mm**. Each folded edge contributes its straight height plus π/2 × (inside radius + K × thickness) to the corresponding span.
5. Use **Export Flat DXF… → Outline and Bend Lines…** to separate cuts from bends. **Export Bend CSV…** lists each edge by name with centerline endpoints. **Blank Layout…** offers SVG and punch CSV. The CSV uses the edge name in **Run** and the rise in **Across** for wall holes.

### Angle a partial flange

[![Sonora’s perforated front leg and upright side flanges](../Examples/screenshots/284-sonora.png)](../Examples/collections/products.md#284-sonora-monitor-baffle)

The [Sonora monitor baffle](../Examples/collections/products.md#284-sonora-monitor-baffle) uses a sloping control panel, a rear lip and two side mounts. One sheet carries 60 openings. Blue lines on the [flat blank](../Examples/drawings/284-sonora.svg) bend up and orange lines bend down.

1. Open a copy, recall **Front panel**, then edit **Sonora • Folded baffle → Edges…**. The angles measure the turn from flat. Enter 1° through 179° for an upward fold or give the angle a minus sign to turn down.
2. On **Front**, check **Start relief** 7 mm and **End relief** 29 mm. These trim the 180 mm edge to a 144 mm flange. Clear the end override to match the start. Along coordinates still start at the untrimmed corner and run counterclockwise.
3. Keep the front **Angle** expression `-fold`. Choose **Done**, close the feature editor and change `fold` from **55° to 80°** in **Model → Parameters…**. Reopen the feature. The front bend now turns **−80°**. Leave `panel_height` at 24 mm. Height and hole **Rise** are distances along the straight leg from its bend tangent. The holes stay perpendicular to the panel.
4. Choose **Flat**. The front bend uses a 3 mm radius and a K-factor of 0.40 on 1.6 mm stock. The extra 25° adds **1.588 mm** of allowance. Overall width changes from **152.794 to 154.383 mm** and length stays **236.394 mm**. Clear an override to follow the sheet radius or K-factor again.
5. In **Blank Layout…** select each bend to review its direction, relief and allowance. Return to **Folded** and choose **Apply**. If two return walls touch or cross, shorten a leg, reduce its angle or trim the affected end.

**Link several walls.** On a fresh copy, change `panel_height` to 26 mm. The front and both side legs grow together. The rear lip remains 20 mm. In **Edges…**, enable the front **End relief** override and type `panel_height / 2`. The relief becomes 13 mm. You can also enter formulas in Start relief, Radius and K-factor. Hole coordinates on the walls take numeric values.

The wall check covers the final folded shape. Check tooling clearance and the bending sequence separately. [Automate this exercise through MCP](mcp.md#automate-edge-flanges).

### Unfold selected bends

Open a single flange to inspect the holes that cross your work surface. For the [Sonora baffle](../Examples/collections/products.md#284-sonora-monitor-baffle), start with the original 55° control panel.

1. Edit **Sonora • Folded baffle**. With **Form** set to **Folded**, choose **Unfold… → Front**. The base stays put. The front panel and its eight holes lie flat while the two side walls and rear lip stay formed. The front edge now extends 27.494 mm beyond the base.
2. Choose a second edge from the same menu to open it too. On strips, choose individual numbered bends. The first run stays fixed. The following runs and their punches move by the developed bend allowance and turn with the remaining bends.
3. Select **Flat** to inspect the entire blank. Select **Staged** to return to the open bends. **Apply** stores the current form in the part. To close every bend, choose **Refold All** and **Apply**.
4. Compare the **Blank Layout…** and exported DXF from both forms. Both use the fully developed design with every bend centerline. The partial state is useful for inspecting geometry and planning a sequence. It does not predict press-brake motion, tool clearance or springback.

### Cut a window across a bend

Open a fresh copy of [Sonora](../Examples/collections/products.md#284-sonora-monitor-baffle). Make a cable opening that reaches from the base through the back bend and onto the rear lip.

1. Edit the sheet and open **Edges…**. Under **Back**, choose **Bend Window**. Enter **Along** 57, **Width** 18, **Base** 9 and **Rise** 9 mm. Along measures to the center of the opening from the rear right corner. Width runs parallel to the edge.
2. Choose **Done**. Inspect the formed opening. Base and Rise each start at a tangent and extend onto a straight face. The cut follows the full curved section between them.
3. Choose **Unfold… → Back**. In **Blank Layout…**, select **Back window 1**. Its developed rectangle measures **18 × 23.300 mm**. The extra 5.300 mm comes from the 65° bend allowance. Change the angle to see the blank adapt.
4. **Refold All** restores the curved cut. Export **Punch CSV…** to find the `bendWindow` row. Its flat X and Y locate the rectangle center. Along measures to the window center on the edge, Across is the negative base depth, and Length and Width give the developed spans parallel and perpendicular to the edge.

Windows are rectangular with square corners on edge flanges. Keep both ends inside the reliefs, both straight reaches short of the free edges and at least 0.01 mm between openings. Check the material and tooling requirements separately. The model describes nominal geometry and does not simulate local distortion.

### Nest blanks on stock

Make seven [Grus instrument trays](../Examples/collections/products.md#221-grus-instrument-tray) from one 600 × 350 mm sheet. Start with the original 1.6 mm model.

1. Edit **Grus • Folded chassis** and choose **Nest Blanks…** below **Blank Layout…**. The preview develops the current sheet feature even while the model stays folded. Later machining features are excluded.
2. Set **Width** to 600, **Height** to 350, **Margin** to 10 and **Gap** to 4. All dimensions here use millimeters. Margin can be zero. Leave at least 0.01 mm between blanks.
3. Leave **Copies** empty to fill one sheet with up to 64 blanks. Six fit in the original direction. Keep rotation off for directional stock. If grain permits, enable **Allow 90° turns**. Four amber blanks turn counterclockwise above three cyan blanks. Net area rises from **51.7%** to **60.3%**. This measures the material left after holes and reliefs as a fraction of the whole sheet.
4. Choose **Export Nested DXF…** for full-scale outlines on CUT. Enable **Include bend lines** to add BEND_UP and BEND_DOWN layers where applicable. For Grus, expect 399 circles on CUT and 28 lines on BEND_UP. The stock border and dashed margin stay in the preview.

For a fixed batch, enter **1–64** copies. If the requested batch cannot fit, the preview reports the shortfall and disables export. MacCad compares rows and columns of one repeated blank using its full rectangular bounds. It leaves space around recessed corners, so tighter layouts may be possible. Set kerf compensation and toolpaths in your CAM software. Previewing and exporting leave the model unchanged.

### Fold an open hem

Enter **180°** or **−180°** in a sheet metal bend row. The next leg returns parallel to the previous leg. Its clear gap is twice the inside radius. Set the return length in **Next run** and select the bend in **Blank Layout…** to read its gap. Keep enough room between legs and any other bends. This models an open semicircular return. A flattened, zero-gap hem is outside its scope.

With **Outside** dimensions, measure to the outermost point of the bend. Each adjoining leg includes one outside radius. At 180° the bend allowance is π × (inside radius + K × thickness). When the allowance exceeds twice the outside radius, the deduction is negative. The flat length includes the extra material. Use measured allowances when available for your stock and tooling.

[Maia](../Examples/collections/fixtures.md#126-maia-cassette-rack) alternates two positive returns with one negative return. Change `return_radius` to **6 mm** and switch to **Front**. The three gaps widen to 12 mm.

### Roll a sheet edge into a curl

Enter a turn greater than **180°** and up to **359°** in **Sheet Metal**. Use a negative angle to curl downward. Set the inside radius and leave a short straight **Next run** at the end of the arc. The preview checks whether the two adjoining straight legs touch, including their thickness. If they meet, shorten a leg, increase the radius or reduce the turn. Check the folded solid for interference with other bends and parts.

In **Blank Layout…**, select the bend. **Open arc** is 360° minus the magnitude of the turn. This angle measures between the two tangent radii. A straight tail extends into that opening. **Inside Ø** is twice the inside radius. For **Outside** dimensions, each leg includes one outside radius, measured to the farthest point of the bend along that leg’s tangent.

Open the [Calypso hinge](../Examples/collections/mechanisms.md#130-calypso-hinge) and section it at **Y = 54 mm**. Change `wrap_angle` from 240° to 300°. The leaf wraps farther around the spindle. Its inside diameter stays at 28 mm and its opening changes from 120° to 60°. With a 15 mm neutral radius the extra 60° adds 15.708 mm to the blank.

### Dimension outside legs

Under **Measure runs**, choose **Tangent** for lengths of straight stock or **Outside** for lengths measured to the virtual sharp corners of the outside faces. Switching the setting keeps each number or formula and changes its meaning. Preview the result before applying.

For an outside leg, MacCad subtracts the outside setback at every adjoining bend. The first and last legs each meet one bend. An interior leg meets two. A positive or negative 90° bend consumes the inside radius plus the sheet thickness at each end it touches. For a 180° return or a curl, use the outside radius. At other angles, use the [setback calculation](#use-a-bend-deduction). Each straight segment must retain at least 0.01 mm and enough room for its punches.

Choose a [punch reference](#dimension-a-punch-from-an-edge) separately from the leg dimensions. Older designs can still use formulas with the default reference. In the [Lupus wrap](../Examples/collections/cooling.md#103-lupus-dual-choke), the top holes use `49 mm - tool_radius` to stay 51 mm from the rear outside face on 2 mm stock.

### Set individual bend radii

**Inside radius** sets the default for the sheet. Leave a bend’s **Radius** field empty to follow that value. Enter a length or parameter on any row to override it. Clear the field to restore the default. An explicit value stays independent even when it equals the current default.

The **Bend Table…** and exported CSV show the effective inside radius of each bend. In **Blank Layout…**, select a bend to see its radius and allowance. Changing a radius moves its tangencies and the runs that follow. In Tangent mode, adjust straight lengths as needed to keep mounting locations fixed. Outside mode adjusts the straight lengths for you.

In the [Deneb saddle](../Examples/collections/fixtures.md#55-deneb-twin-pipe-saddle), the legs each measure `29 mm - shoulder` and the top measures `106 mm - 2 * shoulder`. Tightening the two shoulder bends lengthens those three runs. The folded envelope remains 160 × 72 × 36 mm.

### Set a K-factor per bend

**K-factor** sets the default neutral axis position as a fraction of the thickness from the inside surface. Enter a unitless number from 0 to 1 or a parameter under **Value** with **Use** set to **K** to override it for one bend. Clearing the field restores the default. A specified value stays independent even if it currently equals the default.

The bend allowance equals the absolute angle in radians times (inside radius + K × thickness). A change moves the bend center by half the allowance change and later stations by the full change. The folded shape stays fixed. Inspect the effective K values in **Bend Table…**, **Blank Layout…** or the CSV.

Try [Electra](../Examples/collections/fixtures.md#73-electra-relay-bracket). Its two shoulder bends share `neutral`, while both mounting bends use the sheet default. Change `neutral` from 0.30 to 0.50 and measure the developed length before and after.

### Enter measured bend allowances

If you have a test coupon, subtract the lengths of both straight runs between their tangencies and the sheet ends from the original blank length. The remainder is the **bend allowance**, the developed length taken up by the bend.

1. Open **Sheet Metal**. On the bend row, choose **BA** under **Use** and enter that length or a length parameter under **Value**. Leave the value blank to follow the sheet K-factor.
2. Inspect **Bend Table…**. The allowance stays fixed as the sheet K-factor changes. The row shows the equivalent K-factor calculated from the actual bend angle, inside radius and thickness. Keep the allowance between the inner and outer arc lengths so this value falls between 0 and 1.
3. Use **Blank Layout…** to check the bend centers and punches downstream. The folded geometry stays fixed when only the allowance changes.

In the [Alhena control pod](../Examples/collections/products.md#92-alhena-control-pod), bends 2 and 3 use `die_allowance`. Change it from 5.5 mm to 6.5 mm. The two shoulders add 2 mm to the developed sheet. The last mounting holes move 2 mm along the blank while the display and knobs stay put on the folded part.

### Use a bend deduction

If the shop measures outside legs, add the two outside dimensions of a bent coupon and subtract its original flat length. The result is the bend deduction. For turns below 180°, take both dimensions to the imaginary sharp corner where the outside faces would meet. For hems and curls measure to the nose along each leg.

1. In **Sheet Metal**, keep the straight runs measured between tangencies. Choose **BD** under **Use** for the relevant bend and enter a length or parameter under **Value**.
2. Open **Bend Table…**. Below 180°, **Setback** measures from one outside tangency to the sharp corner. It equals the outside radius times the tangent of half the absolute bend angle. For hems and curls the setback equals the outside radius and the deduction can be negative. The allowance equals twice that setback minus the deduction.
3. Check that the equivalent K-factor lies between 0 and 1. MacCad rejects deductions that put the neutral axis outside the sheet. Clear the value to restore the sheet default.

On [Fomalhaut](../Examples/collections/cooling.md#102-fomalhaut-fan-deck) the 3 mm inside radius and 2 mm sheet give a 5 mm outside setback at each 90° bend. Raising the deduction from 3.5 to 4.5 mm reduces the allowance from 6.5 to 5.5 mm on all four bends. The blank shortens by 4 mm.

### Punch holes in a folded sheet

Use **Punches… → Add Punch** in Sheet Metal for round holes that belong on the developed blank. Run 1 is the first straight segment. Each bend starts the next run at its outgoing tangent. For a 20 mm first run and 60 mm width, enter run 1, **Along** 10 mm, **Across** 30 mm and **Diameter** 6 mm to center a hole on that first panel.

- By default **Along** measures from the start of the selected straight run. **Across** measures from the Y = 0 edge. Diameter and both positions accept named length formulas.
- A punch cuts through its own wall only. It follows that wall as you edit bend angles. When unfolded, its center moves by the lengths and allowances of all preceding runs and bends.
- Place up to 64 punches. The minimum diameter is 0.02 mm. Keep 0.01 mm or more between hole edges and clear of sheet edges and bend tangencies. These are model limits. Check actual clearances against your tooling.
- Move or remove the punches on a run before removing its preceding bend. To remove a single hole, click the minus beside its row. Click **Done**, preview the result and apply the feature.

Both DXF options include these circles on CUT. Holes made by later operations stay outside the blank. Try the [Cygnus Vent Bridge](../Examples/collections/panels.md#48-cygnus-vent-bridge) to drive 35 holes from a single diameter.

### Dimension a punch from an edge

In **Sheet Metal → Punches…**, open **From** on the punch row. Changing a reference keeps the entered values and formulas, so preview the new locations.

- For **Along**, choose the start or end tangent of that run, or the corresponding outside corner. At a free end the outside corner coincides with the sheet edge.
- For **Across**, choose the near edge (Y = 0) or far edge (Y = sheet width).
- Ring centers use the same references as their first opening. Grid pitches and rotation signs keep their directions on the blank. Use negative row pitch to step away from the far edge.

On the [Castor deck](../Examples/collections/clocks.md#105-castor-twin-dial), one shaft hole is 68 mm from the outside start corner and 50 mm from the far edge. With a 5 mm radius and 2 mm stock, its distance from the starting tangent is 61 mm. A 15 mm radius changes that distance to 51 mm. The corner dimension stays at 68 mm. **Punch CSV…** gives the resolved tangent and blank coordinates.

### Export punch coordinates

Open **Sheet Metal → Blank Layout… → Punch CSV…**. The file lists each physical opening in **Inspect** order, including all grid and ring copies. It describes the sheet feature before any downstream cuts. Coordinates and dimensions use millimeters, including in inch documents.

- **FlatX** and **FlatY** start at the lower-left corner of the blank. **Along** starts at the incoming tangent of the numbered run. **Across** starts at the sheet edge.
- **Length** and **Width** are overall dimensions before rotation. **Radius** is the end, corner or hole radius. **CenterDistance** measures the span between end centers for slots and keyholes.
- A **keyhole** row locates the head center. **Length** spans the entire opening, **Width** is the neck width and **Radius** is the head radius. **Axis** points toward the narrow end.
- **Turn** is the signed rotation from the chosen starting orientation. **Axis** measures the length direction from flat +X. A slot across the sheet starts at 90°. A 10° turn therefore gives a 100° axis. Both angle fields are empty for circles.
- **PunchID** identifies the opening across parameter changes. Use it to compare exports after an edit.

Compare the [Alcor schedule](../Examples/drawings/alcor-punches.csv) to the [Dorado schedule](../Examples/drawings/dorado-punches.csv) for examples of alternating grid angles and rotating rings.

### Turn a slot or window

In **Sheet Metal → Punches…**, set **Turn (°)** to a signed angle between −360° and 360° or enter an angle parameter. The opening turns about its center, starting from the selected slot direction or the window's length along the run. Positive angles turn from Along toward Across on the blank. Round holes have no direction.

Grid copies keep the same angle. For a ring, use **Rotate copies** to add the angular step to the starting angle. Inspect a copy in **Blank Layout** to see its total turn. The same cutting outline appears in the folded part, blank, DXF and SVG.

In [Alcor](../Examples/collections/panels.md#79-alcor-vent-panel), five rows of windows alternate between `vent_angle` and `-vent_angle`. Set the parameter to 60°. The side slots turn 30° from their starting **Slot across** direction because they use `vent_angle / 2`.

### Repeat a punch in a grid

Open **Sheet Metal → Punches…** and add a hole, slot or rounded window. Position the first opening. Click **Repeat…** in that row and choose **Grid**. For an existing pattern the button shows its column and row counts.

1. Increase **Columns along run** for copies along the tangent. Set the first pitch field to the center spacing. Increase **Rows across** for copies across the width. Use the second pitch field for that spacing. Both accept signed length parameters.
2. The counts include the first opening. Use one row or one column for a line. Keep all openings on the same straight run. The total shown beside **Add Punch** includes copies, up to 64 across the whole sheet.
3. Click **Done** and check the individual openings in **Blank Layout**. Adjust the source row to change every copy. **Single** keeps just the first opening. The minus button removes the entire row and its copies.

Negative **Along pitch** steps back toward the start of the run. Negative **Across pitch** steps toward Y = 0. Use both to start at the far corner. Changing a sign keeps position 1 fixed and preserves row and column numbers, including any skipped positions. In the [Crux panel](../Examples/collections/products.md#97-crux-signal-panel), the four corner grids use the same length parameter with different signs.

**Row offset** shifts rows 2, 4, 6 and so on along the run. A positive distance moves those rows forward, and a negative one moves them back. Leave it blank to align the columns. For a staggered grille like the [Lyra amplifier](../Examples/collections/products.md#62-lyra-amplifier), use 18 mm between columns and a 9 mm offset. If a parameter drives the column pitch, use half that parameter as the offset to keep the vents centered between neighbors.

Try the [Pavo patch bay](../Examples/collections/products.md#58-pavo-patch-bay). The two vent grids share a pitch parameter. Changing it moves the slots on both flanges while the top sockets stay aligned.

### Turn a punch grid

Under **Punches…**, open the pattern and set **Grid angle** between −360° and 360°. The first opening stays put. The column and row directions rotate together in the flat sheet. Positive angles turn from the run toward increasing Y. **Row offset** still shifts alternate rows parallel to the columns. Check edge clearance in **Blank Layout**.

The **Turn** field on a slot or window rotates that opening and its copies around their own centers. Leave it at zero to keep the cuts parallel to the sheet axes, as in [Lepus](../Examples/collections/panels.md#98-lepus-matrix-vent). To turn the cuts with the grid, use the same angle parameter for both fields.

### Skip punch positions

Leave material for a fastener, a dial or another cut without splitting a grid or ring into separate patterns.

1. Edit the sheet and open **Punches…**. Click the pattern on the punch row, then **Skip Positions…**.
2. Select the numbers to leave solid. Count along each grid row first, or follow the sweep around a ring. Position 1 defines the pattern and stays active. Crossed-out numbers are skipped.
3. Choose **Done** and inspect the openings in **Blank Layout**. Click a skipped number again to restore it, or choose **Restore All** for that pattern.

A pattern can have 64 positions and the sheet can have 64 active openings. Skipped positions keep their spacing. The folded part, flat blank, punch CSV, SVG and DXF include only active openings. Changing grid width in the editor preserves skipped cells that still exist. Switching between Grid and Ring clears the selection.

On [Cursa](../Examples/collections/products.md#82-cursa-control-grille), the 8 × 8 grid leaves a square of 16 uncut positions for the dial and its ring. Restore the four skipped positions in **Ring 12** to see all twelve slots.

### Repeat a punch in a ring

1. In **Sheet Metal → Punches…**, add one round hole, slot or rounded window. Set the first opening’s **Along** and **Across** positions.
2. Choose **Repeat… → Ring**. Set **Center along** from the start of the same run and **Center across** from the sheet edge. Both accept formulas. The first opening defines the starting angle and distance from that center.
3. Set **Positions** to the total, including the first. **Sweep (°)** accepts a number or angle parameter. A full turn (360° or −360°) closes the ring without duplicating the first opening. Shorter arcs include both ends. Positive angles turn from Along toward Across in the flat blank. Negative angles turn clockwise. Slots and windows stay parallel by default. Select **Rotate copies** to turn each opening with the ring. Check all copies in **Blank Layout**. Use **Single** to keep only the original punch.

The [Selene fan guard](../Examples/collections/panels.md#67-selene-fan-guard) has four rings around (72, 72) mm on run 3. The outer ring starts 127 mm along the run and 72 mm across, giving a 55 mm radius. Its 24 openings are 15° apart. All rings and grids together can use up to 64 openings.

### Rotate slots and windows around a ring

In **Punches… → Repeat… → Ring**, select **Rotate copies**. The starting opening keeps its orientation. Each copy turns by its angle around the specified center. This also works on partial and clockwise arcs. At the rightmost point of a ring, choose **Slot along** for radial slots or **Slot across** for tangential slots. Inspect a copy in **Blank Layout** to read the signed rotation. Both SVG and DXF include the rotated outlines.

The [Dorado screen](../Examples/collections/panels.md#78-dorado-rotor-screen) has 16 radial slots and 20 tangential windows. The slot centers are on a 31 mm radius. Increase `vent_span` to 30 mm to extend each slot by 9 mm at both ends. Check the spacing near the shaft where the slots come closest.

### Space punches along an arc

In [Lacerta](../Examples/collections/products.md#69-lacerta-monitor-console), each dial has 19 holes around a 33 mm radius. A −270° sweep gives 18 clockwise steps of 15°. Change `dial_arc` to −180° to get 10° steps. The first hole stays fixed. Set a smaller diameter or use fewer copies if adjacent holes overlap.

### Punch slots in a folded sheet

Choose **Punches… → Add Punch**. Set **Shape** to **Slot along** for a slot parallel to the straight run or **Slot across** for one parallel to the bend lines. **Along** and **Across** locate the midpoint of the entire opening. **Diameter** is the width and **Span / Length** is the distance between the semicircular ends’ centers. Both accept length parameters. To make an 8 × 48 mm opening, enter 8 and 40 mm.

- Keep center distance at least 0.02 mm. Both rounded ends and the straight sides must clear every edge, bend and neighboring punch by at least 0.01 mm.
- **Add Punch** tries to continue the previous slot with its current dimensions. Switch a row to **Round** to remove its slot length.
- The [Lynx tray](../Examples/collections/products.md#52-lynx-instrument-tray) uses both directions. Its DXF contains two straight lines and two semicircular arcs per slot on CUT. The SVG represents the same outline with a rounded rectangle.

### Punch a keyhole

Give a folded bracket a quick-release mount like the [Gacrux rail](../Examples/collections/fixtures.md#173-gacrux-mounting-rail). A sheet punch follows its wall as you bend the part and appears in the flat exports. For a machined panel, use a [sketched keyhole](sketching.md#sketch-a-keyhole-slot).

1. In **Sheet Metal → Punches… → Add Punch**, choose **Keyhole** under **Shape**. Use **Run**, **Along** and **Across** to place the center of the large round entry.
2. Enter **13 mm** for **Diameter**, **14 mm** for **Span / Length** and **6 mm** for **Width**. These size the head opening, the distance between centers and the narrow neck. The overall length is 6.5 + 14 + 3 = **23.5 mm**.
3. Leave **Turn (°)** at **0°** to point along the run or enter **90°** to point across the sheet. A [grid](#repeat-a-punch-in-a-grid) keeps the necks parallel. On a ring, choose **Rotate copies** to turn each neck with its position.
4. Choose **Done** and inspect the outline in **Blank Layout…**. Compare **Folded** and **Flat**, then choose **Apply**. Use [Punch CSV](#export-punch-coordinates) to check the dimensions or [MCP](mcp.md#punch-a-keyhole) to repeat the operation.

Keep the neck at least 0.02 mm wide and at least 0.02 mm narrower than the head. The center distance must exceed the head radius by at least 0.01 mm. Leave 0.01 mm or more between the whole cut and any edge, bend tangent or neighboring cut.

### Punch rounded windows

Choose **Punches… → Add Punch** and set **Shape** to **Window**. Pick a straight run and locate the center with **Along** and **Across**. For a 52 × 42 mm opening with 5 mm corner radii, enter **10** for **Diameter**, **52** for **Span / Length** and **42** for **Width** in a millimeter document.

- Length follows the straight run and width follows the bend lines. Both include the corners. Each dimension must exceed the corner diameter by at least 0.02 mm. Use a corner diameter of at least 0.02 mm for rounded corners or exactly zero for square corners.
- Maintain at least 0.01 mm of material to nearby cuts, edges and bend tangencies. MacCad accounts for the actual rounded corners.
- **Blank Layout…** shows the developed opening and its radius. The flat DXF writes four lines and four quarter arcs per window on CUT. A full sheet can export up to 532 curves. The sketch importer still accepts at most 180 curves per sketch.

Use the [Rigel shield](../Examples/collections/panels.md#54-rigel-inverter-shield) to try a shared length on three windows.

### Punch hexagonal openings

In **Sheet Metal → Punches…**, choose **Hexagon**. Enter the distance across opposite flats in **Diameter**. With **Turn** at zero a corner points along the run. Enter 30° for a flat facing along the run. MacCad checks the six sides against adjacent openings, edges and bend tangencies after rotating each punch.

For a honeycomb grille, set the column pitch to 18 mm, the row pitch to 15.588457 mm and **Row Offset** to 9 mm. Use 16 mm across flats with a 30° turn to leave 2 mm of material between the nearest openings. Compare the [Scorpius fan guard](../Examples/collections/panels.md#113-scorpius-fan-guard) with the developed pattern in **Blank Layout…**.

Each DXF hexagon uses six straight cuts. Punch CSV lists length across opposite corners, width across flats, zero corner radius and the signed rotation.

### Punch square corners

In **Sheet Metal → Punches…**, set **Shape** to **Window** and enter **0** in **Diameter**. Set the overall **Span / Length** and **Width**. The four straight sides can rotate and repeat like a rounded window. Keep 0.01 mm clear at every corner, including near a bend. Round holes and slots still need a positive diameter.

The flat DXF uses four lines per sharp window. The [Lyric controller](../Examples/collections/products.md#112-lyric-pad-controller) uses one diameter parameter for all 48 openings. Change it to 8 mm to add four R4 arcs per opening while keeping each opening 15 × 15 mm.

### Cut edge notches

Open **Sheet Metal → Punches…**, add a punch and choose **Edge notch**. Under **From**, select **Near** (Y = 0) or **Far** (Y = sheet width). **Along** locates the center of the mouth. **Span / Length** sets the opening along that edge. **Width** sets how far it cuts into the sheet.

Set **Diameter** to 0 for square corners, or enter a corner diameter for two tangent arcs. For a U-slot, set the diameter equal to the notch length. For example, a 12 mm opening with diameter 6 mm has two R3 corners and a 6 mm flat bottom. Diameter 12 mm replaces the flat with a single R6 semicircle. Leave at least 0.01 mm of straight side before each arc and at least 0.02 mm of bottom between separate arcs.

Use **Repeat…** to create one row along the edge. Set a column count and signed pitch, leave the grid angle at zero and skip positions as needed. Keep the corners 0.01 mm from bend tangencies, adjacent cuts and the opposite edge. Length and depth each need at least 0.02 mm.

Choose **V-notch** for a triangular cut. Set the mouth length along the edge and the depth perpendicular to it. For a 90° included angle, make the depth half the mouth length. In **Blank Layout…**, select a V-notch to read its angle. Clearance to nearby punches is measured from the sloping sides and tip.

On [Regulus](../Examples/collections/mechanisms.md#119-regulus-timing-rack), the two rows of V-notches are staggered by half a pitch. Change `notch_depth` to 16 mm. Select one of the 14 mm mouths to see the angle narrow to about 47.26°. Both flat exports trace the two sides of each V as part of the outside cut.

On [Aurora](../Examples/collections/fixtures.md#117-aurora-cable-comb), the 12 mm mouths straddle the cable jackets. In **Blank Layout…**, select a notch and trace the straight sides and the bottom. Rounded notches retain circular arcs in both flat exports. The SVG and DXF outline follows those same sides. Punch CSV gives the center of the mouth on the edge and records the depth under Width.

### Notch the free ends of a sheet

Under **Sheet Metal → Punches…**, choose **End notch** or **End V-notch**. Pick the first run and **Start** or the last run and **End**. Set **Across** to the center of the opening, measured from the near or far side.

**Length** spans the free edge. **Width** sets the depth toward the bend. For a U-slot, match **Diameter** to the length. Use one column and increase **Rows across** to repeat the cut. Keep the grid angle and row offset at zero. Leave at least 0.01 mm between the deepest point and the bend.

On [Merope](../Examples/collections/hardware.md#123-merope-roller-cradle), open **Blank Layout…** to see six semicircular slots on each end. Change `notch_depth` from 15 to 24 mm. The axles follow the bottoms of the slots, and the developed length stays the same.

### Clip a sheet corner

Choose **Corner clip** in **Sheet Metal → Punches…**. Select **Start** on the first run or **End** on the last, then choose **Near** or **Far**. Set **Length** across the sheet and **Width** along the straight run. Equal setbacks give a 45° clip. Use one punch for each corner and a shared length parameter to edit them together.

The diagonal replaces the corner in the flat perimeter. Leave 0.01 mm to the bend tangent, neighboring cuts and opposite edge. The clearance check follows the slope, so a hole beside it can fit inside the bounding rectangle of the clip. [Merope](../Examples/collections/hardware.md#trim-the-corners-on-merope) combines four clips with twelve rounded slots.

### Inspect the blank layout

Open **Blank Layout…** from the Sheet Metal editor to inspect the current inputs while the model stays folded. White outlines represent cuts. A shaded band shows where each bend uses material. Cyan lines with up arrows mark positive bends. Orange lines with down arrows mark negative bends.

Click a hole, slot, window or bend line, or choose its number in **Inspect**. Slots show width and overall length. Punch coordinates start at the lower-left corner of the blank. Bend positions use the same X origin. Click empty space to return to the stock summary.

Choose **Export SVG…** for a full-scale vector file. **Cuts Only…** includes the perimeter with [notches](#cut-edge-notches) and [clipped corners](#clip-a-sheet-corner), plus round holes, slots, [keyholes](#punch-a-keyhole), windows and [hexagonal punches](#punch-hexagonal-openings). **Cuts and Bend Lines…** adds separate BEND_UP and BEND_DOWN groups. Keep these groups out of the cutting operation. The files use millimeters in every display unit. Try [Cygnus](../Examples/collections/panels.md#48-cygnus-vent-bridge) and select punch 22.

### Read a bend table

Edit a Sheet Metal feature and open **Bend Table…** beneath the form selector. The table follows the current inputs and uses document units. Read rows from the start of the first straight run, the same edge as X = 0 in the flat DXF.

- **Start** and **End** locate the two tangent lines of a bend on the blank. Their difference is the bend allowance.
- **Center** is halfway between the tangent lines. It matches the DXF bend line. A positive angle corresponds to BEND_UP and a negative angle to BEND_DOWN.
- Subtract one row’s end from the next row’s start to recover the intervening straight run.

Choose **Export Bend CSV…** for a row per bend with distances in millimeters, signed angles in degrees, material thickness, inside radius, K-factor, blank dimensions, outside setback and deduction. Rows describe positions along the strip. Plan the order of press operations separately for your tooling.

## Join several bodies with one profile

1. Select a finished sketch and choose **Extrude** or **Revolve**. Set the result to **Join** and **Join Scope** to **Connected Bodies**. Use **Fixed Depth** for Extrude. For Revolve, choose the axis and signed angle.
2. Choose the **Primary Body** first. Add up to 63 other bodies by name or with **Pick Join Bodies**. The primary keeps its name and appearance. To keep a different body, choose **Make Primary** on its row.
3. Choose **Preview** to see the surviving body, the absorbed bodies, and the volume added beyond the union of the original stock. Stock can connect through the sweep or through another selected body. Add bodies that only meet at a face manually.
4. Choose **Apply** to merge the stock in one Undo step. A disconnected result or a sweep that adds no material keeps the previous preview available. When an edit changes which body survives, review any downstream references MacCad flags for repair.

**Capture Intersecting Targets** proposes the stock that overlaps the sweep. It keeps your primary at the head of the list when that body overlaps.

## Cut several bodies with one sketch

1. Select a finished sketch and choose **Model → Cut**, or choose **Cut** as the result of **Extrude** or **Revolve**. Set **Cut Scope** to **Multiple Bodies**.
2. Add two to 64 targets by name, or use the viewport picker and click the bodies to include or remove. The list includes available hidden bodies. Escape restores the selections you had when you opened the viewport picker.
3. For Extrude, choose **Fixed Depth** or **Through All** and set the direction. For Revolve, choose the rotation axis and signed angle. Both support rectangular and circular patterns. Preview lists the removed volume and any pattern positions that missed each target. Every target must lose material and yield one valid solid. If a target fails, replace or remove its row and preview again.
4. Choose **Apply** to update all selected bodies in one Undo step. **Edit Feature** reopens the saved list at that feature's position in the history.

Use **Single Body** for **To Face**.

### Capture intersecting targets

Set the sketch, extent or angle, and pattern for the cut. Choose **Capture Intersecting Targets** in the inspector or the **Model** menu. MacCad checks native common volume against the bodies available before the cut, including hidden ones. A touching face or edge contributes zero volume.

Capture fills the editable scope with eligible bodies. Choose **Preview** to verify the actual cuts, then **Apply**. If no bodies qualify, the check fails, or you cancel it, you can continue with the previous selections.

## Extrude or cut to a face

1. Choose **To Face** in Extrude's **Extent** or Cut's **Depth**. Set the sweep direction to **Normal** or **Reverse**.
2. Choose **Pick End Face** and click a planar face. Use **Fit End Face Bodies** to frame the bodies available for picking. The picker temporarily shows the target stock if it was hidden. Use **Choose End Face** to select a face by body, including other hidden bodies.
3. Turn on **Require Face Coverage** when the selected face must cover the entire projected profile. MacCad checks the face's edges and openings for the seed and every pattern copy. With the option off, the sweep can extend across the full support plane.
4. Set **End Offset** to stop short of the face with a positive value or extend past it with a negative value. The offset is perpendicular to the face and can use a named length parameter. Face coverage is checked at the selected face. For a pocket, choose the far face of the stock and enter the floor thickness as a positive offset.
5. Preview and apply the feature. Rectangular and circular copies follow the same end plane when the supporting face moves. If a copy cannot reach that plane or fails the coverage check, MacCad identifies its column and row or circular instance and keeps the last valid preview.

When replacing an end face from the viewport, the picker shows the input bodies. Escape returns to the ready preview. If the replacement plane cannot terminate the sweep, the previous result stays visible with Apply disabled until the current inputs are valid.

## Start an extrusion or cut on an offset plane

1. In **Extrude** or **Cut**, set **Start** to **Offset Plane**. Enter a signed **Start Offset** or a named parameter. Positive values follow the sketch normal. The amber outline shows the shifted start.
2. Choose **Direction** and set the extent. A fixed **Symmetric** extrusion centers its total depth on the shifted plane. **To Face** measures travel from that plane. A one-direction **Through All** cut starts there and continues through the target on the selected side.
3. **Preview** and **Apply**. Edit the extrusion to move its start while keeping the sketch available to other features.

### Combine overlapping tools with Cell Partition

Select **Boolean** and choose **Union**, **Cut** or **Intersect**. **Use Cell Partition** splits all operands where they meet and combines the selected regions into one solid. **Cut** removes every region covered by a tool, even where several tools overlap. **Union** keeps all regions and **Intersect** keeps only material shared by every body. The setting stays with the feature when you reopen it.

Try two pocket cutters on [First Plate](../Examples/01%20First%20Plate.maccad). Draw two **10 × 12 mm** rectangles in separate XY sketches, centered at **(30, 20)** and **(36, 20)**. Extrude each by **4 mm** as a new body. Choose **Boolean → Cut** with the plate as target, both cutters as tools, **Keep Tools** and **Use Cell Partition**. Hide the cutters after applying. One **16 × 12 mm** pocket removes **768 mm³**.

Automatic mode retries a kernel failure with cell selection. It leaves gaps and zero-thickness contacts for you to resolve. For a missed single tool, inspect the reported separation and extend the tool past that distance. A cut that removes the target completely or leaves separate solids still fails. Through MCP, add `"partition": true` to `maccad_boolean` for the same explicit method.

### Avoid a zero-thickness point between pockets

Two open cuts can meet at a single corner and leave a pinched solid. MacCad checks for this contact before applying the Boolean. Leave a gap, or extend the pockets until they share a real volume.

Try two **8 × 8 mm** squares on XY in a copy of [First Plate](../Examples/01%20First%20Plate.maccad). Center the first at (6, 6) and cut upward **4 mm**. Center the other at (14, 14) and cut **4 mm** starting at **+4 mm**. Their corners meet at (10, 10, 4) and the second cut fails. Set its **Start Offset** to **+4.2 mm** and depth to **3.8 mm**. The pockets now have **0.2 mm** of clearance in Z.

## Extrude or cut in two directions

1. Set the extent to **Fixed Depth** and the **Direction** to **Two Sides**. Enter **Forward Depth** along the sketch normal and **Reverse Depth** in the opposite direction. Both accept named parameters.
2. Use **Sketch Plane** to measure both depths from the profile or **Offset Plane** to shift their common start. With **Show Inputs** on, the amber outlines mark the seed sweep ends.
3. Choose **Preview** and **Apply**. Use **Edit Feature** to change either depth while keeping the other value and its cap references.

While editing, you can try **To Face**, or **Through All** for a Cut, and return to **Fixed Depth**. MacCad restores **Two Sides** and both of its depth inputs unless you chose another direction.

## Taper an extrusion or cut

1. Finish a sketch with one circle, rounded rectangle with four equal quarter-circle corners, or convex polygon with 3 to 16 straight sides. A polygon may have unequal sides and angles. Leave out collinear or reentrant corners. If the sketch has other geometry, choose **Selected Contours** and select only that outline.
2. Set **Cross Section** to **Solid Profile**, choose **Fixed Depth**, and use **Normal** or **Reverse**. Enter the distance and a **Draft Angle** from −30° to 30°. The start outline keeps the sketch dimensions, including when using **Offset Plane**. A positive angle narrows the profile toward the end, a negative angle widens it, and zero gives straight walls. You can use a named angle parameter.
3. For a tapered pocket, choose **Cut** and the stock body. **Join** and **Cut** can repeat the tapered tool in a rectangular or circular pattern. Choose **Preview** to check the solid and the material added or removed, then **Apply**. If a positive angle collapses the end profile or a rounded corner, reduce the angle or depth. The previous valid preview stays visible while you correct the inputs.

On polygons the angle applies to every side, perpendicular to its edge. At a depth of 10 mm, a 9° draft moves each side inward by about 1.584 mm. A short chamfer edge can disappear long before the rest of the outline closes. Keep every end edge at least 0.001 mm long.

Compare the gaps between the trapezoidal jaws in [Spica](../Examples/collections/machine-tools.md#109-spica-segment-chuck) at 9° and −4°. The same operation works on a single selected polygon for a patterned pocket.

Open **Blueprint** to see the draft angle on a visible tapered wall during Preview or when the feature is selected. If an input fails, the callout keeps the angle of the preview still on screen.

## Extrude a thin wall from a sketch path

1. Finish a sketch with one connected path of lines and tangent arcs, or a single circle. The path can be open or closed. Mark guides as construction.
2. Open **Extrude** or **Cut** and choose **Thin Wall** in **Cross Section**. You can also search for **Thin Extrude** from Command Search. Set **Wall Thickness** to the total width and choose [Wall Side](#choose-which-side-of-the-path-gets-material). It accepts a length or a named parameter. Line corners are mitered.
3. Set the direction and extent, then choose **Preview** and **Apply**. Use **Edit Feature** to change the thickness or **Edit Path** to revise the sketch. A thickness that collapses the section keeps the previous preview visible.

### Choose which side of the path gets material

In **Extrude**, **Cut** or **Revolve**, choose **Cross Section → Thin Wall**. Use **Wall Side** to control which dimension stays fixed as you change the thickness.

| Wall Side | Result |
| --- | --- |
| **Centered** | Half the thickness on each side of the path. This is the default. |
| **Inside** | A closed path or circle becomes the outside boundary. Material grows inward. |
| **Outside** | A closed path or circle becomes the inside boundary. Material grows outward. |
| **Left** or **Right** | An open path becomes one boundary. Use **Show Inputs** to see the direction arrow and the side labels. |

**Flip Side** swaps the two one-sided choices. With **Cut**, the same settings locate the material to remove. An open path keeps a reference to the curve used for direction. If that curve is deleted, check the replacement arrow before choosing **Use Current Direction**. You can also **Reset to Centered**.

Try [Elara Heat Exchanger](../Examples/collections/cooling.md#140-elara-heat-exchanger) to compare an open line in Revolve with a closed circle in Extrude.

## Match a crossing guide plane

Use a guide to shape a sloped seat across a block. **Replace Face** can raise one side and trim the other in a single feature. Where the two planes cross, the intersection acts as the hinge. The guide can tilt the face up to **60°** if the surrounding faces stay intact.

1. Open a copy of [First Plate](../Examples/01%20First%20Plate.maccad). Beside the 60 × 40 mm plate create a second solid, a 10 × 40 mm rectangle centered at (75, 20) on XY and extruded **8 mm**.
2. Tilt the second top face by **5.710593°** at a heading of **90°**, hinged through its center. This makes a 1 in 10 slope.
3. Select the plate top, then Shift-click the tilted guide. Choose **Model → Replace Face**. Preview with an offset of **0 mm**. The two ends now measure **10 and 6 mm** and the total volume stays the same.

In MCP, use `maccad_edit_face` with `operation: "replace"`, the plate's top selector as `support`, the tilted face selector as `replacement`, and `distance: 0`. A positive offset follows the outward normal of the guide.

## Ease a blend into two flat walls

On one solid, select two planes sharing a straight edge with square ends. Open the face editing command under **Model** and choose **Curvature Blend**. Each setback measures the distance along one face from the corner to the start of the blend. The quintic profile meets both planes with the same tangent and zero curvature (G2). Leave clear space along the entire edge. Inside corners gain material and outside corners lose it.

Try a tapered fillet on [Lucca](../Examples/290%20Lucca%20Oil%20Sump.maccad) before adding ribs.

1. Recall **Lift out**. Pick the inside floor first and the left wall second.
2. Enter **3 mm** for the first setback and **4 mm** for the second. Set **End scale** to **50%** and preview. The setbacks narrow to 1.5 and 2 mm at the far end. Their direction follows the cross product of the first and second outward normals.
3. Apply the blend. Edit the first setback to **4 mm**. The second stays at 4 mm. Clear the second field to have it follow the first automatically. A scale of **100%** keeps the section constant.

Use `maccad_edit_face` with `operation: "curvatureBlend"`, face selectors `support` and `tangentFace`, and `setback: 3, secondSetback: 4, endScale: 0.5`. MCP takes the scale as a ratio. To edit a blend, send its `featureID` and `setback` with the current document and revision. Omitted options keep their previous values. Set `secondSetback: 0` to link the two distances again.

## Reinforce a corner with ribs

![Six triangular ribs support the sump’s rear wall between the raised strainers](../Examples/screenshots/290-ribs.webp)

Open [Lucca](../Examples/290%20Lucca%20Oil%20Sump.maccad), set `port_wall` to **16 mm**, and recall **Lift out**. Click the inside floor and Shift-click the rear inside wall.

1. Choose **Model → Replace Face, Blend, Full Round, Ribs or Heal…** and select **Corner Ribs**.
2. Enter **5 mm** for **Reach along base**, **22 mm** for **Rise along wall** and **3 mm** for **Thickness**. Set **Ribs** to **6**.
3. Preview the 990 mm³ of reinforcement and apply. Edit the feature and reduce the count to **4**. Each rib still uses the same cross section, and the spacing grows from 19.67 to 29.5 mm.

The two support planes must share one straight, perpendicular inside corner. Each triangular rib sits at the center of an equal division of that edge. When the edge changes length, the pitch follows. Use 1–64 ribs. Leave room for the full footprint of each rib and check neighboring parts separately with **Check Assembly**.

Through MCP call `maccad_edit_face` with `operation: "ribs"`, the floor selector in `support`, the wall in `tangentFace`, and `ribs: {"reach":5,"rise":22,"thickness":3,"count":6}`. Supply `preview: true` to see the volume change first. Edit an existing layout with its `featureID` and a replacement `ribs` object.

## Blend two adjacent faces

Select two adjacent faces on one solid with Shift-click. Choose the face editing command under **Model**, then **Face Blend**. Set **Radius (mm)**, inspect **Preview** and **Apply**. The feature stores the two faces. Every subsequent rebuild finds the boundary they share and rounds it, including multiple shared edges. To change the radius, select the saved **Face Blend** in History and edit it.

Try [Lucca Oil Sump](../Examples/290%20Lucca%20Oil%20Sump.maccad). Each exterior corner blends two vertical faces at **6 mm**. Change the last blend to **5 mm**. Only that corner becomes sharper. The inner cavity and the other three corners stay unchanged.

Faces must touch along a sharp edge. If the tangent chain extends beyond the pair, use **Fillet** with the full chain selected. Through MCP, call `maccad_edit_face` with `operation: "faceBlend"`, the `support` and `tangentFace` selectors and a positive `radius` in mm. Set `preview: true` to review the volume change before editing. For an existing feature supply its `featureID` and new `radius` with the current document and revision.

## Round a complete end

![First Plate from Photo Studio with a 6 mm full round](screenshots/first-plate-full-round.png)

Turn a rectangular end into a semicylinder tangent to the two opposing walls. The radius automatically tracks half their spacing.

1. Open a copy of [01 First Plate](../Examples/01%20First%20Plate.maccad). Select the **40 × 8 mm** end at X = 60. Shift-click the **top** face to choose the thickness direction.
2. Choose **Model → Replace Face, Blend, Full Round, Ribs or Heal…**, select **Full Round**, then **Preview** and **Apply**. Look along Y for the **4 mm** radius.
3. Change `plate_thickness` from **8 mm** to **12 mm**. The nose now has a **6 mm** radius. The overall length stays **60 mm**.

Use a rectangular planar end with four straight edges and perpendicular planar neighbors on the same solid. Leave enough solid behind the end for the radius. Do the round before cutting nearby details that interrupt it.

In MCP, pass the current revision to `maccad_edit_face` with `operation: "fullRound"`, `support` for the end and `tangentFace` for the adjacent wall. Use authored face selectors from `maccad_get_topology`. Omit radius and distance. Set `preview: true` to inspect the result before committing.

Run [verify-full-round.py](../Scripts/verify-full-round.py) with the path to the MacCad executable to replay the exercise on a temporary copy.

## Fillet with two endpoint radii

The [interactive profile](industrial-design.md#catch-the-light-along-an-edge) lets you adjust both endpoint radii and move intermediate stations by dragging.

1. Open **Fillet**, choose **Variable Radius** in **Method**, and select a straight edge or arc. The blend follows the entire open tangent chain of straight edges and arcs.
2. Enter **Start Radius** and **End Radius**. Both accept named length parameters. The radius changes with distance along the chain. Check the **Start** and **End** labels on the input solid, then use **Swap Ends** to reverse the taper.
3. **Preview** and **Apply**. Use **Show Inputs** to see the original geometry or **Edit Feature** to revise the saved radii. If an edit changes the endpoints, inspect the current ends before accepting a replacement.

Open **Blueprint** to see the radius callout on the blend during Preview or when the saved Fillet is selected. This works for both constant-radius and variable-radius fillets.

### Add a middle radius

Use a station in a **Variable Radius** fillet to round one portion of an edge more deeply or to narrow the blend between two larger ends.

1. Select one edge on an open path of tangent lines and arcs. Enter the two endpoint radii and choose **Add Station**.
2. Enter a radius and a **Position (%)** from 1 to 99. The position measures distance along the entire path from **Start**, including any arcs. A named length can drive the radius, and a named number can drive the percentage.
3. **Preview** the smooth transition through all three radii. Use **Swap Ends** to measure from the other end. Remove the station to restore the linear taper. Choose **Apply** to keep the result.

Try [Vega Contour Rail](../Examples/131%20Vega%20Contour%20Rail.maccad). Edit **Crowned rail** and change **Position (%)** from 50 to 35. The largest radius, 14 mm, moves from 60 to 42 mm along the 120 mm rail. The endpoint radii stay at 2 and 4 mm.

### Vary the radius at several stations

Each station sets the fillet radius at a position along the path. Use up to eight stations between **Start Radius** and **End Radius**.

1. Choose **Add Station** to place a new radius halfway between the last station and the end. Use **Insert Before** on any row to split the preceding interval.
2. Set **Position (%)** in increasing order from 1 to 99. The distance includes every tangent line and arc in the path. Each position can use a number parameter and each radius can use a length parameter.
3. Preview the blend in **Blueprint**. Each interval transitions smoothly between its two radii. **Swap Ends** measures all positions from the opposite end. **Remove Station** deletes that radius and position together. The remaining stations keep their formulas.

Try [Lyra Contour Grip](../Examples/collections/surface.md#138-lyra-contour-grip). Each long edge has five stations. Stations 1, 3 and 5 use `grip_radius`. The ends and the two intervening stations stay at 3 mm.

## Chamfer with two distances or an angle

1. Open **Chamfer** and select one or more edges on the same planar face. Choose **Two Distances** or **Distance and Angle** and pick from the eligible reference faces.
2. Enter the setback on the reference face. Then enter either the setback on the other side of each edge or the bevel angle measured from the reference face. The values accept named parameters.
3. Choose **Preview** to check the bevel, then **Apply**. The feature retains the edges and reference face for later editing and replay.

In **Blueprint**, the callout shows the chamfer dimensions on a visible bevel face during Preview or when the saved feature is selected. When there are two setbacks, the first is on the reference face. The angle in **Distance and Angle** mode is measured from that same face.

## Draft solid walls

1. Select a body and choose **Model → Draft Faces**. Use **Pick Neutral Face** to click the planar face that stays fixed, or select it from **Choose Face**.
2. Choose **Pick Walls**, click the walls you want to taper, then choose **Done Picking Walls**. Open **Choose Walls** to select individual faces by name. Use **Select All Walls** beside the selection count to taper the whole perimeter, including the tangent sides and corners of a rounded enclosure. A wall must meet the neutral face and be planar or cylindrical along the pull direction.
3. Enter a signed **Draft angle** in degrees or use a named angle parameter. A positive angle narrows the body away from the neutral face, and a negative angle widens it. **Preview** the taper, then **Apply**. Edit **Draft Faces** in the feature history to revisit the angle and face selections.

After Preview, **Pick Walls** shows the input solid. Escape restores the previous wall selection. If those walls and the other inputs match the preview, it is ready to apply immediately. If you finish picking with an invalid selection, MacCad shows the last valid solid and disables **Apply** until you correct the inputs.

If an earlier edit makes a wall ineligible, choose **Replace Reference**. Keep the neutral face assigned, remove the unavailable wall, and choose an eligible replacement before previewing again.

### Round a three-edge corner

Choose **Model → Fillet → Three-Edge Corner** for a blend where three straight or circular edges meet. Choose three distinct edges in order. Each must end at the shared vertex without running on into a tangent chain.

1. In [First Plate](../Examples/01%20First%20Plate.maccad), start at the upper corner above the sketch origin. Select the **60 mm**, **40 mm** and **8 mm** edges that meet there, in that order.
2. Set **Corner Radius** to **1 mm**. For each edge, enter its radius and setback. Use **1.5 / 12 mm**, **2 / 10 mm** and **1.25 / 6 mm**. Each setback is measured from the vertex along its edge. Leave room beyond the shared corner radius for the transition.
3. Preview and apply. The three blends start at a common radius and ease to their separate radii. In a section at **X = 30 mm**, the long edge has a **1.5 mm** round. Edit the third setback to `plate_thickness * 0.75` to follow the plate height.

For MCP, pass three ordered `edges` to `maccad_fillet`, with `radius: 1` and `cornerArms: [{"radius":1.5,"setback":12},{"radius":2,"setback":10},{"radius":1.25,"setback":6}]`. A row can also contain `formulas` for either dimension. Use the returned plan to preview before applying.

### Draft both sides of a parting line

On a copy of [First Plate](../Examples/01%20First%20Plate.maccad), choose the bottom face, **Select All Walls**, and turn on **Parting Line**. Enter `plate_thickness / 2` for **Parting Depth** and `12°` for the draft angle. Preview from the front. The 60 × 40 mm section stays fixed at mid-height and both ends narrow. Apply, then change `plate_thickness` from 8 to 12 mm. The ridge moves from 4 to 6 mm above the bottom face.

MacCad measures depth inward from the reference face. The plane must cut a single connected section and cross each selected wall. Both sides use the same signed angle with opposite pull directions. A negative value makes the parting line a waist. Turn off **Parting Line** to return to one-sided draft.

Through MCP, use `maccad_get_draft_walls`, then preview `maccad_draft_faces` with the returned `neutral`, `allWalls: true`, `angleDegrees: 12`, `partingDepth: 4` and `partingDepthFormula: "plate_thickness / 2"`. Include the depth and formula again when replacing the feature.

## Sweep a profile along a 3D sketch

In [Lira Spatial Routes](../Examples/collections/surface.md#253-lira-spatial-routes), select **Twist vane** in History and choose **Edit Feature**. Change **Twist** to **60°**. Preview the gold vane and check its volume, then apply. The tip is still 65% of the root size.

[![Lira's copper tube, twisted vane and tilted blue loft](../Examples/screenshots/253-lira.webp)](../Examples/253%20Lira%20Spatial%20Routes.maccad)

To build your own, select a [3D sketch](sketching.md#draw-a-3d-sketch) and choose **Model → Spatial Sweep & Loft…**. Pick a path and a profile.

- **Pipe** follows the straight runs and tangent bends of an open or closed [dimensioned route](sketching.md#dimension-a-tube-route). Other sweep profiles use open paths without bend radii.
- **Circle** uses diameter. **Wall** of zero fills the section. For a tube, keep the wall smaller than the radius at the narrowest section. **Ellipse** takes a major width and a smaller minor height.
- **Rectangle** uses width and height. Enter a wall to make a hollow duct. **Polygon** takes 3–64 local XY corners in perimeter order. Leave out the repeated endpoint.
- **Sketch** takes a second 3D sketch. Close the loop, turn off Smooth and keep every vertex in one plane. The first edge defines local X. The mean of all vertices sits on the path. Editing the profile changes every sweep that uses it.
- **End scale** changes profile size along the route. Noncircular profiles can turn up to two revolutions in either direction. **Set start axis** aims the first local X direction across the path. Pick a vector that does not point along the spine. **Hold axis along path** projects the same direction at every section. Leave this off for a frame that follows the turn with minimal rotation.

MacCad samples the route, carries the section frame along it and distributes scale and twist by the distance traveled. **Ruled between stations** connects successive sampled sections with straight spans. Preview tight turns and reduce the profile size if the inside folds back on itself.

### Vary the chord and twist of a blade

Open [Vento](../Examples/collections/flow.md#263-vento-impeller). Each blade follows a different path, but all twelve use the same asymmetric **Blade section**. Edit **Blade 01**. Under **Intermediate sections**, reduce **Scale** from **2.15** to **1.45** at fraction **0.26**. Preview. The first blade narrows near the hub, keeping the end section and the other eleven blades unchanged.

Use **+** to insert a section halfway through the longest interval. Enter a fraction of the total sampled path length, a positive scale and, for noncircular profiles, an absolute twist in degrees. Use up to 12 intermediate sections in strictly increasing order. A positive twist followed by a negative one reverses the turn. The section dimensions interpolate between the specified values. The smooth skin between sections can overshoot, so inspect the result at tight bends.

## Loft between tilted sections

Edit **Riser** in [Lira](../Examples/collections/surface.md#253-lira-spatial-routes). Its three blue sections tilt away from the horizontal. Two smooth guides steer opposite corners between them.

1. Draw 2–12 separate 3D sketches. For each one, turn **Smooth** off and **Close loop** on. Keep each loop planar. For manual correspondence use the same corner count, first corner and winding direction for every section.
2. Choose **Model → Spatial Sweep & Loft… → Loft sections**. Use **Add section or rail** to list the sections in order.
3. Optionally append up to eight smooth open 3D sketches. Set **Trailing rails** to their count. Give each rail one station per section, coincident with the same corner each time. Use a distinct corner for each rail.
4. Preview and apply. The default smooth loft samples each guide at six intervals per span and blends the offsets across the section. When editing a guided corner, update its guide station to match.

Without rails, **Match corners** aligns the winding and chooses a starting corner that minimizes travel between centered sections. When corner counts differ, MacCad splits straight edges to retain each original corner. The common outline can have up to 64 vertices. For explicit control over a twist, match the vertices yourself and leave the option off.

[Create routes and solids with MCP](mcp.md#build-a-spatial-sweep).

### Shape a nozzle with cubic spans

Open [Scirocco](../Examples/collections/transport.md#268-scirocco-vector-nozzle) and edit **Petal 01**. **Cubic spans** connects each corresponding pair of corners with a cubic curve. It keeps every section and the first derivative on each side of an interior section. Sharp corners around a section stay sharp.

For an unguided loft, set **Start normal** or **End normal** to control how a petal meets its flange. With a positive weight the tangent follows the section normal. The weight multiplies the projected distance to the next section. Try **0.94** instead of **0.48** at the start to keep the skirt straighter for longer. Zero restores the automatic tangent. Keep weights within 0–3 and preview to check for folds.

For an exact guide, add a smooth 3D rail through a corresponding corner of each section. In cubic mode that edge follows the rail's Hermite curve between stations, including its edited tangents. Other corners use automatic handles. Guide tangents take precedence, so adding rails clears the end weights. Use the original smooth mode to distribute the influence of a rail to other corners. **Ruled** connects stations with straight segments.

### Flatten and shift a duct

Edit **Jacket 01** on the same model. Expand **Section height and offset**, keep **Independent height** enabled at **End** and change the height scale from **1.14** to **1.9**. The outlet grows from 3.42 to 5.70 mm high and stays 5.74 mm wide. The wall remains inset by 0.55 mm at each section.

Use **Scale** to size the entire section, then override the height for a noncircular profile. Enter X and Y offsets in millimeters in the twisted local section frame. **Ease between sections** blends the scale, offset and twist with a smooth ramp that slows near each control. This shapes the intermediate sections. The interpolated skin can still overshoot between them. Preview before applying.

## Sculpt a panel from boundary curves

Open [Zephyr Canopy](../Examples/collections/transport.md#254-zephyr-canopy) and recall **Contours**. The cobalt top, gold lining and pinstripes follow the same curved profile. Select the first **Surface** in history and choose **Edit Feature**. To start your own panel choose **Model → Surface…**.

Under **Trim or extend**, change the U start of the enamel from **0.04** to **−0.04**. The edge moves 13.44 mm left, from a 6.72 mm inset to a 6.72 mm overhang. The opposite edge and separate gold lining stay fixed. **Preview** stitches the patches and closes the sides. **Apply** commits one editable solid. Undo to restore the inset.

To adjust the shape, reopen the feature and try these controls.

1. Enter the overall width, height and depth in millimeters. Width follows U and height follows V. Expand **Working frame** to change the origin or aim the panel using two perpendicular unit vectors. The preview uses the local axes.
2. Drag an orange control point up or down. The grid shows its elevation in millimeters. U increases to the right, V from bottom to top. The surface follows the control net and passes through its four corners. Cyan points follow the fill or seam settings.
3. Enable **Fill from four boundary curves** to calculate the interior from the four cubic edges. This is a Coons fill. Turn it off to shape the interior points individually.
4. **U columns** and **V rows** each have a **+** and a **−** control. They add a copy of the last strip or remove it while keeping the overall width and height fixed. Choose a patch by its U and V numbers. The orange points belong to that patch.
5. To add more controls without changing the shape, choose **Split all** for either direction. Each span splits in half. The original joins keep their settings, and the new joins have G2 continuity. MacCad converts filled patches to explicit heights so the new edges follow the original surface. Undo restores the original fill controls.

A panel holds up to eight rows and eight columns of bicubic Bézier patches. Each patch has 16 heights over a rectangular grid. The trim limits run from 0 to 1 across the whole panel. You can extend the curve up to half an end span or trim while keeping part of every span. A split that would put an entire patch outside the trim limits requires a smaller trim first.

Try [Ondine Wave Panel](../Examples/collections/surface.md#260-ondine-wave-panel) to see how a taper changes the back of a surface. The back follows the front along the negative frame normal. Depth measures that direction, so the thickness measured perpendicular to the skin varies with slope. Turn on **Vary corner depths** for a taper. **Depth** controls the start corner. **U end**, **V end** and **U + V end** control the three remaining corners. MacCad interpolates the four values along both directions. Check the extended corners too. Depth must stay between 0.05 mm and 10,000 mm. Preview stitches both skins and closes the outer edges into one solid. The surface stays editable in feature history.

### Shape a freeform wing

Open a copy of [Imola](../Examples/collections/transport.md#269-imola-front-wing) and edit the first **Surface** in History. Choose **Freeform → Plan** to look down on the control cage. U follows the span and V follows the chord.

[See the freeform cage](../Examples/screenshots/269-freeform.png) · [Inspect one patch](../Examples/screenshots/269-fit.png)

1. Under **Wing planform**, change **Sweep** from **32 to 22 mm**. Both tips move 10 mm in the negative V direction while the center stays put. Keep **Rise 9 mm**, **Tip scale 0.72**, **Twist −8°** and **Symmetric tips**.
2. Switch to **3D**. Sweep and rise shift the tip mid-chord along V and the working-frame normal. Tip scale sets chord length relative to the original chord. Twist rotates that chord around U at its midpoint. The original camber and local pole edits remain additive. Preview the solid and apply.
3. For a single half-wing, turn off **Symmetric tips**. Deformation now increases linearly from the low-U edge to the high-U edge. Symmetric tips use a quadratic blend about the center. Tip settings refer to the full untrimmed span.
4. To shape a local region, select a patch, choose **Fit patch** to enlarge its cage and pick an orange pole. Drag along **Span**, **Chord** or **Lift** in 3D, or choose **Plane** to move both horizontal coordinates in plan view. Cyan points follow a neighboring patch or a boundary fill. A move that could fold the projected grid is rejected.

Compare the two views after [lengthening Stay 01](sketching.md#solve-a-3d-sketch). Follow the gold leading edge from the fixed center toward either endplate.

| 32 mm sweep · 18 mm stay chords | 22 mm sweep · 20 mm stay chords |
|---|---|
| [![Imola before the edit](../Examples/screenshots/269-before.webp)](../Examples/screenshots/269-before.webp) | [![Imola after reducing the sweep and lengthening the first stay](../Examples/screenshots/269-after.webp)](../Examples/screenshots/269-after.webp) |

Try a precise edit on [Monza](../Examples/collections/transport.md#264-monza-aerofoil). On a copy, return to Model and edit the first **Surface → Freeform**. Select patch **U 8 · V 4**, pole **Column 4 · Row 4**. Change **Span U / Chord V / Lift** from **272 / 58 / 3** to **269 / 57 / 4.5 mm**. Preview and apply. The right trailing corner moves inward 3 mm, forward 1 mm and up 1.5 mm. Coordinates are local to the working frame and include the wing deformation.

MacCad maintains the selected seam continuity across all three coordinates. Use **Split all** for more controls without changing the shape. The panel must remain a single sheet over its working plane. Depth is measured along the frame normal. The curvature map uses the deformed surface derivatives, while the comb shows section curvature over the projected section.

### Shape an overhanging wing

Open [Mugello](../Examples/collections/transport.md#272-mugello-rear-wing) and edit **Overhanging flap**, or choose **Model → Surface… → NURBS cage** for a new wall. The control points can double back over one another in plan. The solid follows the local surface normal around the bend.

![Zebra stripes and the curvature comb on Mugello's return flap](../Examples/screenshots/272-zebra.png)

1. In **Freeform**, select an orange pole or choose a column and row. Drag along X, Y or Z. Choose **XY** to move in plan. Increase **Weight** to draw the surface closer to the pole. Try column **2**, row **3**, Z **159 → 174 mm** and Weight **1.1 → 1.25**.
2. Turn on **Zebra** and follow the reflected stripes across the bend. Switch **Comb** to **V** for a section through the return lip. Use **Inspect** for curvature, slope and height maps. **Project** places the probe at the nearest point to a specified XYZ position, including the trim edges. **Other face → Intersect** displays crossing edges in pink.
3. To add more local control, enter a knot inside 0–1 and click **+ U** or **+ V**. New controls preserve the shape. **Trim U** and **Trim V** retain a rectangular parameter range. **Normal depth** offsets opposite the U × V normal. Reduce depth if a tight bend folds the wall. **Preview** before **Apply**.

To extend the lip, reopen the unchanged flap. In **Extend**, choose **V end**, set the fraction to **0.1**, then click **Grow** and **Preview**. The final span continues 10% beyond its original parameter range and wraps farther forward. Existing geometry stays put. The coordinates along the extended axis are rescaled to 0–1. Use a full edge on the chosen side. Cancel after this experiment to retain the original fit.

To recreate the red center strip, edit **Left plane**, set **Other face** to **Right plane**, choose **Curvature**, set **Reach** to **0.3287671** and choose **New from rims**. Preview the new bridge, then cancel to avoid duplicating **Curvature bridge**. **Tangent** matches the rim directions. **Curvature** also matches the bend. **Stitch** combines coincident rims with matching derivatives, weights, depth and U degree (at least 2). By default the first U end meets the second U start. For other orientations, [choose each rim](#blend-across-different-axes) in the same component. Applying creates a separate editable copy. The two source bodies stay in place and later edits to them do not change the result.

### Trim a blade at an intersection

Open a copy of [274 Lesmo Aero Cascade](../Examples/collections/transport.md#274-lesmo-aero-cascade). Recall **Cascade** to see the three curved blades. Each hidden cutting surface crosses its blade along a gold leading edge.

[![Three blades with curved gold edges between vented endplates](../Examples/screenshots/274-cascade.webp)](../Examples/screenshots/274-lesmo.webp)

1. Return to Model. In History, edit **Blade 1**. Scroll down in **Freeform** to **Kept region**. **Preview** shows the current wall, about **22,652 mm³**. Choose **Back to editing**.
2. Set the sliders under the cage near **U 0.50, V 0.05**. Click **Keep at probe**, then **Preview**. The slender piece on the opposite side of the gold edge occupies about **10,082 mm³**. The gold piping is a separate solid.
3. To recreate the cut, choose **Back to editing → Remove trim**. Select **Cutter 1** under **Other face**, then **Intersect**. A pink curve traces the crossing. Put the probe near **U 0.50, V 0.80**, select **Trim at probe** and preview again. Apply to store the retained region, or cancel to leave the example unchanged.

Use a NURBS wall as the target. Its cutter can be a NURBS face without a region trim or one bicubic Bézier patch. The bounded cutter must cross the entire face or form a closed loop. A tangency, a partial crossing or a probe directly on the cut cannot choose a unique region. Move the probe well inside the desired piece.

MacCad copies the cutting face into the feature. Subsequent edits to the target recompute the split and retain the connected region containing the stored U,V point. To pick up edits to the original cutter, select it again and use **Replace trim**. Projection and intersection follow the retained face. The cage, curvature comb, probe, maps and zebra stripes still show the supporting surface. Use **Preview** to check the actual thickened solid.

### Blend across different axes

In Lesmo, edit **Splitter lip** and select **Splitter deck** under **Other face**. Choose **Curvature**, **From V end** and **To U start**. Disable **Equal**. Enter **0.42** for the first reach and **0.35** for the second. Choose **New from rims → Preview**. The gold **G2 reveal** already occupies this gap, so cancel after comparing the preview.

The two ends can use different reaches from **0.001 to 10**. Larger values carry the tangent farther into the blend. Use **Reverse second rim** if the corners pair in the wrong order. Check the normals and reduce the reach if the preview folds. Either U or V start or end can serve as a rim. Use full ranges across the rims and matching degrees and trims along them. MacCad refines compatible knot sequences up to 32 controls per axis. Remove region trims before joining entire rims.

#### Repeat in MCP

Use the full or spatial catalog. Call `maccad_surface` with the open document, current revision and **Blade 1** feature ID. Include `preview: true` when testing these edits. The result reports `volumeMM3`.

| Operation | Additional arguments |
| --- | --- |
| Keep the offcut | `"keepUV": [0.5, 0.05]` |
| Restore the full blade and inspect the cut | `"clearRegion": true, "intersect": "<Cutter 1 ID>"` |
| Copy the cutter and keep the wider part | `"trimBy": "<Cutter 1 ID>", "keepUV": [0.5, 0.8]` |

For the blend, change the source to **Splitter lip**. Include `"join": {"featureID": "<Splitter deck ID>", "kind": "curvature", "fromEdge": "vEnd", "toEdge": "uStart", "reach": 0.42, "endReach": 0.35}`. The preview matches **G2 reveal** at about **5,626 mm³**. Add `"reverse": true` inside `join` to reverse the second rim. [Run the complete exercise on a disposable copy](../Scripts/verify-lesmo.py).

### Sculpt a surface and inspect its bends

[Monza](../Examples/collections/transport.md#264-monza-aerofoil) uses three curved foils. The main plane has two raised shoulders and a flat mounting edge. Use **Map & Sculpt** in the Surface editor to lower both shoulders with one edit.

1. Edit the first **Surface** in History. Select **Map & Sculpt**. Click or drag on the map to move the probe. U increases to the right, V upwards. The two combs and numeric probe follow that point.
2. Choose **Bend** to find where the surface turns most sharply. Click **Tightest sampled radius** to move to the sample with the largest absolute principal curvature. **Min** and **Max** locate extrema of the selected map. Choose **Gaussian** to distinguish saddles (cyan) from dome or bowl regions (amber). Near-zero values appear dark. **Inclination** measures the angle from the working frame normal. **Height** measures signed distance from the working plane.
3. Scroll to **Peak join differences**. Each row summarizes one internal boundary across all transverse spans. Click either value to visit the largest sampled normal turn or principal curvature jump. At an exact join the point probe uses the higher-index patch. The map and join scan include both sides. Increase **Intervals per patch** for finer sampling. Extrema and the reported radius are estimates, and stitching by itself does not guarantee a smooth join.
4. Enter **U 0.24**, **V 0.46**, **Lift −6 mm** and **Spread 11, 10 mm**. Choose **Tangent** and turn on **Mirror U** only. Click **Sculpt**. Both shoulders drop by 6 mm along the frame normal while the perimeter positions and edge tangents stay fixed. Try **Undo stroke** to compare. Use **Preview** and **Apply** to commit the edited solid.

The brush distributes displacement across a smooth cubic spline grid. Spread controls the Gaussian weight of nearby spline controls in each direction. Its influence tapers gradually. A narrower brush cannot resolve detail below the local grid spacing. Use **Split all** for finer control. **Position** locks the trimmed edges, **Tangent** also preserves their slopes and requires at least two spans in each direction. **Off** allows the edges to move. Mirroring reflects only the displacement across the middle of the chosen axis. Use symmetric trim limits on mirrored multi-span axes. Both skins move together, preserving depth. A stroke converts filled patches to explicit editable heights and retains all join settings.

## Compare curvature across a join

Open [Maris Continuity Study](../Examples/collections/surface.md#255-maris-continuity-study). The three ribbons demonstrate different constraints at the same join. Choose the first **Surface** in history and start **Edit Feature**.

- **G0** (position) keeps the common edge. Look for a corner on the red ribbon.
- **G1** (tangent) also aligns the tangent planes. The angle drops to zero, but the tips of the cyan comb can still jump.
- **G2** (curvature) also matches the second derivative. On the blue ribbon the comb flows across the seam. Switch the red ribbon to G2, **Preview** and **Apply** to match the blue profile.

Select a patch. **U join** adjusts the entire boundary to its left. **V join** adjusts the boundary below it. The first column or row controls the first internal join. G0, G1 and G2 drive the first one, two or three control columns or rows on the far side of each boundary. A seam constraint takes priority over a fill.

Choose **U** or **V** beside **Comb**. The mint line marks the active section, and the yellow line crosses it. Move the two sliders to reposition the white probe. Its pink vector shows the surface normal. The readout includes the unit normal in model coordinates, local depth, the two principal curvatures and their product, Gaussian curvature. A negative product indicates a saddle. On an exact seam the probe reads the side with the larger U or V coordinate.

The cyan comb shows signed curvature in the active section plane. Its scale adapts to the current section. **Δθ** compares the two section tangents, **ΔN** compares the two surface normals, and **Δκ** measures the absolute curvature jump in reciprocal millimeters. The peak uses 32 intervals per span. Seam values use exact one-sided derivatives.

[Measure the seam through MCP](mcp.md#surface-design-through-mcp).

## Loft between sketches

Use **Loft** when the cross-section changes along the route. For a constant cross-section that follows a path, use [Sweep](#sweep-a-solid-tube-or-duct).

1. Draw one closed profile on each of two to eight parallel sketch planes. Combine circles with aligned rectangles of one corner style or with [aligned regular polygons](#loft-from-a-polygon-to-a-circle). For a [polygon loft](#guide-a-polygon-loft) with unequal sides, match side counts and keep corresponding edges parallel. To [twist between sections](#twist-a-polygon-loft), use regular polygons and leave the guide off.
2. Choose **Model → Loft**. Pick the sketches in spatial order from either end. Use **Add Section** to insert a station. The inspector shows each section's dimensions and signed distance from the first plane. **Look at Section** faces the focused sketch. Use **Sort by Plane** to correct the order or **Reverse Order** to swap the ends.
3. Choose **New Body** for a separate solid, **Join** to add a tapered feature, or **Cut** to remove a tapered volume. For Join and Cut, choose a **Target** with material overlapping the loft. **Preview** shows the added or removed volume. **Apply** keeps the target’s identity. To revise the result, edit the source sketches or choose **Edit Feature** on the Loft. A New Body loft also supports sketches on either end face.

### Choose a guide

| To control… | Use |
| --- | --- |
| The transition through the section sketches alone | [Straight transitions](#straight-transitions-and-hollow-sections) |
| The path of one point along the rim | A cubic spline or [connected cubics](#join-cubic-guides-at-section-rims) through corresponding points |
| The width and position between sections | [Two guides](#carry-two-guides-through-intermediate-sections) in one sketch with matching control heights |
| A sloped side opposite a vertical wall | [Two guides on a trapezoid](#guide-a-trapezoid-with-two-splines) |

### Bend a round loft with a guide rail

1. Draw two circles with 6 mm radii centered on the origin of XY planes 30 mm apart.
2. On XZ, draw a single cubic spline from (6, 0) to (6, 30) with control points (18, 10) and (18, 20). Finish the sketch. Construction geometry can remain.
3. Choose **Model → Loft**. Pick the two circles for the sections and the spline sketch for **Guide Rail**. Turn on **Hollow Loft** with a 1 mm wall for a curved duct. At mid-height the center shifts 9 mm to the right. Edit the spline controls to change that bend.

With a single guide, use two to eight circular sections on parallel planes. The radii may differ. The spline must meet every outer rim in the same radial direction, with its controls ordered strictly between the first and last planes. Either drawing direction works. Cross sections stay parallel to the sketch planes, with radius changing linearly in the spline parameter between each pair of sections. The outer wall follows the spline between the ends. For sections perpendicular to the route, use Sweep.

### Guide a loft through several circles

Use **Add Section** in **Model → Loft** to insert a circle before the last one. Select one continuous cubic under **Guide Rail**. The spline needs to pass through every rim, including the intermediate ones. MacCad finds each crossing at the actual plane height. The guide stays smooth, but the opposite side can change slope where two tapers meet.

In the [Caelum wind crown](../Examples/collections/surface.md#86-caelum-wind-crown), the guide joins (64, 0) and (64, 120) on XZ with controls at (96, 40) and (96, 80). Five parallel circles touch that spline on their right side. Dimensions below are in millimeters. Each center has Y = 0.

| Z | Center X | Radius | Right edge X |
| ---: | ---: | ---: | ---: |
| 0 | 52 | 12 | 64 |
| 30 | 67 | 15 | 82 |
| 60 | 88 − waist | waist | 88 |
| 90 | 67 | 15 | 82 |
| 120 | 52 | 12 | 64 |

Set **Hollow Loft** to a 2 mm wall. Change `waist` from 8 to 16 mm. At Z = 60 mm the bore grows from 12 to 28 mm across. The center moves 8 mm toward the axis and the right edge stays at X = 88 mm.

### Join cubic guides at section rims

Choose **Model → Loft** with three to eight section sketches. Select one sketch under **Guide Rail**. Draw one chain of cubic splines to steer the loft or two opposing chains to vary its span. Mark any layout curves as construction geometry.

1. Start on the first rim and finish on the last. Each spline can pass through intermediate rims. Join successive splines exactly at a section rim. Gaps, forks and joins between planes are rejected.
2. Keep the two controls of each spline strictly between its end planes in travel order. The sketch entities can be drawn in either direction and any order. For a smooth join, line up the incoming and outgoing controls with their shared endpoint.
3. Use the same rim rules as for a continuous guide. With paired rails, match the control heights across the two curves. For a hollow part, check the wall thickness at the tightest section.

The [Serpens recuperator](../Examples/collections/cooling.md#106-serpens-recuperator) uses five Ø16 mm circles with centers at X = 52, 80, 43, 80 and 52 mm. The XY planes are 36 mm apart. Two four-segment guides control the inner and outer sides of each bend. At Z = 18 mm the outer radius is 9.5 mm and the bore radius is 8 mm. Changing `reach` to 56 mm draws both outer bends inward without moving the inlet and outlet.

### Carry two guides through intermediate sections

In **Model → Loft**, choose two to eight parallel section sketches in order. Under **Guide Rail**, choose one sketch containing both cubic splines. Each guide must touch every rim. Match the two control heights from the same end. MacCad finds where each curve meets the intermediate planes, even when the planes are unevenly spaced.

- For circles alone or matching regular polygons alone, keep the guides on opposite rays through each center. When [combining polygons with circles](#control-a-polygon-to-circle-loft-with-two-guides), use opposite flat midpoints and the matching circle diameter.
- For aligned rectangles, use the midpoints of opposite straight sides. Use sharp corners throughout or rounded corners throughout. You can mix either family with circles by matching the same diameter direction.
- Check both sides of the narrowest section before increasing **Wall Thickness**. The smallest opening can fall between sketches.

In [Pollux](../Examples/collections/surface.md#99-pollux-flow-cell), each duct passes from a rounded rectangle through two circles and back to a rounded rectangle. The `swell` parameter drives the middle diameters and the guide controls together. At **12 mm**, the two circles are Ø48 mm, while a cut halfway between them measures Ø51 mm.

### Vary a round loft with paired guides

To control the diameter between two circles, draw **two cubic splines in the same sketch**. Select that sketch in **Model → Loft → Guide Rail**. Each spline connects matching rim points. Place the two starts at opposite ends of a diameter and use the same diameter direction on the other circle. Match the heights of the first controls and of the second controls, measured from the same end. Either spline can be drawn backward.

The distance between the rails gives the diameter. Their midpoint gives the center. Moving both controls together bends the passage. Moving them apart widens it. **Hollow Loft** maintains the specified radial inset in every parallel section and checks that even the narrowest opening remains clear.

Try one tube from the [Carillon flow bench](../Examples/collections/flow.md#63-carillon-flow-bench). Draw circles of radius 16 mm centered at (−81, 0) on XY at Z = 0 and 90 mm. In XZ, join the two leftmost points at X = −97 and the rightmost points at X = −65. Set the left controls at (−79, 30) and (−79, 60), and the right controls at (−71, 30) and (−71, 60). With a 2 mm wall, the midsection at Z = 45 mm has an outside diameter of 14 mm and a 10 mm bore.

### Guide a rectangular loft

Use a single cubic spline to route a duct through two to eight aligned rectangles with sharp corners. The spline can run in either direction. Connect corresponding corners or the same fraction along corresponding edges, such as both right edge midpoints. Keep the two controls in order strictly between the section planes. The rectangles stay parallel and their dimensions change linearly with the spline parameter between consecutive sections. **Hollow Loft** measures the inset in each section plane.

To build one duct from [Antares](../Examples/collections/flow.md#49-antares-air-manifold), center a 24 × 12 mm rectangle on the XY origin and a 12 × 8 mm rectangle directly above it at Z = 84 mm. On XZ draw a spline from (12, 0) to (6, 84) with controls at (50, 28) and (48, 56). In **Model → Loft** choose the rectangles, select the spline sketch under **Guide Rail** and set a 1.5 mm hollow wall. Halfway up, the outside measures 18 × 10 mm and its center is 30 mm to the right.

### Route an S duct through four sections

In [Volans](../Examples/collections/surface.md#87-volans-diverter), the right edge midpoints of four rectangles follow one cubic spline. On XZ, start at (17, 0), place the controls at (80, 36) and (−46, 72), then end at (17, 108). Make all sections 24 mm deep with centers on Y = 0.

| Z (mm) | Center X (mm) | Width (mm) |
| ---: | ---: | ---: |
| 0 | 0 | 34 |
| 36 | 31 − neck / 2 | neck |
| 72 | 3 − neck / 2 | neck |
| 108 | 0 | 34 |

Choose all four sections in order and set **Guide Rail** to **Outer edge**. Use a hollow wall of 2 mm. The two intermediate center formulas keep their right edge midpoints at X = 31 and 3 mm. Change `neck` from 12 mm to 36 mm to widen both bends without disturbing the headers.

### Vary a rectangular duct with paired guides

Use two to eight aligned rectangles on parallel planes. Choose sharp corners throughout or rounded corners throughout. Draw two splines in the same sketch. Connect the midpoints of the left sides and then the midpoints of the right sides to drive width. To drive depth instead, connect the front midpoints and the back midpoints. Match the heights of the corresponding controls and keep them between the ends. Pick the sketch under **Guide Rail**. The other dimension changes linearly with the spline parameter.

The [Auriga air crown](../Examples/collections/flow.md#64-auriga-air-crown) starts with 30 × 18 mm and 30 × 24 mm profiles centered on X = 66 mm, Y = 0 mm, at Z = 0 and 84 mm. In XZ, both splines have controls at heights 28 and 56 mm. The left spline starts and ends at X = 51 mm with both controls at X = 79 mm. The right spline starts and ends at X = 81 mm with both controls at X = 85 mm. The 2 mm hollow wall leaves an 8 × 17 mm opening halfway up.

### Shape a rounded duct with two guides

Use two splines through opposite straight-side midpoints. The width or depth between them follows the guide pair. The other dimension and the corner radius interpolate between each adjacent pair of profiles. For a hollow part, each inside corner radius equals the outside radius minus the wall thickness. Leave enough room for a straight edge between the corners throughout the duct.

In [Octans](../Examples/collections/cooling.md#70-octans-thermal-bridge) each copper duct connects a 30 × 24 mm inlet with 5 mm corners to a 30 × 30 mm outlet with 9 mm corners. At **Z = 57 mm**, the 2 mm wall leaves 5 mm inside corners. Widen `mid_width` from **18 mm** to **46 mm**. The section changes from 18 × 27 mm to 46 × 27 mm while both end connections stay fixed.

### Guide a rounded loft

Draw two to eight aligned rounded rectangles on parallel planes. Their dimensions and radii can differ. Connect equal fractions along corresponding straight sides or the same angle on matching corner arcs. Choose the spline sketch under **Guide Rail**. Each corner remains a quarter circle in a section parallel to the ends. For a hollow duct, keep the wall thinner than every corner radius.

To make the outer strap of [Mira](../Examples/collections/cooling.md#51-mira-busbar-bridge), center two 12 × 6 mm rounded rectangles with 2.4 mm corners on YZ planes at X = 0 and X = 120 mm, both at Y = −36 and Z = 0 mm. In an XZ sketch at Y = −36 mm, join the top midpoints (0, 3) and (120, 3) with a spline. Put its controls at (40, 51) and (80, 51). The center rises 36 mm halfway across the span.

### Loft from a polygon to a circle

Make a six-sided intake that fits a round tube. [Matar Intake](../Examples/collections/transport.md#184-matar-intake) uses two circular sketches to hold the neck straight before it flares into a hexagon.

1. On XY, draw a **12 mm** radius circle. Make another at **Z = 15 mm** with the same radius and center.
2. At **Z = 47 mm**, draw a regular hexagon **43 mm** across the flats. Move its center **4 mm** along X to see the transition lean.
3. Choose **Model → Loft** and pick the sketches in order. The inspector highlights how one flat maps to a 60° arc. Each corner meets the circle at the same angle around its own center.
4. Choose **Hollow Loft**, set **Wall Thickness** to **1.5 mm**, then **Preview → Apply**. Measure the neck in **Section**. Its opening is **21 mm** across and the mouth measures **40 mm** between the inside flats. At **3 mm** wall thickness those openings shrink to **18 mm** and **37 mm**.

For more stations, keep all polygon sections regular, aligned and equal in side count. You can change the size and center at each plane. Leave **Guide Rail** at **None** for straight transitions or [add a spline](#guide-a-polygon-to-a-circle) to bend the duct. A square and a circle use the [rectangle transition](#bend-a-rectangular-to-round-transition). [Build a hollow adapter through MCP](mcp.md#loft-from-a-polygon-to-a-circle).

### Guide a polygon to a circle

In [Zaurak Flow Bridge](../Examples/collections/surface.md#185-zaurak-flow-bridge), eight ducts bow outward to clear the cooling fins. The two ports on each duct stay put when you adjust the guide.

1. On XY draw a **24 mm** across-flats hexagon centered at **(46, 0)**. Set **Vertex Angle** to **30°** so the right flat is at X = 58 mm.
2. Draw a **12 mm** radius circle at the same center on a plane **84 mm** above XY.
3. On XZ, draw a cubic spline from **(58, 0)** to **(58, 84)** with control points at **(86, 28)** and **(86, 56)**. This joins the right flat’s midpoint to the circle’s rightmost point.
4. In **Model → Loft**, select the two profiles and choose the XZ sketch under **Guide Rail**. The dots in the diagram show a matching pair of midpoints. Enable **Hollow Loft**, set a **2 mm** wall and choose **Preview → Apply**.
5. Look at **Section** at **Z = 42 mm**. The center of the duct is at **X = 67 mm**. Set both control X coordinates to **66 mm** to move it inward to **52 mm**. In Zaurak, change `bow` from **28 mm** to **8 mm** to move all eight ducts together.

Use one spline or a connected chain passing through each intermediate rim. For an off-center attachment, match the fraction along the flat to the fraction along the **chord** of the arc. Project from that chord onto the arc at right angles. [Try the guide through MCP](mcp.md#guide-a-polygon-to-a-circle).

### Control a polygon-to-circle loft with two guides

The [Sabik Venturi](../Examples/collections/surface.md#193-sabik-venturi) has a hexagonal inlet and a circular outlet. Two splines control the passage between them. Change `pinch` from **16 mm** to **8 mm** to widen the throat while leaving the flange openings fixed.

1. Draw a regular hexagon centered at the XY origin, **44 mm** across the flats, with **Vertex Angle** set to **30°**. On a parallel plane at **Z = 92 mm**, draw a concentric circle of radius **22 mm**.
2. On XZ, draw a cubic spline from **(22, 0)** to **(22, 92)** with controls at **(6, 28)** and **(6, 64)**. In the same sketch, draw the opposite spline using **−22** and **−6** for X. Keep the heights identical.
3. In **Model → Loft**, select the hexagon and circle. Choose that XZ sketch under **Guide Rail**. Turn on **Hollow Loft**, set **Wall Thickness** to **2 mm** and choose **Preview → Apply**.
4. Inspect the section at **Z = 46 mm**. Across X, the outer span is **20 mm** and the opening is **16 mm**. Moving the controls to **X = ±14 mm** widens them to **32 mm** and **28 mm**.

Use opposite side midpoints on each aligned, even-sided regular polygon and matching diameter ends on each circle. For odd polygons, use [one guide](#guide-a-polygon-to-a-circle). For squares, follow the [rectangular transition](#control-a-sharp-transition-with-paired-guides). [Try Sabik through MCP](mcp.md#control-a-polygon-to-circle-loft-with-two-guides).

### Twist a polygon loft

Look down the central tube in [Thalassa Twist Column](../Examples/collections/surface.md#180-thalassa-twist-column). Its six hexagons turn a quarter revolution from bottom to top. Each pair of matching corners is joined by a straight line. The walls narrow slightly between the sketches.

1. In **Model → Parameters…** create an angle named `turn` equal to **18 deg**. Place six [regular hexagons](sketching.md#set-the-first-vertex-angle) on parallel XY planes at **13, 41, 69, 97, 125 and 153 mm**. Use the same center and **64 mm** across the flats.
2. Set the first **Vertex Angle** to **10°**. Use `10 deg + turn` on the second sketch and `10 deg + 2 * turn` on the third. Continue up to `10 deg + 5 * turn` on the last sketch.
3. Choose **Model → Loft**, add all six sections in order and leave **Guide Rail** at **None**. Check the small diagrams for five counterclockwise turns of **18°**, viewed from the front of the first sketch.
4. Choose **Hollow Loft**, enter **4 mm**, then **Preview → Apply**. The inset is measured at the sketch planes. Change `turn` to **8 deg** to reduce the overall twist to **40°**. You can also [build a three-section version through MCP](mcp.md#twist-a-polygon-loft).

Use 2–8 sections with the same number of sides, from 3 to 16 including squares. MacCad matches each corner to the nearest one by angle about each section’s center. For a hexagon, a 36° difference takes the shorter 24° path clockwise. An exact 30° difference gives two equally close choices. To turn farther in the intended direction, insert a sketch between the two and keep each step below **180° divided by the side count**. If a tapered hollow wall crosses itself, reduce the change in size or rotation between sections.

### Guide a polygon loft

Pick two to eight convex polygons on parallel planes. Use 3 to 16 straight sides and keep each side parallel to its match. Side lengths can change independently. Each outline must have the same number of sides, with no notches or crossed edges. Run one cubic spline through corresponding vertices or matching fractions along corresponding sides. Keep both controls between the end planes in order. Pick the spline sketch in **Guide Rail**. Between sections, the side lengths vary linearly with the spline parameter. A hollow wall offsets the flats inward in each section plane.

For [Bellatrix](../Examples/collections/flow.md#116-bellatrix-return-manifold), start with a 20 × 24 mm rectangle with 4 mm clipped corners and end with a 32 × 44 mm rectangle with 7 mm clipped corners. Each clipped corner is a straight 45° line. The guide passes through the midpoint of the right side of each octagon. At Z = 48 mm, the guide moves the section center from X = 57.5 to X = 83 mm without changing its area. Set `duct_wall` to 4 mm and measure the metal in one cross-section there. Its area is 375.43 mm².

For one horn from [Capella](../Examples/collections/products.md#50-capella-acoustic-crown), use **Vertex right** hexagons of radius 6 and 13 mm. Center them at (30, 0) and (54, 0) on XY planes at Z = 0 and 72 mm. In XZ, join (36, 0) to (67, 72) with controls at (76, 24) and (87, 48). Choose a 1.25 mm wall. The example uses a circular body pattern to repeat this loft twelve times around the Z axis.

In [Mensa](../Examples/collections/studio.md#89-mensa-prism-bank), both end hexagons have a 10 mm radius. The XZ spline joins (10, 0) to (10, 90) with controls at (26, 30) and (26, 60). It passes through (22, 45). At Z = 45 mm, set the middle hexagon’s diameter to `2 * prism_radius` and its center X to `22 mm - prism_radius`. The right vertex stays on the guide as the other five move. Choose a wall of 1.5 mm and repeat the duct on a 34 mm grid.

### Vary the width of a clipped rectangle

Draw eight lines for each rectangle. Give all four corner cuts the same horizontal and vertical setbacks. A 6 × 3 mm clip works as well as a 4 × 4 mm clip. Keep the sides parallel to their matches. The cuts can change size from one section to the next. Draw two splines in one sketch through opposite straight-side midpoints, with each pair of controls at the same height. Pick that sketch under **Guide Rail**. The rails set the width and center. The depth and corner cuts interpolate between the sections. Leave enough space for a flat between the inside corners, including at the narrowest point between sketches.

In [Nereid](../Examples/collections/flow.md#118-nereid-jet-bank), the inlet measures 20 × 24 mm with 4 mm cuts. The mouth measures 32 × 32 mm with 6 mm cuts. At Z = 48 mm, set `waist` to 52 mm. The outside section measures 52 × 28 mm with 5 mm cuts and a 2 mm wall. A loft made entirely of regular octagons follows the regular polygon rule below.

### Guide a trapezoid with two splines

Start with two to eight convex sections of 4 to 16 sides. Give each section two parallel flats, like the bases of a trapezoid. The two ends can have different slopes or different numbers of facets. Keep corresponding edges parallel and the same number of sides in every section.

In one sketch, draw a guide through each end. Connect matching vertices or the same fraction along matching end edges. In each section, the line from one guide to the other must run parallel to the two flats. A perpendicular through its midpoint must cut both flats and the inset flats of a hollow duct. Match control heights and keep the corresponding corners on the same side of that midpoint at each station.

The guides stretch the two flats as the duct turns. Leave room for both flats on the inside throughout the bend. In [Canopus](../Examples/collections/flow.md#129-canopus-offset-manifold), the mouth has a vertical side opposite a 3–4–5 slope. Change `flare` to narrow the middle without moving either mouth.

### Stretch a pointed hexagon with two guides

Use two to eight convex sections with 6 to 16 sides. Make each outline symmetric about the line between the two guide endpoints and about its perpendicular bisector. Leave straight flats parallel to that line at the top and bottom. Keep the corresponding sides parallel from section to section. For a pointed hexagon, connect opposite tips. For flat ends, use the two flat midpoints. For regular polygons, see the next section.

The two guides move the ends of each section independently. Only the two flats between the ends stretch. The slopes and offsets at each end still follow the sections. For a hollow loft, leave enough room for both inside flats, including at the narrowest point between stations.

In [Alcyone](../Examples/collections/flow.md#125-alcyone-jet-crown), cut at **Z = 40 mm**. Set `flare` to **−8 mm**. Each opening narrows along its radial axis and keeps the same 12 mm outside depth.

### Shape a polygon with two guides

For a variable section, draw two cubic splines in one sketch. At each end, the line between the two endpoints must cross the polygon center. Keep that direction constant and match the two control heights at each station. Select this sketch as **Guide Rail**. The loft varies the size of the whole regular polygon and offsets each inside flat by the requested wall thickness. Aligned squares follow the rectangle rules. [Twisted squares](#twist-a-polygon-loft) follow the regular polygon rules.

Try the pentagons in [Atria](../Examples/collections/products.md#74-atria-lantern). One spline meets a vertex, the other the midpoint of the opposite flat. The vertex is farther from the center. Change `waist` to set the center-to-flat distance at mid-height. At 15 mm, the inner flat sits 13.5 mm from the center.

### Bend a rectangular to round transition

Choose two to eight parallel sections in order. Mix circles with sharp rectangles and keep the rectangles aligned. Pick one spline sketch under **Guide Rail**. The easiest connection runs from a side midpoint to the corresponding point on the circle. For example, match the right edge midpoint to the rightmost point of the circle. Each side maps to a 90° arc centered on its outward normal. For an off-center connection use the same fraction of the rectangle side and the arc’s straight chord, then project outward to the rim.

Recreate a [Fornax](../Examples/collections/flow.md#53-fornax-intake-bank) runner with a 48 × 34 mm rectangle centered at the XY origin and a Ø30 mm circle centered at (36, 0) mm on a parallel plane 90 mm above it. On XZ, join (24, 0) to (51, 90) using controls (57, 30) and (18, 60). Select **Hollow Loft** and enter 1.5 mm. MacCad insets both end profiles and blends the inner wall along the same route. Inspect the changing wall in Section.

For the [Sculptor Jet Ring](../Examples/collections/surface.md#90-sculptor-jet-ring), begin and end at Ø24 mm circles centered on X = 42 mm, Y = 0 at Z = 0 and 120 mm. Insert two 16 mm × `vane_width` rectangles centered at (64, 0) on Z = 40 and 80 mm. In XZ draw a cubic spline from (54, 0) to (54, 120), with controls at (81, 40) and (81, 80). It meets both right edge midpoints at X = 72 mm. Use a 2 mm wall and repeat the hollow vane eight times around Z.

### Control a sharp transition with paired guides

Draw two splines connecting the opposite side midpoints of a sharp rectangle to the ends of the corresponding circle diameter. Use one guide sketch, matching control heights and parallel section planes. The separation of the splines controls the outside span. MacCad blends the other axis from the flat sides to circular quarters. With **Hollow Loft**, the opening is inset at both ends and follows the varying span. Inspect the blended wall between the ends in Section.

In [Hadar](../Examples/collections/surface.md#76-hadar-air-scoop), a 108 × 42 mm rectangular intake feeds a Ø40 mm outlet. Change `mid_width` to widen the middle from 44 to 100 mm. Both edges move 28 mm from their original positions. The section stays centered at X = 18 mm.

### Guide a rounded rectangle to a circle

Use **Model → Loft** with two parallel sections in either order. For a simple guide, join the midpoint of a straight side of the rounded rectangle to the circle point facing the same direction. For a corner guide, use a point on a rounded corner and the point at the same angle on the circle. The four straight sides taper to points. Every intermediate section parallel to the ends retains four circular corner arcs.

To try one [Draco](../Examples/collections/surface.md#59-draco-bellmouth-array) duct, draw a Ø18 mm circle centered at (52, 0) on XY. At Z = 84 mm center a 30 × 22 mm rounded rectangle with 6 mm corner radii at (74, 0). On XZ, draw a cubic spline from (61, 0) to (89, 84) with controls near (94.333, 28) and (103.667, 56). Select that sketch as **Guide Rail**. Set **Hollow Loft** to 2 mm. The XY section at Z = 42 mm has a 24 × 20 mm outside profile with 7.5 mm corner radii.

### Flatten a duct between round ports

One guide can carry a hollow passage through two to eight rounded rectangles and circles. Use aligned profiles. Connect the straight side midpoints to the corresponding circle points or follow matching angles on the corner arcs.

In [Reticulum](../Examples/collections/cooling.md#88-reticulum-ribbon-cooler), each end is a 24 mm diameter circle centered at the origin of its YZ sketch. Put the ends at X = 0 and 120 mm. Add the following two rounded rectangles, centered at Y = 0. All dimensions are in millimeters.

| X | Center Z | Width | Height | Corner radius |
| ---: | ---: | ---: | ---: | ---: |
| 40 | 20 | ribbon_width | 20 | 5 |
| 80 | 22 | ribbon_width | 16 | 4 |

Draw the upper guide on XZ through (0, 12) and (120, 12), with controls at (40, 39) and (80, 39). The guide touches both rounded tops at Z = 30 mm. Use a 2 mm hollow wall. At X = 60 mm the outside height is 18 mm and the top reaches Z = 32.25 mm at either width.

### Control a rounded transition with paired guides

Join opposite straight-side midpoints to the matching ends of a circle diameter. Draw both splines in one sketch and match the heights of their controls. The distance between the guides controls the section width or depth. The perpendicular dimension and corner radius interpolate between the ends. Leave room for the straight sides until they shrink to points at the circle.

In [Cetus](../Examples/collections/flow.md#75-cetus-twin-intake), the 40 × 48 mm ports have 7 mm corners. The outlet diameter is 34 mm. Halfway up, the outside depth is 41 mm and the outside corners have a 12 mm radius. Changing `mid_width` changes only the width there. Try a **64 mm** width, then inspect the inside corners at **Z = 48 mm**. Their radius stays at 10 mm.

### Straight transitions and hollow sections

For a **polygon loft** with unequal sides, use matching parallel sides on every plane. Convex outlines with unequal sides support up to 16 edges, straight transitions and one guide. Keep every edge of the inside opening at least 0.001 mm long. Regular polygons, [trapezoids and other profiles with two parallel flats](#guide-a-trapezoid-with-two-splines) and [rectangles with clipped corners](#vary-the-width-of-a-clipped-rectangle) can also use paired guides. The Polygon tool creates 3–16 sides. Loft also accepts regular outlines drawn with up to 32 straight sides. Aligned squares follow the rectangle rules. [Twisted squares](#twist-a-polygon-loft) follow the regular polygon rules. An eight-sided polygon uses eight straight lines, while a rounded rectangle uses lines and arcs.

Try an offset hexagonal duct. Draw two **Flat bottom** hexagons on parallel planes 30 mm apart with radii of 16 and 10 mm. Offset the smaller center by 5 mm. Loft both sketches and set **Hollow Loft** to 1.5 mm. **Section** shows the opening and six flat walls. Edit either sketch radius to resize the duct.

Turn on **Hollow Loft** for an open transition or duct. Enter a **Wall Thickness** or a named length parameter. The thickness is measured inward in each sketch plane. For rounded sections, the inset also reduces the inside corner radius. If an opening or inside corner collapses, the inspector identifies that section and keeps the last valid preview while you adjust the thickness.

Use **Inspect Section** on the highlighted station to frame its source sketch face-on and trace its outline over the previous preview. **Look at Section** does the same for the focused sketch. **Hide Outline** clears the trace. Use the viewport’s **Fit** to frame the full solid again.

## Sweep a solid, tube, or duct

1. Draw an open route or closed loop from lines, arcs, or splines. Select the path sketch and choose **Sketch Normal to Path**. Pick the first segment and its **Start** or **End**, then choose **Open Sketch**. Draw one circle, rectangle, rounded rectangle or convex polygon centered at the sketch origin and finish the sketch. Leave room around the inside of each bend. Use a circle for a full turn, or an arc for any smaller bend that leaves the end faces distinct.
2. Choose **Model → Sweep**. A section created with **Sketch Normal to Path** fills in its path and starting segment. For other section sketches, choose the **Path sketch** and **Start segment**. **Connected Path** traces up to 16 tangent segments and identifies a closed loop. **Look at Section** faces the cross-section at the start.
3. Choose **New Body** for a separate solid, **Join** to add material along the route, or **Cut** to mill a groove or channel. For Join and Cut, choose the **Target** body by name or pick it in the viewport. The preview reports the added or removed volume. Apply keeps the target's identity, and the result follows edits to both sketches.
4. For a hollow section, turn on **Hollow tube** or **Hollow duct** and enter a wall thickness or named length parameter. A rounded duct also needs room for its inside corner radius. An open route has open ends. A closed route has a continuous enclosed passage that you can inspect in **Section** view. Use **Retrace** in **Edit Feature** to include newly connected segments.

### Sweep around a half turn or longer bend

Sketch a single arc for the entire bend. Use a 180° turn for a U-shaped return or a 270° turn to wrap a pipe around three sides of a housing. Sweep accepts either direction. For a full turn, sketch a circle. For a straight inlet or outlet, make the line tangent at the joint and use **Connected Path**.

Keep the outside of the section clear of the center of curvature. On a long bend, also check that the outlet clears the inlet and that the end faces stay distinct along the inside wall. For an open tube, turn on **Hollow tube** in Sweep. The separate [Shell](#open-a-curved-elbow) operation for opening the side of an existing hollow bend still requires a turn under 180°.

In [Elnath Cooling Plate](../Examples/collections/cooling.md#155-elnath-cooling-plate) each pipe follows one 300° arc. Its section starts partway along the path, so moving the starting position trims the inlet while leaving the far end in place. See [Sweep through MCP](mcp.md#sweep-a-section-along-a-route).

### Choose which side of the sweep section grows

Turn on **Hollow tube** or **Hollow duct**, enter the total thickness, and choose **Wall Side**.

| Wall Side | What the sketch defines | Result for a Ø20 mm circle with a 2 mm wall |
| --- | --- | --- |
| Inward | Outside surface | Ø20 mm outside, Ø16 mm bore |
| Centered | Middle of the wall | Ø22 mm outside, Ø18 mm bore |
| Outward | Inside surface | Ø24 mm outside, Ø20 mm bore |

Inward is the default for existing sweeps. The same choices apply to rectangular, rounded and convex polygonal ducts. Check the live inside and outside dimensions or shortest polygon edges. Preview the entire route, since a wider tube may run out of room around a bend.

[Aries Return Bend](../Examples/collections/surface.md#146-aries-return-bend) uses all three placements along concentric return paths. Change one wall thickness to see the two gaps narrow together. The [MCP guide](mcp.md#sweep-a-section-along-a-route) covers the same wall settings.

### Sweep a polygonal tube

Draw one convex loop of 3 to 16 straight sides. Every corner must turn outward. Place the average of the corner coordinates on the path endpoint. For a trapezoid, put the midpoint between its two parallel edge centers on the path. An inward wall offsets each side toward the center by the wall thickness. Leave at least 0.001 mm on every inside edge.

In [Izar](../Examples/collections/flow.md#115-izar-radial-diffuser) the trapezoid has parallel sides 21 and 11 mm tall, spaced 10 mm apart. Its inclined roof follows a 75° arc. Increasing `duct_wall` from 1.25 to 2.75 mm narrows the passage between the upright walls from 7.5 to 4.5 mm.

For equal sides, use **Regular Polygon**. The orientation of the flats comes from the sketch. For a hollow duct, MacCad measures the wall at right angles to each flat. With an inward wall, an even-sided polygon loses twice the wall thickness across opposing flats. Keep the inward offset below the center-to-flat distance and allow enough room for the widest outside corner on a bend.

Try [Corona](../Examples/collections/cooling.md#108-corona-tube-bank). Change `tube_wall` to 3 mm and use **Front** to compare the hexagonal and octagonal openings. The outside still measures 14 mm across the flats. The opening measures 8 mm.

If a section loses its endpoint, select it in the navigator and choose **Replace Reference**. Pick another earlier path segment, then use **Open Sketch** and **Finish Sketch** to keep the existing section geometry on the new plane.

In a path-normal sketch, **Dimensioned Rectangle** and **Rounded Rectangle** default to **Center** at the origin. Bind width, height, and corner radius to their own parameters. Resizing keeps the section on the route.

On a line, arc, or spline, choose **From Start** or **From End** in **Position** to place the sketch a measured distance along the curve. Enter a length or named length expression that leaves at least 0.001 mm of curve on each side of the station. Use **Edit Path Position** on the feature to change it later. **Single Segment** sweeps from the station to the opposite endpoint. **Connected Path** follows the rest of an open route or returns to the station around a complete closed loop. The Sweep inspector shows whether the route is closed. If a source edit breaks a saved loop, use **Retrace** after repairing the path or choose the new route explicitly.

If a Connected Path loses one curve, open the Sweep with **Replace Reference**. In the ordered route, use **Replace** on that row and choose an unused path curve by name or with **Pick in Viewport**. The other route positions keep their curves and order. Replacing the section sketch also keeps the saved route. Preview the replacement to check the section and joins, then Apply. Use **Retrace** when you want MacCad to follow a different connected route from its start.

For a circular route, draw one circle and choose **Sketch Normal to Path**. In **Position**, choose a quarter-turn preset or **Custom**. Enter a signed angle from −360° to 360° or a named angle expression. Positive angles run counterclockwise from the path sketch’s local +X axis. The section follows the circle as its center and radius change. Use **Edit Path Position** on the section sketch to change its bearing. In **Sweep**, the circle uses the entire loop automatically.

Drag the station distance, custom angle, or its arrows to move the section guide. A linked value retains its expression with the drag's net adjustment. Drag back to the starting value to restore the original expression.

## Select edges for finishing

- If Fillet or Chamfer needs more edges from a tangent contour, Preview marks the missing edges in the list. Choose **Add Tangent Edges** to add the exact continuation to your selection, then review the preview before applying.
- For a constant-radius Fillet or any Chamfer, choose **Add Face Edges → Outer Perimeter** to select a planar face’s outer edges in one step. **All Boundary Loops** also includes hole rims and other openings. Click the face in the viewport or choose it by name. MacCad adds the edges to your current selection so you can review or remove individual edges before Preview.
- After Preview, **Add Face Edges** shows the input solid while you pick. Escape restores the preview. If the added edges and current dimensions cannot produce a finish, the last valid result stays visible and **Apply** stays disabled until you adjust the selection or dimensions.

## Trace dependencies

Select a feature, a solid, or a curve in an open saved sketch and choose **Model → Dependency Inspector…**. You can also search for **Dependency Inspector** in Command Search, or choose **Trace Dependencies…** in the feature’s **References**, the body inspector, or a committed parameter’s **Uses**.

Choose **Inputs** to trace the sketches, parameters, or earlier features that feed the selection. Choose **Affected Outputs** to see the features, bodies, drawings, or assembly links that use it. Rows show the relationship and shortest path through the feature history. Click an item to trace from it, then use the back and forward buttons to return to earlier selections. **Show in Workspace** opens an available feature, body, or parameter in its regular inspector.

The panel follows committed history. A body’s inputs start at its latest authored writer. Missing, suppressed, and consumed items remain visible so broken references can be investigated. Browsing leaves the model and its Undo history intact.

## Compare a feature’s before and after

Pause over a modeling feature in the navigator or viewport history trail. The comparison shows the solids just before and after that step at the same scale and reports the exact volume change. For a closer look, right-click the feature and choose **Compare Before and After…**. Press Escape to close the comparison.

The views use the current parameters and the feature's position in history. Later steps and the current assembly pose are omitted. If the step failed or is suppressed, the comparison explains its status.

## Edit feature history and repair references

- Applying an unchanged preview closes the editor and keeps the existing revision and Redo history. This includes returning a linked dimension to its starting expression before applying.
- If an edit, suppression, or deletion affects later features, use **Current** and **Proposed** to compare the geometry. The review lists the affected features and reasons. Choose **Back to Sketch**, **Back to Command**, or **Back to Parameters** to revise an open draft, **Keep Edit** to commit, or **Cancel Change** to discard it.
- If a proposed edit leaves a failed solid profile, choose **Fit Profile Issue** on its row. MacCad switches to **Proposed**, reveals the input sketch, and frames the flagged curves. Switch back to **Current** to compare the solid. The sketch highlight returns when you switch to **Proposed** until you fit another result. **Back to Sketch** carries the highlights into the draft when it contains those curves.
- Expand **References** in a feature inspector to follow its sketch, target, tool or support, or to open a feature that uses its result. A missing producer is shown as **Deleted feature**. In a body inspector, **Latest feature** opens the feature that produced the active body version.
- Use **Replace Reference** on a blocked face sketch or Hole. Choose an earlier body and pick a planar face in the viewport or inspector. **Fit References** frames both guides. **Look at Face** faces the chosen support. A face sketch can also move to a datum. Choose **Preview Repair** to rebuild the affected solids, then **Apply Repair** to keep the replacement in one Undo step. If a projected edge or constraint also needs repair, choose **Edit Sketch**.
- Use **Replace Reference** on a blocked Fillet or Chamfer. Inspect a candidate with the scope button in the edge list or Option-click it in the viewport. MacCad highlights it and shows its exact length and centroid. Use **Fit Edge** to frame it, then **Use as Replacement** to fill the active slot. Preview and apply the repair as one edit.
- When a chain of features is blocked, use **Why Blocked** to follow the affected input to an earlier feature. The trail can lead to a suppressed sketch or the operation that consumed a required body version. **Downstream Features** shows the direct causes you would get by keeping a proposed edit, including a new cause for an already blocked feature.
- Select a feature and choose **Move in History…** to change its position. The destination list respects its inputs and dependents. **Preview Move** lets you compare Current and Proposed. The affected features show which operation now consumes the body, which features recover, and which become blocked. Apply the move as one undoable edit.
- Select a feature and choose **Insert Before…** to sketch or model using the part at that point in history. **Continue Body History** passes an updated body to its next consuming feature. Use **Fit Continued Geometry** to frame that feature in Current and Proposed before committing the insertion. A rigid Move / Rotate carries the original edge and face references with the body.
- When a body shows its last valid geometry after a failed operation, the navigator shows **Upstream of** with the feature name. Click the label to open that feature’s inspector.

Dashed magenta marks the original face or edge when its exact reference can be found in the current model or either of the two nearest Undo steps. Solid cyan marks the replacement. A reopened file with a lost reference may only show the replacement. **Back to References** returns from the face repair preview and lets you change the choice.

**Replace Reference** keeps the edge slots of a Fillet or Chamfer. Pick replacements in order or choose the slot to repair. If you change the target body, the slots stay visible so you can assign edges on the new target.

## Start a stepped shaft or bearing cartridge

Choose **File → New from Template → Stepped Shaft** to turn a hollow shaft from a single XZ profile. The tapered nose lies to the left of the bearing seat. The journal starts at X = 0 and the drive end extends along +X. Each shoulder, relief and bore edge belongs to the editable sketch.

1. In **Model → Parameters…**, change `journal_diameter` from **40 mm** to **46 mm** and `journal_length` from **40 mm** to **48 mm**. Choose **Preview**. The nose stays at X = −48 mm and the drive end moves from X = 80 mm to X = 88 mm.
2. Change `bore_diameter` from **16 mm** to **20 mm** and choose **Apply**. Use Section along the shaft axis to inspect the through-bore. Adjust `taper_length`, `relief_depth` or `drive_length` separately.
3. Open **File → New from Template → Bearing Cartridge** for the same shaft inside a cutaway housing. Change the journal diameter again. The inner race, 16 rollers, cage pins and outer race move radially with the journal. Set `coverage` from **240°** to **360°** to close the outer race and housing.

`seat_clearance` is the radial gap between the shaft and inner race. `running_gap` sets the radial gap on **each** side of a roller. Try **0.08 mm** and **0.06 mm** respectively, then [measure the clearances](inspection-and-exchange.md#choose-a-clearance-check). The template models nominal geometry. Check dimensions and interference after edits, especially when changing `roller_diameter` or the pattern counts.

You can also [create these templates from MCP](mcp.md#start-from-a-part-template).

## Fit a seal, retaining ring and locknut

Choose **File → New from Template → Shaft Hardware**. In Section, cut along the X axis to see the rubber lip, bronze carrier and circular envelope of the garter spring. The red ring sits in the drive-end groove next to the brass locknut blank.

1. In **Model → Parameters…**, change `drive_length` from **40 mm** to **56 mm**. Choose **Preview**. The ring, groove and locknut move 16 mm toward +X. The seal stays at the journal shoulder.
2. Increase `ring_gap` from **32°** to **48°** to open the split in the ring. Change `slot_width` from **6 mm** to **7 mm** to widen all six spanner slots. Choose **Apply**.
3. Try `journal_diameter` at **46 mm**. The hardware follows the larger drive end. Measure the shaft against each part to check the default radial gaps of **0.08 mm** at the seal lip, **0.06 mm** at the ring and **0.10 mm** at the nut.

The `seal_clearance`, `ring_clearance` and `nut_clearance` parameters model gaps for inspection. The locknut starts as an unthreaded blank, and the spring envelope shows the space it occupies. The model does not simulate elastic preload or sealing.

## Drive a change gear train

Choose **File → New from Template → Change Gear Train** and look down from **Top**. Three spur gears sit on parallel shafts. The red marks start at twelve o’clock. Each wheel has six web holes, so you can follow the plate and its teeth through a change of angle.

1. Open **Model → Parameters…** and change `input_angle` from **0°** to **90°**. Choose **Preview**. The 20-tooth input turns 90° counterclockwise. The 30-tooth idler turns 60° clockwise and the 40-tooth output turns 45° counterclockwise. Choose **Apply**.
2. Change `gear_module` from **2 mm** to **2.5 mm**. The centers move from **50 mm** and **70 mm** apart to **62.5 mm** and **87.5 mm**. Both meshes keep the same gear ratio. Change `face_width` to adjust all three wheels together.
3. With the input still at **90°**, change `output_teeth` to **30**. The output mark now sits 60° counterclockwise from twelve o’clock. Change `idler_teeth` to **31** and watch the centers adjust while the output mark keeps its angle.

The template uses [native spur gears](#build-a-spur-gear) and formula-driven placements. The idler turns by `-input_angle * input_teeth / idler_teeth`. The output turns by `input_angle * input_teeth / output_teeth`. Keep the three angles within ±360° and use 18–60 teeth at the default 20° pressure angle. Use [clearance checks](inspection-and-exchange.md#choose-a-clearance-check) after changing a ratio. Each preview shows a single position.

## Turn a precision shaft

Choose **File → New from Template → Precision Shaft**. The steel shaft runs along X. Its left end has a tapered nose. The right end carries a bearing seat, a split brass snap ring and a modeled right-hand drive thread.

1. In **Model → Parameters…**, change `seat_length` from **24 mm** to **30 mm**. Preview the extra 6 mm between the shoulder and the snap groove. The groove, ring and threaded end move together. The first millimeter at the shoulder is an undercut controlled by `seat_relief`.
2. Set `groove_depth` to **2 mm** and inspect a longitudinal section. The split ring follows the groove floor. The default `ring_clearance` leaves **0.1 mm** radially and at each side of the groove. Change `groove_width` to change the ring width as well.
3. Increase `runout_width` from **3 mm** to **4 mm** and reduce `thread_diameter` to **30 mm**. Apply the edit. The thread moves 1 mm farther right, ending at X = **64.2 mm**. The undercut radius follows the thread radius minus `runout_depth`. The Thread feature reserves two pitches of the drive land for entry and exit.
4. Open **Product Configurations** with Command-K. Compare **Taper 1:10** and **Taper 7:24**. Apply **Taper 7:24** to steepen just the nose. The edited seat, ring, runout and thread stay in place.

The four presets set the change in **diameter** per unit of axial length. Choose **1:10**, **1:20**, **1:50** or **7:24**, or enter a custom `taper_ratio`. A 40 mm long taper at 1:10 runs from Ø46 mm at the base to Ø42 mm at the tip. The presets supply the slope only. Set the lengths, diameters and tolerances for the mating component separately.

## Make a knurled grip

Choose **File → New from Template → Straight Knurl** or **Diamond Knurl**. Each grip has a through bore, a turned hub and two end collars. The grip begins at Z = 0. The geometry stays visible in sections and solid exports.

- **Straight Knurl** uses a patterned V cut. Change `flutes` from **48** to **54** in **Model → Parameters…**. The grooves get closer and narrower. The cut tracks the pitch of the new pattern.
- **Diamond Knurl** joins five rows of 20 drafted teeth to the turned blank. Alternate rows shift by half a pitch. Reduce `knurl_height` from **2.4 mm** to **2 mm** to flatten the teeth and widen their tops. Increasing `flank_draft` narrows the tops. Keep enough material at the tip for a flat face.

In either template set `grip_length` to **24 mm** and `root_diameter` to **34 mm**. The hub ends at Z = **31 mm**, and the **12 mm** bore stays fixed. The diamond array stretches with the grip. Change `bore_diameter` to fit another shaft. A section across the middle shows one connected solid.

## Import the Monarch mechanical parts

Build a machine from eight editable library entries in [Monarch Mechanical Parts.maccadlib](../Examples/Monarch%20Mechanical%20Parts.maccadlib). The pack includes **Precision Shaft** with its snap ring, **Roller bearing** with 36 solids, **Lip seal and carrier**, **Retaining ring**, **Slotted locknut blank**, **Input pinion**, **Straight Knurl** and **Diamond Knurl**.

1. Open a blank document and choose **File → Part Library…**. In **Library Pack → Import Library Pack…**, choose the pack from **Examples**. Review the eight names and choose **Apply Import**. Importing again creates additional copies.
2. Select **Diamond Knurl**. Confirm the destination, choose **Insert at Origin**, then **Apply**.
3. In **Model → Parameters…**, set `grip_length` to **24 mm**. Preview and apply. The inserted hub ends at Z = **31 mm** and all 100 teeth follow the longer grip. The library copy keeps the original 20 mm grip.

To save an edited diamond grip for reuse, choose **File → Save Component to Part Library…** with its component active. This preserves the seed solids and arrays used by the joins. See [Part Library](#keep-a-reusable-part-library) for placement and backup options.
