# Inspection and file exchange

[MacCad README](../README.md)

[Blueprint detail](#inspect-small-features-in-blueprint) · [Section properties](#blueprint-and-section) · [Exploded views](#exploded-views) · [Structural study](#solve-a-static-load) · [Measurements](#measure-and-check-interference) · [Clearance groups](#compare-groups-of-bodies) · [Studio presentations](#illustrate-and-present-a-bearing) · [Studio lighting](#reflections-and-shadows) · [Image framing](#frame-a-studio-image) · [STEP, STL and 3MF](#open-export-and-recover-files)

## Inspect the same part three ways

Open a [copy of Solstice R9](../Examples/collections/mechanisms.md#20-solstice-r9). Use **Saved Views** for the camera. In the [adaptive workspace](getting-started.md#navigate-the-adaptive-workspace), use **Inspect** for Blueprint, Section and Measure. Choose **Model** in the inspection toolbar to close Blueprint and Section.

1. Recall **10 · Brass and cobalt** to see the assembled engine in [Photo Studio](#photo-studio). Recall **07 · Radial spread** and choose **View → Show Exploded View** to separate the cylinders from the pistons.
2. Choose **Return to Assembled**, switch to **Model** and recall **11 · Cross section**. Open **Inspect → Section**, set **XY** at **Z = 0 mm** and keep the negative Z side. Turn on **Inspect → Blueprint** and drag the divider to the middle.
3. To check the pipe walls, close Section and Blueprint. In **Model → Parameters…**, change `tube_wall` from **1.4 to 1.8 mm**, preview and apply. Make a new **XY** section at **Z = −40 mm**. Zoom in on a straight run. Look for a 12.4 mm bore inside the unchanged 16 mm outside diameter.

[![Solstice in split Blueprint with the intact engine on the left and a section through the pistons at Z = 0 on the right](screenshots/solstice-blueprint-section.png)](screenshots/solstice-blueprint-section.png)

## Navigate the viewport

In Solid, drag with or without Space held, or swipe with two fingers to orbit. Shift-drag or right-drag pans in either workspace. A middle-button drag also pans in Solid. In Sketch, Space-drag and two-finger scrolling also pan. Pinch or use the mouse wheel to zoom around the pointer. Pick a face of the orientation cube for a standard view. Use **Projection** to transition between orthographic and perspective around the current view center. **Command-0** fits the visible workspace. **View → Fit Selection** (**Shift-Command-0**) frames selected curves and points in Sketch, or the selected sketch, body, or subshape in Solid. A single sketch point is centered at the current zoom. In a single-pane Section, Fit Selection frames the portion kept by the cut.

**Views → Adaptive Detail** is on by default in each window. Open [Saros Orrery](../Examples/collections/clocks.md#214-saros-orrery) in Model, fit the assembly and drag to orbit. MacCad can draw lighter meshes for dense curved parts during a camera move. Stop dragging to restore detail. On a small model, zoom in on a fillet and pause to let MacCad refine the curve. Turn the option off to keep the standard Model mesh at every zoom level.

Temporary motion meshes never replace the geometry used for picking, measuring or exporting. Section, Blueprint and Photo Studio keep their own rendering settings. The toggle lasts for the window and leaves the saved document unchanged.

In Solid, fitting a sketch spline uses the bounds of the curve itself. Section fits the surviving curve, including where it crosses the cutting plane.

Use **View → Focus Mode** (Shift-Command-F) to hide the sidebar, feature trail and floating view controls. Orbit, pan, zoom and Fit still work. Use the same shortcut or **Exit Focus Mode** to return. Starting an edit brings back the controls it needs.

## Save a camera view

Frame the solid, then choose **Saved Views → Save Current View…** in the toolbar. In a compact window, open **Views → Saved Views**. You can also open **View → Saved Views…** or find **Saved Views** with Command-K. Name the view and save the MacCad document. Up to 20 views retain their orbit angle, pan, zoom, and orthographic or perspective projection.

In Photo Studio, choose **Saved Views** in the toolbar or **Views → Saved Views** in a narrow window to save the camera together with its lighting, backdrop, finish, reflections, ray tracing, reflection depth, exposure, shadow, ambient occlusion, color bounce, edges, HD framing and transparent PNG setting. A camera aperture icon identifies these views. Recalling one opens Studio when solids are visible. Updating the view from Model replaces it with a camera-only view. The cut plane, body visibility and exploded layout remain separate. Older MacCad versions may reject documents containing saved Studio settings or newer material names.

Click a saved name to recall its camera immediately. The row menu can rename it, update it from the current camera, or delete it. These changes are undoable. Recalling a view leaves body visibility, Blueprint, and Section controls as set.

## Find commands and control visibility

- Press **Command-K** to find commands for the current workspace. The palette lists up to five recent available commands first. Choose a suggestion such as **Measure** or **Motion** to filter the list. Clear the search to see the suggestions again. Search for **Blueprint**, **Section**, **Focus Mode** or **Photo Studio** to toggle that view. Search by name, by terms such as “bevel” and “drill,” or with a quick-insert phrase such as `add fillet`. For **Hole**, **Sketch on Face** and **Engrave Text**, the hint **Pick a flat face next** means you can press Return and [choose a face on the model](solid-modeling.md#drill-a-hole-or-bolt-circle). An unavailable exact match shows what it needs and keeps the palette open when you press Return. Use the arrow keys to select another available result.
- The feature trail opens contributing features in the inspector and reveals the corresponding row in the navigator. The trail starts collapsed in narrow viewports. Click its lower-right button or press Tab with the viewport focused to expand it. Keyboard focus shows the full feature name above the trail.
- Use **View → Show Tangent Edges** to show smooth joins on fillets and sweeps. The viewport shows those joins automatically when a tool asks you to pick an edge. Periodic surface seams stay hidden.
- Press **Command-F** to filter by feature or body name, feature type, state, component, finish or saved exploded group. Choose **Active Component** to narrow the search to that component. Typing a query leaves selection and viewport visibility in place.
- Open [Riverton Lathe Spindle](../Examples/199%20Riverton%20Lathe%20Spindle.maccad) and search for `front roller pair`. Click **Isolate 78** to frame the bearings. Search for `keyed pulley` and isolate again to move to the drive end. **Exit** restores the original camera. Clearing the search restores the full list and keeps isolation in place. The body count includes hidden matches, while **Isolate** respects saved visibility, temporary hides and hidden components.
- Choose **By Assembly** above the body list after importing a STEP assembly. Expand or collapse source assemblies and subassemblies, search by branch name, or use the scope button beside a group to isolate its visible bodies. Repeated imports stay in separate groups. Older packages show numbered groups where source names were unavailable.
- Use the eye menu beside **Bodies** to show or hide all bodies, or only the bodies matching the navigator filter. In **By Assembly**, use a group’s eye menu to change its descendants. With a filter, the group menu affects only matching descendants. Picks on unchanged bodies stay selected while those bodies remain visible. Each visibility action is one undo step and is saved with the part.
- Select a visible body and choose **Isolate** in its inspector or **View → Isolate Selection** to inspect it on its own. **Exit Isolation** restores the previous framing. Isolation affects the viewport only and pauses while a modeling or sketch editor is open. **All Visible** export uses the document’s saved visibility.

## Blueprint and Section

![Denebola in a split view with the cut plane in the inspector and both view toggles active](screenshots/workspace-inspect.png)

Open **Inspect** in the title bar. Turn on **Section**, position the cut, then turn on **Blueprint** to see the cut beside the shaded model. Toggle either option independently, or choose **Model** to close both. The same toggles are available under **Views** in the Solid toolbar.

- Choose **Inspect → Blueprint** in the title bar, or pull inward with two fingers from the right edge, to compare shaded geometry with orthographic, depth-tested Blueprint linework. A checkmark shows the comparison is active. Both panes share orientation and focus-plane scale. The shaded pane follows the **Projection** setting. Blueprint traces the visible outline of smooth parts and openings as you orbit. Select a Hole or Fillet to see its dimension beside the opening or blend. Select Draft Faces or a tapered Extrude or Cut to see the angle on a visible wall. The angle also appears during Preview and follows the wall through Move / Rotate and later operations that preserve it. With the viewport focused, **Tab** toggles the feature trail.
- Blueprint uses stronger silhouettes and finer interior strokes to distinguish the outside profile from details such as countersink rims and slot walls. Stroke widths stay constant as you zoom. At close zoom, curved surfaces and their edge lines refine together once the view settles.
- With **Blueprint** open, click a circular rim, trimmed arc, or cylindrical wall to show its exact diameter beside the selected geometry. At close zoom, picks and leaders follow the displayed rim or wall as it refines. Hide a covering body to select the geometry behind it. The diameter uses the current document units.
- To inspect an authored Hole on a mirrored or patterned **New Body** copy, select the copy and choose **View → Isolate Selection**. Select the original Hole in the navigator. Blueprint places the callout on the copy’s verified rim.
- For **Join Source**, select the original Hole in the navigator. As the view changes, Blueprint can place its callout on a visible rim from the original or a verified copy. The copy’s callout names its placement and shows the reversed angular step and sweep for a reflected bolt circle. If later machining changes one set of holes, the callout can still follow another verified set. Use **Callouts → Pin Selected Callout** to keep the annotation when you clear the selection.
- After **Split Body**, select or pin the original Hole. Blueprint follows a verified opening on either visible half and reports the count for the half it labels. A bisected hole cannot anchor that callout. Pan or move the divider to bring an intact opening into view.
- Select the original Draft Faces, tapered Extrude or Cut, Fillet, or Chamfer to inspect a visible face. Blueprint can follow the callout to a surviving face on either side of **Split Body**, or onto a mirror or pattern copy when the face still has a unique model reference. If a copy is scaled, its fillet radii and chamfer distances use that copy’s scale. When the relevant faces are covered, clipped, or removed, the callout waits until an identifiable face is visible.
- Choose **Callouts → Pin Selected Callout** to keep a diameter, hole pattern, finish, or draft angle visible when you select something else. Pins follow visible, verified geometry in the current document window. Use **Remove Pin** or **Clear Callout Pins** in the same menu.
- Callouts stay clear of each other, the feature trail, viewport controls, and overall dimension captions. Pinned leaders route around the active callout’s leader. If a rim has no clear leader placement, pan it into view or collapse the feature trail to make room.
- Choose **Dimensions** in Blueprint to read the world-axis bounds of a selected visible body or of all visible bodies. Use **Fit Dimensions in Blueprint** to see extension lines in a standard view such as Top or Front. Clipped views show the exact values in a compact readout, and Isometric shows all three axes. Dimensions resume when Section closes.
- Choose **Inspect → Section** to look inside a solid. When browsing, the section controls appear in the inspector. In a narrow window, choose **Inspector** above the navigator. In the inspection toolbar, turn **Blueprint** and **Section** on or off independently. **Done** closes the section. **Model** closes both views. During a modeling edit the controls move back into the viewport so you can continue editing. Select the XY, XZ, or YZ plane and drag its position slider or enter an exact offset. For a rotated part, select a planar face, open **Section**, and choose **Align to Selected Face**. Enter a positive **Depth from face** to move the cut inward. The plane stays at its chosen position if you change the selection. When the field rounds the value, Section shows the difference. Choose **Use Shown** to move the plane to the displayed value. Flip the kept side or use **Look at Section** for a straight-on view. Expand **Body areas** to compare each body’s area and perimeter, highlight a cut, or frame it with **Look at Cut**. With the divider enabled, the uncut part stays visible on the left.
- **Perimeter** measures the section boundary, including internal openings and separate pieces. MacCad adds the bodies individually, so touching or overlapping parts can each contribute length. If an edge cannot be measured, the section and area remain available and the affected perimeter is marked **Unavailable**. Try the [countersunk flange](../Examples/collections/start.md#measure-the-countersinks-on-example-03).
- Expand **Area centroid** to find the world X, Y and Z coordinates of the center of the cut material. Openings subtract area, so the center can lie in a hole or between pieces. Each body contributes in proportion to its cut area, including any overlap. Select a row under **Body areas** for that body’s centroid. Click the row again for the entire section. Try [moving a bore across First Plate](../Examples/collections/start.md#find-the-section-centroid-on-example-01).
- Expand **Second moments of area** for the minimum and maximum moments about perpendicular axes through the cut centroid. **Polar** is their sum about the plane normal. The numbers describe how far the material lies from each axis. They use length to the fourth power, such as mm⁴ or in⁴. For a group, each body contributes its own moments plus the effect of its distance from the common centroid. Overlapping material counts once per body. Select a row under **Body areas** to isolate one cut. Try [comparing the two Antares layouts](../Examples/collections/flow.md#compare-the-two-layouts-at-mid-height).
- Under **Second moments of area**, enable **Show principal axes** to overlay the minimum (solid cyan) and maximum (dashed gold) directions in the viewport and PNG. The lines intersect at the area centroid and show orientation only. View the cut head-on to see the right angle. A circular cut or another cut with equal moments has no unique pair of axes. Try the [Antares comparison](../Examples/collections/flow.md#watch-the-principal-axes-turn).
- Under **Area centroid**, turn on **Mark in view and PNG** to place a cyan target at that point. Select a body under **Body areas** to move the marker to its own cut. In split Blueprint view the marker appears only on the section side. Viewport PNG exports include it while enabled. Closing Section clears the marker.
- In a narrow Solid viewport, the Blueprint toolbar wraps to keep its controls available. Scroll inside the Section panel to reach its lower controls in a short window.

![Split viewport showing a shaded flange on the left and its hatched section with the cutting plane controls on the right](screenshots/section-view.jpg)

### Inspect small features in Blueprint

1. Open the [Steel Bolt-Circle Flange](../Examples/03%20Steel%20Bolt-Circle%20Flange.maccad), choose **Top**, and turn on **Inspect → Blueprint**. Zoom over a hole on the right. The Ø8 mm countersink and Ø4 mm bore should stay distinct. Click the outer rim and orbit slightly to follow its diameter leader.
2. In the [Rounded Aluminum Enclosure](../Examples/04%20Rounded%20Aluminum%20Enclosure.maccad), zoom over a corner. Look for a clear strip of material between the two curved edges. Turn on **View → Show Tangent Edges** to see the lighter joins where straight walls meet the curved corner.
3. Try **File → Export Viewport PNG…** at **3840 × 2160**. Inspect the image at actual size. Fine lines use antialiased strokes in the large export, with heavier outlines around the silhouette.

At high magnification, pause briefly after zooming so MacCad can refine the visible curves. For a large assembly, isolate the part first and exit Section. MacCad limits the extra geometry it generates and reuses it as you orbit. This affects the display mesh only. Measurements and saved solids keep their original precision.

## Exploded views

An exploded view shows how the bodies in an assembly fit together. Each group moves as a unit by a distance and direction you can edit. Use the assembled view for exact measurements, Blueprint, and Section.

1. Open **Views → Exploded View…** in Solid, or use **Edit Exploded Layout…** when the document already has a layout. Click **Add Group** (+), name the group, then check the bodies that should move together. Filter by body name and use **Add Shown** to assign the matching bodies in one step. Each body can belong to one group.
2. Choose a world axis under **Direction**, or choose **Custom** to enter X, Y, and Z components. Enter **Distance** in the document’s units. Give the group that anchors the drawing a distance of zero. Ungrouped bodies appear at their assembled positions. Choose **Fit** to frame the new spread.
3. Switch between **Assembled** and **Exploded** to check the layout. Choose **Save Layout** to record the groups as one undoable edit, then save the `.maccad` document. After reopening, choose **View → Show Exploded View** to see the saved spread or **Show Assembled View** to return to the assembly.
4. Choose **Drawing…** in the editor or **File → Exploded Assembly Drawing…**. Choose **Engineering** for white vector linework, **Patent Figure** for numbered monochrome line art, **Parts List** for item balloons or **Presentation** for a dark shaded sheet with an assembled inset. Choose **Export PDF…** to save the selected style. [Exploded assembly drawing guide](shop-drawings.md#export-an-exploded-assembly-drawing).

In the editor, choose **Exploded** and press **Play** to move from the assembled positions to the full layout in three seconds. Pause or drag the percentage slider to inspect a layer. Play resumes from that point and starts over at 100%. **Fit** frames the entire movement, even when paused halfway. The slider only moves the preview. **Save Layout** and **Drawing…** use the full distances. This animation doesn't simulate contact or check clearances.

Try the [Monarch toolroom lathe](../Examples/collections/lathe.md#204-monarch-toolroom-lathe). Pause at 50% to see how the tool post, compound and cross slide stack above the carriage. Compare with the [fully separated sheet](../Examples/drawings/monarch-presentation.pdf).

### Try Cyclone’s saved layout

Open a copy of the Cyclone Reducer and choose **View → Show Exploded View**. Its six groups run along +Z, from the stationary housing to the closure ring. Open **View → Exploded View…**, select **Closure ring**, and change its distance from **190 mm** to **220 mm**. The ring moves another 30 mm while the other groups keep their offsets. Choose **Save Layout**, then open the drawing to see the updated distance beside the ring’s leader. [Editable Cyclone model](../Examples/17%20Cyclone%20Reducer.maccad).

![Cyclone’s native Presentation sheet with six labeled exploded groups and an assembled inset](screenshots/cyclone-presentation.png)

[Engineering PDF](../Examples/drawings/cyclone-engineering.pdf) · [Presentation PDF](../Examples/drawings/cyclone-presentation.pdf)

## Solve a static load

Open a copy of **273 Maranello Grand Prix** and return to Model. The gold **DRS spar** is a rectangular 240 × 40 × 30 mm beam. Treat it as a cantilever for this exercise. You can see how the displacement increases along its length while the greatest bending stress occurs near the clamp.

[![Deformation of Maranello’s DRS spar under a 500 N downward load. The dashed outline shows the unloaded shape.](../Examples/screenshots/273-displacement.png)](../Examples/screenshots/273-displacement.png)

1. Choose **Model → Structural Study**. Type **spar** in **Filter bodies**, pick **DRS spar**, choose axis **X** and fix **Min**. MacCad clamps all nodes at the lower X end and spreads the total force across the opposite end. Directions follow the model’s world axes.
2. Set **X** and **Y** to **0 N**, **Z** to **−500 N**, material to **Aluminum** and divisions to **24**. Click **Solve**. Expect approximately **15.02 MPa** peak von Mises stress and **0.347 mm** maximum displacement. The yield factor is about **18.38** for the preset’s 276 MPa yield strength.
3. Switch to **Displacement**. Drag to orbit and move the scale slider to zero to see the original shape. **Animate load** cycles between zero and the entered load. The dashed outline stays at rest. **Full load** restores the entered force. **Export PNG** saves a full-load map at the selected angle and shape scale.
4. Change **Z** to **−1000 N** and solve again. Stress and travel double and the yield factor halves. Close the study, increase `spar_height` under **Model → Parameters** and repeat the same load. Compare the deflection of the deeper beam.

### Read the map

The arrow shows the resultant force. The cyan points mark fixed nodes. **Shape ×** magnifies displacement for display only. Stress colors show each brick’s highest von Mises value at its eight integration points, or the constant stress of each four-node tetrahedron. Displacement colors show the average displacement magnitude across each exposed facet. The reported maximum uses all nodes. The yield factor divides each element’s material yield strength by its stress. A factor below one indicates that the elastic estimate has exceeded yield. The top of the factor color scale groups larger values together.

The calculation uses one closed solid, isotropic materials and small-strain linear elasticity. **Custom** accepts Young’s modulus and yield strength in MPa, a dimensionless Poisson ratio and expansion in parts per million per kelvin. Presets are illustrative and independent of the surface finish. The load animation scales one static solution. The study omits contact, buckling, composite layups, permanent deformation and fatigue. Loads, supports and results last for the current study session.

Divisions apply along the longest bounding-box side. Each other direction has at least three cells. MacCad fills cells whose centers lie inside the tessellated solid. Choose **Bricks** for eight-node elements or **Tetrahedra** for six four-node elements per cell with shared triangular interfaces. Both use the same stepped outer surface. **Grid volume Δ** compares occupied volume to exact solid volume. The solver rejects disconnected grids, missing end supports, more than 4,096 occupied cells and volume differences above 15%. A small difference can still conceal a missing hole or thin wall.

Enable **Compare with coarser mesh** at 10–28 divisions. MacCad repeats the study with four fewer divisions. Review the changes in travel and stress before accepting a trend. The orange highlight marks changes above 10% in either value. Smaller changes alone cannot establish convergence. Both meshes can understate bending travel, especially with linear tetrahedra. Sharp clamped corners can give mesh-sensitive stress peaks. The relative residual checks force balance at free nodes independently of geometry accuracy.

### Bend a bonded plate with heat

Open a copy of [01 First Plate](../Examples/01%20First%20Plate.maccad). Choose **Model → Structural Study**. Fix **X Min**, set all three forces to zero and choose **Aluminum**. Enter **20** for **Temperature Δ**. Enable **Bond a second material**, choose **Steel**, split along **Z** and leave the slider at 50%. Pick **Tetrahedra**, **16** divisions and **Compare with coarser mesh**. Solve and select **Displacement**.

The aluminum expands more than the steel, bending the free end toward the steel. The peak travel should be about **0.066 mm**. Change the temperature difference to **−20 °C** and solve again. The bend reverses while the travel magnitude stays the same. The temperature change is uniform throughout the part. The calculation assumes perfect bonding with no slip, no separation and no heat transfer model.

[![Bonded plate in a native MacCad displacement map](../Examples/screenshots/01-bonded-plate.png)](../Examples/screenshots/01-bonded-plate.png)

Read the actual split coordinate below the map. The interface snaps to the nearest grid plane, measured from the low end of the selected world axis. The second material occupies the high side. A changed split between resolutions can change the material volumes as well as the mesh.

### See the first vibration mode

Keep the bonded plate settings above. Under **Mesh**, enable **First vibration mode** and solve. Select **Mode 1** and click **Animate mode**. The plate oscillates about the dashed outline. The cyan nodes stay fixed. Color shows each surface facet’s average relative amplitude on a scale from zero to one. The drawing scale sets the displayed peak movement and the playback runs slowly enough to inspect. Neither indicates the actual amplitude or speed of a driven part.

Expect about **2,278 Hz** with 16 divisions versus **2,404 Hz** with 12. The estimate applies to this mesh and clamp. Change the temperature difference or mechanical force and solve again. The static displacement changes while the estimated natural frequency stays the same. This study uses the unstrained geometry, the same fixed nodes and a lumped mass matrix. It ignores prestress, damping and temperature-dependent material properties. A custom material needs a density in kg/m³. The preset study densities are 2,700 for aluminum, 7,850 for steel and 4,500 for titanium.

[![First vibration mode of the clamped bonded plate with relative amplitude and natural frequency](../Examples/screenshots/01-bonded-mode.png)](../Examples/screenshots/01-bonded-mode.png)

The solver seeks the lowest undamped mode by block inverse iteration. It stops with an error if the relative force residual is above 0.000001 after 48 iterations. That residual describes the discrete mesh. Compare the frequencies on different grids to assess sensitivity. Near equal frequencies, a different mesh can rotate the displayed mode within the same group of bending shapes. A one-mode study cannot rule out resonance at other frequencies.

### Reproduce the load through MCP

Call `maccad_get_model` and find **DRS spar** in `manifest.bodies`. Pass its ID, the document ID and current revision to `maccad_structural` with these additional arguments.

```json
{
  "axis": "x",
  "fixed": "min",
  "forceN": [0, 0, -500],
  "material": "aluminum",
  "divisions": 24,
  "image": true,
  "field": "displacement"
}
```

Expect `reactionN` near `[0, 0, 500]`. The response includes full-load `maxStressMPa`, `maxDisplacementMM`, `minSafetyFactor`, grid spacing in `pitchMM` and signed fractional `volumeError`. Use `detail: true` for world-space node positions and displacements in millimeters, zero-based cell connectivity, per-cell stresses, fixed nodes and loaded nodes.

Choose `stress`, `displacement` or `safety` for the inline PNG. Set `azimuth` and `elevation` in degrees, `scale` for shape magnification and `fraction` from 0 to 1 for a partial-load image. These options affect only the image. Repeat the call with different fractions to build a sequence. Omit the image options for numerical comparisons. To supply material properties, set `material` to `custom` and pass `youngMPa`, `poisson` and `yieldMPa`.

For the bonded plate, send `axis: "x"`, `fixed: "min"`, `forceN: [0, 0, 0]`, `temperatureChangeC: 20`, `material: "aluminum"`, `layerMaterial: "steel"`, `layerAxis: "z"`, `layerFraction: 0.5`, `element: "tetra4"`, `divisions: 16` and `refine: true`. Read the actual interface coordinate from `layerStartMM`. Review `comparison.travelChange` and `comparison.stressChange` as signed fractions of the coarse values. Double the temperature change to double the displacement and quadruple `strainEnergyNMM`. For a custom base material supply `expansionPPM` when changing temperature.

Add `vibration: true` to include `frequencyHz`, `modeResidual`, `modeIterations` and `massKg`. A custom material requires `densityKgM3` here. For a picture send `field: "mode"` and `image: true`. The mode field uses `scale` in display millimeters. With `detail: true`, `modeShape` returns XYZ vectors in node order, normalized so the largest vector has unit length. With `refine: true`, the comparison also includes `coarseFrequencyHz` and `frequencyChange`.

## Optimize the DRS spar

Try to take weight out of [Maranello](../Examples/collections/transport.md#273-maranello-grand-prix) while limiting movement in two directions. Start with an unmodified copy. Close the static study after checking the original spar.

1. Choose **Model → Optimize Under Load**. Filter for **spar**, select **DRS spar** and choose **Aluminum**, axis **X**, fixed end **Min** and **24 grid divisions**.
2. Choose `spar_width` from **30** to **50 mm**. Click **Add second driver** and use `spar_height` from **22.5** to **37.5 mm**. Set both to **5 sizes**.
3. Keep the first force at **0, 0, −500 N**. Click **Add case** for **0, 250, 0 N**. MacCad checks the forces independently. Set **Max deflection** to **0.5 mm**, **Min yield factor** to **2** and **Mass** to **80%**. Choose **Compare**.
4. Of 25 candidates, 17 meet both limits. Select **30 × 33.75 mm**. At this mesh resolution the mass falls from **777.6 to 656.1 g** and the largest deflection falls from **0.347 to 0.330 mm**. The smallest yield factor also falls, from **18.38 to 17.15**. Use **Export PNG** to keep the comparison.
5. Choose **Preview** to rebuild and recheck the selected dimensions. Review the changed bodies before applying. Undo restores the original dimensions. For the same exercise in a script, [use MCP](mcp.md#optimize-maranello-under-load).

[![Mass versus worst deflection for 25 spar sizes, with the current and selected designs identified](../Examples/screenshots/273-comparison.png)](../Examples/screenshots/273-comparison.png)

The square marks the original design. Mint points form the Pareto frontier. Among the feasible sizes tested, no other size improves one of those points in mass or deflection without worsening the other measure. Blue points also meet the limits. Select an orange point or a row with a warning to see why it failed. A failed rebuild or mesh has no point.

Mass uses the selected solid’s exact volume and the chosen density. MacCad divides each objective by its original value and sorts by the weighted sum, lowest first. The mass slider changes that ranking. Only the chosen body is loaded, even when a parameter changes other parts. Recheck close results with another grid density and check fit in the assembly.

## Measure and check interference

### Choose a clearance check

| Question | Where to check |
| --- | --- |
| How far apart are two bodies in this position? | **Measure → Interference**. Pick the two bodies, then use **Fit Pair** to inspect them. |
| Which parts in a batch touch or fall below a gap? | [Compare groups](#compare-groups-of-bodies) at the current pose. Select a result to inspect that pair. |
| Could two parts collide between positions? | [Assembly Motion → Check Travel](solid-modeling.md#interpret-a-travel-check). **Quick** samples five positions. **Adaptive** also checks intervals and reports any it cannot verify. |

For travel, a minimum of zero allows contact. Enter a positive minimum when the parts need running clearance. A group check flags contact even at zero. Try the [Acrux exercise](whats-new.md#catch-a-tight-spot-between-sampled-positions) to see why checking only the endpoints can miss a shortfall.

### Measure geometry at the current pose

- Open **Measure** with the ruler button or search for Measure in the Command-K palette. Choose **Length**, **Diameter**, **Area**, **Volume**, or **Distance** to filter picks, or leave it on **Automatic**. In **Diameter**, use **Edge** for a circular rim or arc, or **Face** for a cylindrical or spherical wall. Selecting part of a sphere gives the diameter of the complete sphere. This also works on analytic geometry in imported STEP parts. For distance, Shift-click the second vertex. The viewport shows the measured span, and the inspector reports its distance and signed X, Y, and Z differences in the current document units.
- Choose **Angle** in **Measure**, or search for **Measure Angle** with Command-K. Choose **Planar Faces** or **Straight Edges**. If you already selected a compatible item, Shift-click the second one in the viewport. Faces report the angle between their outward normals and its supplement. Edges report the smaller angle between their supporting lines. Both readings use degrees and work across bodies.
- Near a rounded corner, the viewport ranks visible picks that match the current Angle or Diameter mode. For example, **Straight Edges** can pick the adjoining line even when the cursor is closer to the arc.
- **Subshape Selection** uses the same geometry filters for Angle and Diameter. In **Diameter → Face**, clicking a body in the navigator lists its cylindrical and spherical walls. Choose a wall by face number to measure its diameter.
- Choose **Wall Thickness** in **Measure** or search for **Measure Wall Thickness** with Command-K. Click directly on the planar, cylindrical, spherical, conical or toroidal face you want to sample. On [Zosma](../Examples/collections/hardware.md#120-zosma-return-coupling), click halfway around the orange bend, away from the collars. The measurement follows the local wall normal. MacCad uses the surface under the pointer, including beside the edge of a nearer body. It measures along the inward normal to where the material first ends and marks both points in the viewport. Click elsewhere on the same face to check how the thickness changes around cavities or pockets. Use **Section** to expose interior walls.
- In **Distance**, choose **Faces** to measure the smallest gap between two trimmed faces. Shift-click the second face in the viewport. The reading uses the closest points on the actual faces, so two disjoint faces in the same plane can have a positive gap. Search for **Measure Face Distance** to open this mode directly.
- To select by face number, click a body in the navigator and open **Subshape Selection**. Click the next body to browse its faces while keeping the first pick. This works for coincident bodies, including imports that share one geometry payload. Use **Clear Selection** to start a new pair. The same browsing workflow works in the other Distance modes, Angle, and Pitch Circle.
- In **Distance**, choose **Edges** or search for **Measure Edge Distance** with Command-K. Select a straight or curved edge and Shift-click another on either body. The viewport marks the closest points on the trimmed edges. The inspector shows their minimum gap and signed world-axis differences.
- Choose **Edge and Face** in **Distance**, or search for **Measure Edge to Face**. Select an edge and Shift-click a face, or start with a selected face. The closest-point span uses their trimmed geometry, with signed differences in pick order.
- Choose **Vertex and Edge** in **Distance**, or search for **Measure Vertex to Edge**. Select a corner and Shift-click an edge, or start with a selected edge. MacCad measures to the nearest point on the selected edge, including its endpoint when the supporting line or arc extends past the trim.
- Choose **Vertex and Face** in **Distance**, or search for **Measure Vertex to Face**. Select a corner and Shift-click the face, or start from a selected face. When the closest point on the supporting surface falls outside the face or inside an opening, the span ends at the trimmed boundary.
- With both picks in a mixed Distance mode, Shift-click another item of either type to replace that pick. Shift-click an existing pick to remove it. Replacing a pick keeps the other item and the order used for signed differences.
- In **Distance**, choose **Circle Centers** or search for **Measure Center Distance** with Command-K. Click a hole rim or circular arc, then Shift-click another, even on a different body. Crosshairs mark the centers of the supporting circles. The inspector gives the center spacing and signed world-axis differences in the current units.
- Choose **Distance → Sketch Points** in Measure or search for **Measure Sketch Points** with Command-K. Click two point marks on visible, finished sketches. Use **First Point** and **Second Point** to select points by name when their marks overlap. A third click starts a new pair. MacCad measures in world coordinates across sketch planes and placed components, including in documents with no solids. The distance and signed X, Y, and Z differences follow parameter edits. Hiding a point's sketch clears that endpoint.
- Choose **Pitch Circle** in Measure or search for **Measure Pitch Circle** with Command-K. Click one hole rim and Shift-click two more at the same depth to see the pitch circle diameter and center. Spread the picks around the circle for a stable reading. When several picks are clustered, pick rims farther around the circle so MacCad can fit through a wider triangle and check all selected centers. Remove a rim with the button beside it in the inspector. The tool works on modeled solids and imported STEP geometry with circular rims.
- Choose **Mass Properties** in **Measure**. Select **Body** to inspect one solid or **Visible** to [weigh an assembly](#measure-assembly-mass).
- Choose **Interference** in **Measure**, or find **Check Interference** with Command-K. Select two named bodies from the menus, or click one body in the viewport and Shift-click the other. MacCad reports the minimum clearance, contact within the modeling tolerance, or shared solid volume. **Fit Pair** frames the visible bodies in the pair. The viewport shows a closest-point span for clearance and red outlines for the shared volume when both bodies are visible. The check leaves the part history intact.
- Distance endpoints stay selected when unrelated bodies change. Hiding or replacing an endpoint’s geometry drops that endpoint so you can pick a new one.
- Use **Fit Reading** to zoom to the measured span for Distance, Wall Thickness, or a positive clearance. In a single-pane Section, it frames the part of the span that the cut leaves visible. With Blueprint open, it frames the full span in the shaded pane. **Fit** returns to the model view.

### Find thin walls across a face

On [14 Blind Counterbore Grid](../Examples/14%20Blind%20Counterbore%20Grid.maccad), inspect all six floors from the solid underside.

1. Turn the part over. Press **⌘K**, choose **Measure Wall Thickness** and click the large flat underside.
2. Choose **Map Wall Thickness…** in the inspector. Set **96** samples and **Minimum wall** to **2.5 mm**.
3. Move the pointer over a red patch. Each red center has just **2 mm** left under a blind hole. The surrounding counterbore leaves **9 mm**. Coordinates are in the assembled model, in mm.
4. Choose **Done**. In **Model → Parameters…**, set `hole_floor` to **3 mm**. Repeat the scan. The sampled minimum rises to **3 mm** and the red patches disappear.

[![Six thin floors under the counterbore plate](../Examples/screenshots/14-wall-map.webp)](../Examples/screenshots/14-wall-map.webp)

MacCad spaces samples across the longer side of a planar face or an unwrapped cylinder. Each reading follows the inward normal to the first exit from that body. The white ring starts at a thinnest sample. Change the limit to recolor the same readings. Blank cells fall outside the face, including through openings. Yellow means the boundary or exit was ambiguous. **Export CSV…** keeps every cell and both ends of each measured span. **Save Image…** records the minimum and the distribution.

The map can miss narrow details between samples. Increase the resolution and check critical locations individually with **Wall Thickness**. A count of zero below the limit only describes measured points.

### Measure assembly mass

Open [Wasat Balance Beam](../Examples/collections/mechanisms.md#176-wasat-balance-beam) to see how moving a weight changes the balance point without changing total mass.

1. Choose **Measure → Mass Properties**. In **Body**, click a solid in the viewport or choose its name. Switch **Scope** to **Visible** to include every visible solid at its assembled position.
2. Check **Visible bodies** before reading the result. Hide or isolate parts to narrow the selection. The center marker and the world coordinates under **Center of Mass** follow the new selection.
3. Choose **Uniform** and enter **2700** in **Density (kg/m³)**. With all 34 bodies visible, Wasat weighs about **0.781675 kg** and balances at **X = 0 mm**. Expand **Centroidal Inertia (kg·m²)** to see the tensor at the combined center, with axes parallel to world X, Y and Z.
4. Close Measure, change `slider` from **84 mm** to **40 mm** and measure the visible assembly again. X moves to **−4.559 mm**. The moment about Z falls from **0.00299349** to **0.00253530 kg·m²**.

**Uniform** applies one temporary density to the selection. Choose [Saved](#measure-with-saved-densities) to use each body’s own density. Each solid contributes its entire volume and surface area, including material in overlaps and faces in contact. Use [Interference](#compare-groups-of-bodies) to check the fit first. To measure a list of bodies by ID, use [MCP](mcp.md#measure-assembly-mass).

### Measure with saved densities

Try the [Syrma Trim Rotor](../Examples/collections/studio.md#177-syrma-trim-rotor). Its eight inserts have identical dimensions, but the red one has a higher density. Change that value to bring the center of mass back to the shaft axis while keeping the red finish.

1. Open **Measure → Mass Properties**. Set **Scope** to **Visible** and **Density** to **Saved**. The **Edit body** menu lists the visible solids and their densities.
2. Choose **Trim insert**. Change **7800** to **2700** in the kg/m³ field and click **Save**. The assembly reading updates. **Center of Mass** should now show X and Y at zero within rounding.
3. Choose **Clear** to remove that assignment. MacCad marks missing densities and waits for a complete selection before reporting physical mass. Use **⌘Z** to restore the value. To inspect a single solid, switch **Scope** to **Body**.

Save the document to keep the assignments. New body pattern copies start with the source density and can be edited independently. Inserted native parts carry their values into the receiving document. Changing a color or finish never changes density. **Uniform** lets you try one value across all bodies without overwriting saved values.

For automation, see [Measure with saved densities](mcp.md#measure-with-saved-densities).

### Compare groups of bodies

Choose **Measure → Interference → Check Groups…**. Use the A and B switches beside the body names, or type part of a name and use **Assign to A** or **Assign to B** for every matching body, including hidden ones. A body can belong to one group. Use **–** to remove it.

- Leave B empty to check each pair within A. With both groups filled, MacCad checks only A against B. Split large jobs into sets of up to 256 pairs.
- Set **Minimum gap** in document units or include a unit, then click **Check Pairs**. Contact and shared volume always count as issues. A positive gap equal to the minimum passes. Measurements use the assembled pose.
- Use **Issues only** to narrow the results. Click a row to inspect the exact pair in Interference. Use **Fit Pair** when both bodies are visible. Reopen **Check Groups…** in the same inspection to return to the list. Changing the membership or threshold clears the report.

### Read a clearance report on Ankaa

Open [Ankaa Planetary Drive](../Examples/collections/gears.md#157-ankaa-planetary-drive) at its saved position. In **Check Groups…**, put **Sun** and **Annulus** in A and **Planet 1**, **Planet 2** and **Planet 3** in B. Run **Check Pairs** twice, changing only **Minimum gap**.

| Minimum gap | Pairs below minimum | Smallest measured gap |
| --- | --- | --- |
| 0.11 mm | 0 of 6 | ≈ 0.11276 mm |
| 0.12 mm | 6 of 6 | ≈ 0.11276 mm |

The second report flags six shortfalls. All six pairs still have space between the teeth. MacCad can reuse measurements for unchanged pairs when you change the threshold. Moving or reshaping a gear requires fresh measurements for that gear. [Turn the sun and resize the rim](whats-new.md#check-a-planetary-drive) to try another position.

Try the [Fornax exercise](../Examples/collections/flow.md#check-all-four-runners) or [check a proposed edit through MCP](mcp.md#check-clearances-between-groups).

## Export a viewport image

Choose **File → Export Viewport PNG…** to capture the solid viewport. Wide windows also offer **Export Viewport PNG…** directly in the inspection toolbar. The PNG follows the camera, visible or isolated bodies, material colors, and the current Blueprint, Section, or saved exploded view as applicable. It omits selection aids and editor controls. Select a solid and choose **Export Selected Part PNG…** for a fitted image of that part alone at the current viewing angle. Both commands offer the viewport pixel size, 1920 × 1080, and 3840 × 2160.

To capture a sketch with measurements, select its feature or finish the current edit gesture and choose **File → Export Sketch PNG…**. [Sketch PNG workflow](sketching.md#export-a-sketch-image)

## Light the model as you edit

Open [295 Breguet](../Examples/collections/clocks.md#295-breguet-astronomical-clock) and recall **Chapter** under **Saved Views**. Return to **Model**. Choose **View → Model Lighting** or use the lighting menu beside the projection control.

- **Automatic** follows the workspace palette. Choose **Daylight** for a pale bench, **Midnight** for narrow highlights on dark metal or **Amber** for a warm light over wood.
- Turn on **Show Model Edges** to see the wire boundaries. **Classic** uses the original solid shading and always draws edges. Showing tangent edges also forces edge display.
- Orbit and pause to see contact shadows and the recesses darken. Select a face to edit it under the same lights. **Export Image → Viewport** captures the model without transient picks.

The choice belongs to the window. It leaves saved cameras, part finishes and Photo Studio settings intact. Blueprint, Section, sketching and increased contrast use their own display while active.

## Photo Studio

![Denebola in Photo Studio with the camera, shot comparison and image export in the toolbar](screenshots/workspace-studio.png)

Use the toolbar for **Model**, **Shot List & Compare…** and **Export Studio PNG…**. In a narrow window, look for the photo stack icon to compare shots. The inspector groups the setup under **Scene**, **Light & Reflections**, **Camera** and **Rendering**. During supported machine playback, **Studio Controls** shows or hides the lighting and camera settings.

Choose **Studio** in the adaptive workspace or **Views → Photo Studio** in the Solid toolbar. For a repeatable image, choose a preset, position the camera, adjust the lights and save the view. A [custom body finish](solid-modeling.md#solid-appearance) stays with its solid.

Open **Preset** to apply a complete lighting setup. **Showcase** starts with Slate Gradient, reflected softboxes, a ground shadow and ambient occlusion. **[Cinema](#shoot-capella-in-cinema)** lights the model with an HDR dome and narrow strips against a midnight gradient. **Precision** adds model edges on a light background. **Workshop** uses warm lights against Midnight. **Classic** returns to the themed background with shadow and ambient occlusion off. Changing a preset also resets transparent PNG export, so set that option last.

Use **Softbox**, **Gallery**, **Rim Highlights**, or **Warm Workshop** and adjust the light rotation and exposure. Set a backdrop and choose **Original**, **Metallic**, or **Powder Coat**. Solids with a saved appearance keep their finish under the Studio lights.

Choose **Slate Gradient** for a cool, darker top and a lighter base. It appears in Studio and opaque Studio PNGs. Turn on **Transparent PNG** to export the model and its optional soft ground shadow without the backdrop.

### Trace a machined cartridge

Open a duplicate of [Imperial Cartridge](../Examples/246%20Imperial%20Cartridge.maccad). In each body's **Appearance** menu, open **Machining & Wear** and try these finishes. They travel with the part and leave its dimensions and toolpaths unchanged.

| Cartridge body | Finish | What to look for |
| --- | --- | --- |
| Tool bar | Oil Film | A thin interference tint that shifts as you orbit |
| Grip collar | Engraved Brass | Dark intersecting cuts across polished shoulders |
| Saddle | Fly-Cut Aluminum | Closely spaced arcs catching the key light |
| Radial slide | Worn Steel | Wiped highlights against pitted, oxidized steel |

On a Mac that supports ray tracing from render shaders, choose **Studio → Preset → Path Trace**. Set Perspective, rotate the dome to 65°, set exposure to +0.33 EV and use **Fill HD Frame**. Choose **Preview Path Trace** to watch the HD image refine. Export a Studio PNG at HD. For a comparison, turn **Path samples** down to **Off** and export again. Look where the bar meets the saddle for changes in shadow softness and reflected color.

**Path Trace** starts at 16 passes. Raise **Path samples** to 32 or 64 to smooth grain, or use a few passes for a quick proof. Each pass samples the light sources, traces rough reflections and follows up to three diffuse bounces. The exported still combines the passes on the GPU. A stationary viewport refines progressively. Moving the camera resets the accumulated light. Movie frames use a single preview pass. A saved Studio view remembers the sample count. Zebra and draft inspection keep their diagnostic colors.

For automation, set the four body appearances with `maccad_set_body` using `oilFilm`, `engravedBrass`, `flyCutAluminum` and `wornSteel`. Pass this to `maccad_studio`, then export with `maccad_export_image` using subject `studio` and resolution `hd`.

```json
{
  "action": "show", "preset": "pathTrace", "projection": "Perspective",
  "cameraAngles": { "azimuth": -63, "elevation": 36 }, "frameFill": 0.93,
  "settings": { "environmentRotation": 65, "exposure": 0.33, "pathSamples": 16 }
}
```

### Photograph an exploded assembly

Open [Spica Bearing Showcase](../Examples/210%20Spica%20Bearing%20Showcase.maccad) and recall **Unpacked** in **Saved Views**. Drag **Exploded View** to 0% to seat the races, then raise it to 100% to pull them apart. Choose **Fill HD Frame** after changing separation. This slider follows the [saved explosion](#exploded-views) and leaves the assembly and its drawing layout unchanged. The section cut pauses while the parts are apart.

- Open **HDR Environment** and switch between the skylights in **Atrium**, the warm panels in **Foundry** and the low sun in **Coast**. Drag **Dome rotation** to move reflections across the steel without moving the three Studio lights. Reduce **Dome brightness** if the highlights obscure the surface.
- Choose **Import HDR…** for a local 2∶1 equirectangular Radiance `.hdr` panorama up to 8192 × 4096 and 100 MB. A saved view embeds a 128 × 64 linear half-float copy for lighting. The panorama lights the subject while the **Backdrop** remains independent.
- Expand **Lens & Focus** and enable **Perspective**. Compare 24 mm and 100 mm with **Fill HD Frame** after each adjustment. The shorter lens exaggerates near parts. Enable **Depth of Field**, try f/2.8 and move **Focus offset** toward positive values to sharpen nearer details. **Focus at Center** returns to the camera target. Depth of field uses the rendered depth buffer, so fine edges and overlapping clear surfaces can soften together.
- Use **Appearance** on a body to try **Glass** or **Acrylic** in Photo Studio. Glass is nearly clear and acrylic has a blue tint. Both use translucent surfaces with stronger highlights at grazing angles. With ray tracing on, closed glass and acrylic bodies can [refract the view of another solid](argento-studio.md#light-the-camera). **Cast Iron** has a granular surface. **Knurled Steel** and **Knurled Brass** add a diamond texture around the shaft axis. The textures leave dimensions and exported solids unchanged.

In the Studio toolbar, choose **Saved Views** to save the lighting, lens, focus and exploded percentage. In a narrow window, use **Views → Saved Views**. **Export Studio PNG** uses the same settings. Choose **Model** to resume editing.

When you run a compound motion or a Machine Loads study in Studio, the lighting panel folds away to give the mechanism more space. Use **Studio Controls** to adjust the scene during playback. Closing the study brings back the usual Studio layout.

### Illustrate and present a bearing

Open a duplicate of [210 Spica Bearing Showcase](../Examples/210%20Spica%20Bearing%20Showcase.maccad). In the body list set **Stepped shaft** to **Ground Steel**, **Outer race** to **Frosted Glass** and **Rear cage** to **Amber Grease** using **Appearance**. Recall **Unpacked** and choose **Preset → Interactive**. Click **Fill HD Frame**. Orbit to catch a reflection along the shaft, then pause to let the softer shadows and reflections settle.

| Interactive | Illustration |
| --- | --- |
| [![Spica with fine grinding marks, an amber film and frosted race](../Examples/screenshots/210-spica-interactive.webp)](../Examples/screenshots/210-spica-interactive.webp) | [![The same bearing with linework, stepped shading and hatching](../Examples/screenshots/210-spica-illustration.webp)](../Examples/screenshots/210-spica-illustration.webp) |

- **Interactive** starts with Cinema lighting. On Macs that support ray tracing from render shaders, it also enables two bounces and shadows in reflections. During camera movement, Studio keeps direct ray shadows and one mirror reflection for smaller models. With 512 or more visible bodies, ray-traced views like [Torricelli](toolroom.md) use raster lighting while you move. Pause for the full reflections and shadows to return. PNG and movie exports use the authored settings.
- **Ground Steel** adds fine grinding marks. **Amber Grease** adds a rippled translucent film and **Frosted Glass** a pale granular surface. These finishes change the appearance of the assigned solid. They do not add fluid geometry, refract light or change physical density.
- **Illustration** gives each solid a colored wash, ink contours and diagonal hatching on shaded faces. Rotate the key light to move the bands. The illustration uses opaque fills even on glass. Use Interactive to see through the race.
- Choose **Present Full Screen** for a slide show on the document’s display. It starts with an HD still of the current view, then cycles through saved Studio shots. Press **←** or **→** to browse, **Space** to advance and **Esc** to close. Slides are snapshots of the model at presentation time. The presentation leaves your camera and model untouched.

### Film a moving mechanism

[Watch Breguet in motion](../Examples/videos/295-breguet.mp4). The camera rests on the tourbillon as the balance swings. Each shot uses the actual bodies, joints and saved views in [example 295](../Examples/collections/clocks.md#295-breguet-astronomical-clock).

1. Open a copy of **Breguet**. Leave Section and Blueprint off. Choose **File → Export Animation…**.
2. Choose **Showreel · cameras and motion**, **Automatic duration**, **Brief holds** and **Two turns**. Save the MP4. MacCad renders at 1920 × 1080 and 24 frames per second.
3. Repeat with **Compound motion** to keep the current camera fixed. Choose **Reverse** to run the mechanism backward or **Paused** to study a stationary mechanism during a showreel.

On your own model, save at least two camera views in **Photo Studio**. Showreel visits the Studio views in saved order. Automatic timing allows three seconds per transition with a six-second minimum. Choose **Long holds** for more time on each detail. The primary compound drive runs continuously, with auxiliary controls at zero. Without a compound rig the saved motor runs, if present. With neither drive, only the camera and Studio settings animate.

Use [MCP](mcp.md#photograph-and-test-breguet) to repeat a view or time each stop individually. The [film script](../Scripts/film-breguet.py) revisits Chapter between the winding mechanism and the planetary display. To reproduce it from the repository with the Debug app, run `python3 Scripts/with-maccad-scratch.py python3 Scripts/film-breguet.py ~/Movies/Breguet.mp4` using a new output name.

### Animate the camera and exploded groups

Use **File → Export Animation…** with a saved exploded layout or two or more views saved in Photo Studio. Leave Blueprint and Section off. Try these moves in Spica.

1. Choose **Travel saved Studio views**. The camera moves through **Unpacked**, **Cutaway** and **Focus** in saved order. The movie uses the first view’s lighting rig, backdrop, decal, ray settings and depth-of-field switch throughout. It interpolates camera position, angle, projection, zoom, focal length, aperture, focus, exposure, light and dome rotation, and exploded percentage. Frame each stop before saving it. Review the path for clipping between stops.
2. Choose **Explode by group and assemble**. Visible groups start separating in layout order, hold at full spread and return in reverse. Group moves can overlap. The clip illustrates the layout and does not verify an installation sequence.

Through MCP, use `maccad_studio` with `action: "show"` and `preset: "interactive"` or `"illustration"`. In a visible session use `present`, `nextSlide`, `previousSlide` or `endPresentation`. Read `presentation` from `status` for the current slide. For offscreen renders use `maccad_export_image` or `maccad_studio_batch`. For movies use `maccad_export_animation` with `mode: "stagedExplosion"` or `"storyboard"`. Storyboard accepts an ordered `viewIDs` array of 2–20 Studio views. Repeat the first ID at the end to return to the opening shot. Omit the array to follow all saved Studio views in document order.

### Put a decal on Capella

Open [Capella Bearing Carrier](../Examples/217%20Capella%20Bearing%20Carrier.maccad) and choose **Saved Views → Capella • North light**. Look at the broad highlight on the cobalt clearcoat, the rings on the turned steel spindle and the soft reflection on the textured nylon collar. They share one light setup.

[![Capella under an embedded HDR panorama with a white and gold face decal](../Examples/screenshots/217-capella-north-light.webp)](../Examples/collections/hardware.md#217-capella-bearing-carrier)

1. Open **HDR Environment**. With an imported panorama, **Match panorama brightness** balances the dome using its mean linear brightness, weighted by the sky area each pixel covers. Switch it off to compare the original intensity. The correction applies before **Dome brightness** and leaves the camera exposure and other lamps alone. Different skies can still produce very different highlights.
2. Open **Face Decal**. Set **Vertical** to **22 mm** and **Rotation** to **180°** to move the 18 mm logo to the opposite side. Recall the saved view to discard those changes.
3. To place your own artwork, return to **Model**, select just the broad blue top face and switch to **Studio → Face Decal → Place PNG…**. Choose a transparent PNG up to 4096 × 4096 and 10 MB. Set **Width** to **18 mm**, **Horizontal** to **0**, **Vertical** to **−22 mm** and **Rotation** to **0°**. A new decal starts at the face’s area center, which can fall inside the bore. Offsets move the center along the face before rotation. Holes and edges clip the image.
4. Choose **Saved Views → Save Current View…** for a variation or **Update from Current View** on the existing shot, then save the document. Each Studio view holds one planar decal, scaled to fit 510 × 510 pixels, and its own lighting. Both travel with the document. **Remove Decal** clears the current shot. If the face disappears during modeling, select a new face and place the artwork again.

### Shoot Capella in Cinema

[![Capella in the Atelier environment with a foil face decal](../Examples/screenshots/217-capella-cinema.webp)](../Examples/collections/hardware.md#217-capella-bearing-carrier)

1. Recall **Capella • North light** as above, then choose **Preset → Cinema**. The lights change while the decal stays on its face.
2. In **Face Decal**, change **Ink finish** from **Match body** to **Foil**. Try **Matte** for soft lettering, or **Enamel** for a glossy print. Reduce **Opacity** to 40% to see the cobalt underneath. Return to **Foil** at 95%.
3. In **HDR Environment**, rotate **Atelier** from 25° to −35°. Look for three narrow, warm reflections and a broad, cool one sliding around the spindle. The dome illuminates matte surfaces too. With **Ray Tracing**, parts visible in other parts’ reflections receive the dome light.
4. Compare **Film curve** at 0% and 85%. Higher values deepen shadows and soften highlights toward white. This affects the lit model and leaves the gradient alone. Save the shot as a new view to recall the print finish, film curve and lighting together.

The photograph uses **Perspective**, azimuth −54°, elevation 38° and +0.2 EV with ray tracing. [Recreate the exact setup through MCP](mcp.md#share-a-branded-assembly).

### Share a 3D review

Keep the saved Studio shot active to include its decal. Choose **File → Export USDZ…** for [Quick Look](../Examples/exchange/Capella.usdz) or **File → Export GLB…** for a [glTF 2.0 web viewer](../Examples/exchange/Capella.glb). In Finder, select the USDZ and press Space. Orbit toward the top face and check the lettering between the brass flange and the bolt circle. The carrier is 84 mm across.

Both files contain the visible assembled display meshes in meters, with Y up. They preserve the committed assembly pose and body colors. Temporary motion, exploded offsets, section cuts and Studio lighting stay in MacCad. The marked face uses an embedded color texture with decal opacity baked in. Its separate ink finish stays in Studio. Other finishes use base color, metallic response, roughness and approximate opacity. Turning marks, grain, knurling and the extra layer of clearcoat depend on MacCad’s renderer. Use **Export Studio PNG** for those details and **STEP** for exact solids.

### Inspect zebra stripes

Open [Merak Fairing](../Examples/collections/transport.md#169-merak-fairing) in MacCad 0.6.0. Look along the top of the red intake from the wide opening toward the narrower collar. Reflected stripes make it easier to see where the slope changes.

1. Press **⌘K** and choose **Zebra Stripes**, or open **Views → Photo Studio** and choose **Zebra Stripes**. The bands follow the reflections on the surfaces. Body appearances, lights and shadows are set aside for the inspection.
2. Orbit slowly. Look for a stripe that jumps, changes direction abruptly or changes width as it crosses a join. Try **Stripe Angle** at **0°** and **90°** to inspect both directions. Flat faces can show a single color.
3. Use fewer bands to see broad changes. Increase **Stripe Count** toward **64** to inspect a local transition. Zoom in if the bands start to blend at a silhouette. Switch on model edges briefly to locate the seam.
4. Save the inspection in **Saved Views** or export a Studio PNG. Choose **Normal** to restore the finishes and lighting.

This is a visual check of the displayed surface. A sharp transition can be intentional, and smooth bands alone cannot prove tangent or curvature continuity. [Inspect stripes through MCP](mcp.md#inspect-zebra-stripes).

### Inspect draft angles

Find the shallow wall on [Ascella Draft Gauge](../Examples/collections/inspection.md#170-ascella-draft-gauge). The five bosses narrow or widen by different amounts. Use the outside walls for this check.

1. Press **⌘K** and choose **Draft Analysis**, or choose **Draft Analysis** in **Views → Photo Studio**. The inspection uses the displayed surface normals.
2. Set **Pull Direction** to **+Z** and **Draft Angle** to **3°**. A wall parallel to the pull has zero draft. The top faces point along the pull, so their signed angle is +90°.
3. Read the color key. **Teal** marks positive draft at or above +3°. **Coral** marks negative draft at or below −3°. **Amber** marks the range between them. The straight sides of the bores stay amber.
4. Orbit the part. The axis stays fixed in the model. Select **−Z** to swap the positive and negative sides. Select **+Z** again and increase the threshold to **6°**. The two 4° walls join the shallow middle wall in amber.
5. Return to **Normal** for the shaded view. To change the actual geometry, edit the [extrusion or cut](solid-modeling.md#taper-an-extrusion-or-cut). Save a view to reuse the inspection or [export it through MCP](mcp.md#inspect-draft-angles).

This view classifies local surface angles. It does not check for blocked mold travel or certify that a part can be released.

### Photograph a part with Gallery

Choose **Preset → Gallery** for a warm key light, cool fill, and a dark blue gradient. To keep your background and exposure, select **Lighting → Gallery** instead. The preset starts with ray tracing off. Turn it on to see nearby parts reflected in polished surfaces.

The key light falls off across the part. An overhead panel linked to **Fill** casts a broad reflection even on a flat face. Both scale with the model, so zooming in leaves the highlights in place. Rotate the lights to move the bright band or reduce **Fill** to soften it.

Try [Gallery light on Aster](../Examples/collections/machine-tools.md#move-the-gallery-light-on-aster) to compare two angles on the same machined housing.

### Set the camera by angle

Open **Camera Angles**. Drag a slider for whole degrees or type a fractional value. **Azimuth** turns around Z from +X toward +Y, between −180° and 180°. **Elevation** runs from −90° underneath the model to 90° overhead. Front is −90° azimuth and 0° elevation.

Try [Alcyone’s two camera positions](../Examples/collections/flow.md#aim-the-camera-on-alcyone). Choose **Fill HD Frame** after changing the angle, then **Saved Views** to keep the composition. For the same framing in [MCP](mcp.md#set-exact-camera-angles), use the same projection, visible geometry and section plane with `frameFill` set to 0.88.

### Set a custom gradient

In **Photo Studio**, choose **Backdrop → Custom Gradient**. Pick the **Start** and **End** colors. Hover over either color to see its six-digit sRGB value. Use the arrow button to swap the two.

**Gradient angle** sets the direction from start to end. At 0° the start color is at the top. At 90° it is on the left. A negative angle turns toward the left, so at −90° the start color is on the right. Save the camera in **Saved Views** to keep these settings. The gradient fills the frame without changing the lighting or reflections. **Transparent PNG** omits it.

Try **Lagoon** in the [Serpens recuperator](../Examples/collections/cooling.md#106-serpens-recuperator). Change the angle from 32° to −90° and look for the lighter teal on the left.

### Balance three lights

Expand **Light Levels** in Photo Studio. **Key** controls the main light, **Fill** opens up shadows and **Rim** picks out edges. Each slider runs from 0% (off) to 300% of that source's level in the selected lighting rig. Turning down a source leaves the other two levels alone. Even with all three off, ambient light remains.

Use **Reset Light Levels** to restore all three to 100% while keeping your exposure, framing, rotation and finish. Selecting a preset resets all Studio settings. Save a view to keep a particular balance with its camera. Try [Sirius](../Examples/collections/flow.md#104-sirius-impeller) to compare two lighting setups at the same exposure.

### Filter each Studio light

Open **Photo Studio → Light Levels**. Click the color swatch beside **Key**, **Fill** or **Rim** and pick a color. The filter tints that source and its reflections. A warm key and cool fill can make adjacent polished faces easier to tell apart. Filtering reduces the light reaching the model, so raise the level if the image looks too dark.

White passes the original rig color. **Clear Color Filters** clears all three swatches while preserving the levels. **Reset Light Levels** keeps the filters. Save a camera view to keep the combination. Compare the two [filtered Sirius views](../Examples/collections/flow.md#filter-the-impeller-lights).

### Reflections and shadows

Adjust **Softbox Reflections** to control the broad highlights on metal finishes. **Light Rotation** moves the highlights around the part, which helps show curved shoulders and bores. Set reflections to 0% to turn them off. The control affects both the preview and Studio PNG export.

On metal, the reflection includes a bright ceiling, a darker band at the horizon and a narrow upright reflector tied to **Rim**. Try **Light from right** on [Almach](../Examples/collections/surface.md#move-the-shadow-on-almach). Lower **Rim** to soften the narrow highlight on each turn. Polished surfaces show the clearest bands. Rough finishes spread them out.

Use **Softbox Shape** to change the reflected shape of the key and fill lights. **Tall** is the original setup. **Strip** makes narrow highlights on cylinders. **Square** spreads the reflection across more of a curved wall. **Wide** stretches it sideways. Light levels and shadows stay the same. Set **Softbox Reflections** above zero to enable the picker. Compare [Aster’s four saved views](../Examples/collections/machine-tools.md#compare-the-softboxes-on-aster).

Use **Softbox Size** to scale both highlights from 25% to 200%. **Softbox Lift** moves them up or down relative to the original position. Lower the reflections into a bore or raise them onto a dome. The direct lights and shadows stay put. For the original placement use 100% and 0°. Both controls are stored in saved Studio views.

Try [Polaris](../Examples/collections/products.md#move-the-reflections-on-polaris). Recall **Edge highlights**, then change **Softbox Lift** to **85°** before raising **Softbox Size** to **135%**. Watch the highlights travel across the dome, then widen.

Turn on **Ray Tracing** to see how parts shadow and reflect one another. Try **Polished Steel** beside a colored part, raise **Softbox Reflections** and orbit until the color appears in the steel. Set the slider to zero for shadows alone. Shadows follow all three lights and can come from outside the camera frame. Hidden solids and geometry removed by Section have no effect.

Under **Ray Tracing**, use **Shadow Softness** to control how widely the three lights cast shadows onto other surfaces. At **0%** each light gives a crisp outline. At **100%** the lights use their original spread. Higher settings soften the edges as a part moves farther from the surface receiving its shadow. The separate ground shadow stays unchanged.

**Shadow Quality** controls how many rays Studio traces per light. Use **Fast** (4) while composing, **Standard** (12) for everyday work or **Fine** (48) to reduce grain on broad shadows. The setting applies to the preview and Studio PNG. A crisp shadow only needs one ray per light. Older saved views open at 100% and Standard.

Try the [Solstice clock](../Examples/collections/clocks.md#72-solstice-shadow-clock). Recall **Hard shadows** and **Soft shadows** from Saved Views. Look at the spokes on the silver dial. The camera, finishes and light directions are identical.

With **Ray Tracing** on, choose **1 Bounce** to see a nearby part in a polished face. Choose **2 Bounces** to see a reflection within that reflection. Try the [Iris reflection bench](../Examples/collections/studio.md#60-iris-reflection-bench). Recall **One bounce**, then **Two bounces**. The colored rings behind the upper mirror appear in the lower mirror. The saved views use identical framing. Older saved setups default to one bounce.

Enable **Shadows in Reflections** to show which lights reach the parts you see in a mirror. It works at both reflection depths and follows **Shadow Softness**, **Shadow Quality** and the Section plane. The option is off in older views. It adds GPU work, especially with two bounces. When **Reflection Quality** uses several rays, Studio shares the shadow samples among those rays.

Try [Mirach](../Examples/collections/studio.md#121-mirach-shadow-theater). Recall **Unshaded reflection**, then turn on **Shadows in Reflections**. Light passing through the holes in the roof spells CAD on the rear screen. Look in the polished base to read the projection.

Use **Reflection Quality** to control the edges of reflected parts. **Mirror** traces one sharp ray per pixel and preserves older saved views. **Standard** uses 8 rays and **Fine** uses 32. Both follow the finish of the first metal surface. Polished steel keeps a sharp image, while brushed aluminum spreads the color of distant parts. At two bounces, each first hit traces at most one further ray.

Compare **Mirror rays** and **Finish reflections** on the [Arcturus tone bank](../Examples/collections/products.md#81-arcturus-tone-bank). Watch the copper pipes in the two silver plates. Try Standard while positioning the camera and Fine for the final PNG.

Studio rasterizes the camera view and traces direct shadows and reflections against the display triangles. The second bounce adds GPU work on reflective surfaces. The section hatch and ground shadow remain separate effects. Ray tracing uses more GPU memory and may slow down large assemblies. It requires Metal support for ray tracing from render shaders. Choose a preset first, then enable tracing. A saved Studio view keeps the choice and falls back to standard lighting on Macs without support.

Use **Hero**, **Top**, **Front**, or **Right** to compose the visible model, then orbit, pan, zoom, or Fit. A current Section stays visible in Studio. **Model** restores Blueprint and the modeling controls. Studio remembers its settings during the session. Save a camera view in Studio to reuse them after reopening.

Turn on **Ground Shadow** and look down at the base of the model. Surfaces touching the floor cast a tight, dark shadow. Raised parts cast softer shadows, including in an exploded view. Studio combines the three lights into one floor shadow. **Light Rotation**, light levels and color filters change its direction. Orbiting the camera leaves it fixed to the model.

Try [moving the shadow on Almach](../Examples/collections/surface.md#move-the-shadow-on-almach). The floor shadow works with or without **Ray Tracing**.

Turn on **Ambient Occlusion** to give recesses and nearby surfaces more definition. The shading returns when you stop moving the camera and is included in Studio PNGs, including transparent exports.

Enable **Ray Tracing** and **Ambient Occlusion** together to set **Occlusion Radius**. At **0 mm** Studio uses its original screen-space shading. Increase the radius to trace nearby geometry, including surfaces outside the frame. The setting uses model millimeters, so zooming leaves the reach unchanged. Studio traces 32 rays per shaded pixel and fades their effect with distance. This changes the ambient fill. Direct shadows, reflections and the ground shadow keep their own controls.

In the [Nashira diffuser](../Examples/collections/flow.md#85-nashira-diffuser), recall **Short reach** and **Deep wells**. Look between the tall turquoise cells. At 1 mm the 3 mm spaces keep neighbors out of range. At 45 mm the surrounding walls darken the low cells.

### Bounce color between parts

Enable **Ray Tracing** and **Ambient Occlusion**, then set a positive **Occlusion Radius**. Raise **Color Bounce** from 0% to add diffuse light reflected by nearby surfaces. It works with **Softbox Reflections** at zero. Use a radius large enough to reach the adjacent wall of a recess.

Try [Caph](../Examples/collections/studio.md#94-caph-light-wells). Recall **Direct light** and **Color bounce** in **Saved Views**. Look at the pale rings around the brass centers. Copper warms them and the blue wells give them a cooler tint. The only change between the two views is the bounce strength.

Studio uses the first surface hit by each of the 32 ambient rays. It tests visibility to each light center, attenuates the returned color with distance and applies exposure once at the camera. This is a single diffuse bounce. It adds GPU work on occupied samples and can show grain in narrow gaps. The setting has no effect when ambient occlusion is off or in screen space.

### Compare and export Studio shots

Open [Aurelia](../Examples/collections/clocks.md#218-aurelia-chronograph) and recall **Nocturne**. Choose **Shot List & Compare…** in Photo Studio. Select **Nocturne** and **Porcelain light**. Click **Compare Two** and drag the divider to see the same case under both lights. Choose HD or 4K and export. The ZIP includes each PNG, a split **comparison.png** when comparing, and **shots.json** mapping the numbered frames to their saved views and configurations. Closing the sheet leaves your live camera and model in place.

[![Two lighting setups on the same chronograph](../Examples/screenshots/218-aurelia-comparison.webp)](../Examples/screenshots/218-aurelia-comparison.webp)

For your own model, save the views while Photo Studio is open. Use **Fill HD Frame** for repeatable 16∶9 framing. Each shot uses the model’s visible assembled solids, its finishes and the saved camera, lighting, transparency and exploded percentage. Temporary selections, section cuts and playback poses are omitted. Leave configurations empty for the current model or select up to eight. MacCad renders the selected views for each variant in order, up to 32 shots per archive. If a rebuild fails or a visible decal can no longer be placed, repair the model or update the saved view before exporting. A failed or canceled render leaves a previous archive intact. [Automate a shot list with MCP](mcp.md#automate-the-aurelia-chronograph).

### Frame a Studio image

Choose **Fill HD Frame** to center visible solids at your current angle and enable the 16∶9 preview. The model fills 88% of the limiting dimension, leaving about 6% at each end. The calculation includes exploded positions and the retained part of a section. Shadows can extend beyond the solids. Use the button again after changing the cut, projection or angle. Choose **Fit** for a wider composition. [Try the saved Orion view](../Examples/collections/cooling.md#frame-orion-in-photo-studio).

Enable **Preview HD Frame** to see the 16∶9 area that will appear in HD and 4K images. Orbit, zoom or pan inside the frame. The dark margins stay outside the image. Save the view with this option enabled to repeat the composition at another window size. Choosing a new preset resets the frame.

On Apple silicon, Studio smooths silhouettes and fine details such as gear teeth with four coverage samples per pixel. This works in the preview and on transparent or opaque PNGs, with or without ray tracing. Draft and zebra inspection keep their original diagnostic colors.

Choose **Export Studio PNG…** for the current render at viewport pixels, 1920 × 1080, or 3840 × 2160. **Transparent PNG** removes the exported backdrop while keeping it in the Studio preview. The PNG uses the same lighting, finishes, camera, and section as the preview. When enabled, the ground shadow stays partially transparent in the PNG.

## Save or Export

Choose **File → Save or Export…** or find **Save or Export** with Command-K. Use **Save** to keep an editable `.maccad` document, **STEP** for other CAD applications, or **STL or 3MF** to prepare bodies for printing. For a dimensioned PDF, choose a drawing type under **Drawing PDF** and click **Review…** to open the [drawing editor](shop-drawings.md#create-a-shop-drawing). In the **Image** row, choose the viewport, a selected part, a solved sketch or Photo Studio, then click **PNG…**. **Open Library** takes you to the Part Library, where **Export Library Pack** backs up all saved library parts.

![Save or Export with a drawing selector and Review beside the PDF choice](screenshots/workspace-export.png)

Each choice opens its usual options or save panel. If MacCad reports that the document or selection changed, reopen **Save or Export** to use the current model.

### Share an interactive 3D view

Send someone the [Breguet clock](../Examples/collections/clocks.md#295-breguet-astronomical-clock) they can take apart in a browser. The viewer runs offline and needs only the exported file.

1. Open **295 Breguet Astronomical Clock**. Leave the bodies you want to share visible. Choose **File → Export Interactive 3D…** and save `Breguet.html`. The file name becomes the presentation title.
2. Open the saved file in a browser with WebGL 2 enabled. Drag to orbit, Shift-drag to pan and scroll to zoom. On a touch screen use one finger to orbit and two to pan or pinch. Choose **Spin** for an automatic turntable.
3. Slide **Explode** toward 75% to separate the saved groups. **Section** clips the visible meshes from the positive X side. This is an open cut for inspection. Use a section drawing for dimensions or hatching.
4. Choose a body in **All parts** to inspect it alone. Choose **Front** or **Top** to square up the view. **Reset** restores the assembly and camera.

![Breguet at 75% explosion in the offline browser viewer](screenshots/breguet-interactive.png)

The file carries display meshes, names, finishes and the active Studio decal. It omits feature history and motion. **Explode** appears only when the exported bodies have saved [exploded offsets](#exploded-views) and the full set is displayed. A one-body export has no part picker. To keep large reviews responsive, hide unneeded bodies or specify a smaller set through MCP. Keep exports within 10,000 bodies, 3 million vertices, 5 million triangles and 144 MiB of embedded GLB data.

For automation, use `maccad_export_model` with `format: "html"`, an absolute `.html` path and the document ID. Supply `bodies` to export specific active IDs instead of the visible set, `revision` to check the model version and `overwrite: true` only to replace an existing file.

## Open, export, and recover files

- Drag one `.maccad` package from Finder into a MacCad document window. MacCad follows your [tab and window preference](getting-started.md#work-with-multiple-models). If the model is already open, MacCad selects its tab or window. Unsaved changes in the current document stay open.
- **File → Open** (**Command-O**) accepts `.maccad` packages, STEP and IGES files. **File → Open STEP or IGES** and Finder **Open With → MacCad** open exchange files in a new untitled document. **Import STEP or IGES** adds solids to the current document as one undoable feature. **Cancel Import** stops a pending import. Partial imports require confirmation and name the skipped items, including external references and unresolved solids within a product. For a repeated part, use the assembly path in the list to locate the affected placement.
- If another application is making a coordinated change to a STEP file, MacCad waits for access. You can cancel while it waits. If the file changes during the read, MacCad keeps the current document intact. Reopen or import the current file after the other application finishes writing it.
- In the export dialog, choose **All Visible**, choose **Isolated Bodies** when isolation is active, or use **Choose Bodies** to check individual bodies, including hidden ones. Filter the checklist by body name, assembly branch, or visibility. Use **Select Shown** or **Clear Shown** to change matching rows and **Selected only** to review the checklist. The summary shows the export count, hidden count, and B-rep volume. STEP preserves supported names and uniform colors. STL records coordinates in millimeters. 3MF also declares its units in the file.
- The checklist keeps occurrence numbers visible for long, repeated body names. Hover over a row to read its full name and assembly path. The checklist shows how many selected bodies are outside the current filter. **Review Selection** clears the filter and shows every checked body before you choose a file.
- If an export is waiting to replace a file another application has open for coordinated access, choose **Cancel Export** to stop the wait. The existing file stays available for a later retry.
- If the saved file changes externally, MacCad offers **Save a Copy**, **Reload**, or **Cancel**. The **Recover Unsaved Documents** menu offers committed snapshots from interrupted sessions. If removal of a discarded snapshot was interrupted, the next recovery scan finishes removing that snapshot and preserves any newer saved recovery point.
- If a folder cannot be written or space runs out during a save, choose **Save a Copy** to try another location or **Cancel** to keep working in the same window. This also applies to a first save and a failed copy. Your edits and Undo history stay open.

### Rework a STEP solid

Open the original [Chara STEP plate](../Examples/exchange/Chara.step) with **File → Open STEP or IGES…**. The imported solid has no driving sketch. Two local edits turn it into the [brass selector plate](../Examples/collections/inspection.md#223-chara-selector-plate).

1. Select the broad top face. Choose **Model → Move, Tilt or Delete Face…**. Leave **Move Face** selected and enter **2 mm**. Preview the new outline in gold over the original. Apply to extend the plate from 10 to 12 mm while keeping the bottom fixed. A negative offset shortens it.
2. Select the cylindrical wall of the small center hole. Choose **Model → Change Diameter, Lay Out Bores or Heal…**. Select **Heal Hole** and preview. Filling the 6 mm bore adds about **339.292 mm³**. Apply, then try **Undo** and **Redo**.
3. Save as a new MacCad document. Reopen it and change the **Move Face** offset to **4 mm**. The 14 mm plate keeps its healed center. [Verify the STEP export](#verify-a-step-export) before sending it out.

Try the other operations on the [Siena espresso diffuser](../Examples/collections/surface.md#256-siena-diffuser). Its imported solid has a stepped rim, a hub and curved slots. The same commands also work on native solids.

- **Move Face** extends or trims a planar footprint along its normal, keeping openings in that face. A move that runs into another feature partway through the travel can fail. Try a smaller offset.
- **Replace Face** links a planar face to the plane of another. Select the face to change, then Shift-click the guide face on this solid or another. Choose **Replace Face** in **Model**. Set the offset to zero to match the plane, or enter a signed distance along the guide’s outward normal. A guide can [cross the selected face](solid-modeling.md#match-a-crossing-guide-plane) at up to 60° if all boundaries survive. Perpendicular planes are unsupported. Both faces use their authored positions.
- **Delete and Heal** extends neighboring faces to remove a fillet, pocket or group of holes. Shift-click up to 32 faces on one solid, including the complete blend or the pocket walls and floor. Choose the face edit in **Model** and select **Delete and Heal** when offered. Preview first. If any face cannot be removed or the result is no longer one valid solid, the edit fails without changing the design.
- **Heal Hole** fills one uninterrupted cylindrical through-hole between flat mouths spanning the stock. For a blind or stepped bore, select one complete cylindrical wall, choose **Delete and Heal** and enable **Include bore steps, countersink and bottom**. MacCad follows concentric walls across flat annular shoulders and includes a complete countersink at a flat mouth and a flat floor or conical drill point. It stores those faces in history. Select intersecting walls or blends manually.

Import [Counterbore.step](../Examples/exchange/Counterbore.step). Select either cylindrical wall and preview a connected repair. Expect three faces and an increase of **678.584 mm³**. Apply. The plate is now **60 × 40 × 12 mm**, with a volume of **28,800 mm³**.

Try a new shaft size or machine a different seating angle directly on the imported stock in [Ferrara](../Examples/collections/inspection.md#261-ferrara-angle-fixture).

- Select a cylindrical wall to change its size. Choose **Model → Change Diameter, Lay Out Bores or Heal…**. Select **Diameter** and enter the desired diameter or radius. Preview the proposed outline in gold and check the volume change. The axis, axial limits and other concentric features stay fixed. This requires a complete cylindrical face between circular rims with perpendicular flat shoulders. A split wall, blend or change that crosses another feature can prevent the edit.
- To change an angle, select a plane, choose **Model → Move, Tilt or Delete Face…** and pick **Tilt Face**. A positive tilt lowers the surface along the heading. Heading starts at projected +X, or +Y for a face nearly normal to X. It turns around the outward normal by the right-hand rule. **Pivot offset** moves the hinge along that heading from the face’s area centroid. On Ferrara’s 28 mm seat, heading **0°** and offset **−14 mm** hold the left edge fixed. Use a nonzero tilt up to **60°** in either direction. The adjacent walls must still bound a single valid solid.

[Rework Chara, Siena and Ferrara through MCP](mcp.md#inspect-an-stl-and-rework-a-step-plate).

### Match a bore to a pin

Use **Replace Face** to make a shaft and its seat share a diameter with a radial allowance. On a copy of [Modular Pin Fixture](../Examples/06%20Modular%20Pin%20Fixture.maccad), select the cylindrical wall of the **Fixture Base** hole at **X = 20, Y = 20 mm**. Shift-click the cylindrical side of **Seed Pin**. Choose **Model → Replace Face** and enter **0.1 mm**. The bore changes from Ø10.4 to **Ø10.2 mm** around the Ø10 pin. Edit the feature and try **0.05 mm** for a **Ø10.1 mm** bore.

The two complete cylinders must share an axis in authored coordinates. The operation preserves axial lengths and follows the second cylinder's normal. Positive allowance increases the guide radius for an outer wall and reduces it for a bore. For MCP, pass the two authored selectors to `maccad_edit_face` as `support` and `replacement`, with `operation: "replace"` and `distance: 0.1`.

### Lay out a bore

The entire indexing ring on [Como](../Examples/collections/fixtures.md#265-como-index-plate) comes from one counterbore. You can also do this on an imported STEP solid with no drilling history.

1. Select any complete cylindrical **inside** wall of the bore. Choose **Model → Change Diameter, Lay Out Bores or Heal… → Bore Layout**.
2. Enter **Offset** for the first location in the body's authored XYZ coordinates, in millimeters. Leave it zero to keep the original bore when adding more positions. The offset and any linear pitch must be perpendicular to the bore axis.
3. Choose **Move** for one location, **Linear** for a row or **Circular** for a bolt circle or arc. A row uses a pitch vector from one center to the next. A circle turns about an axis parallel to the bore through **Pivot**. Positive angles follow the right-hand rule around the bore direction with its largest component positive. Ties prefer X then Y. Use a negative angle to reverse an arc.
4. **Positions** includes the first bore and accepts up to **32**. A sweep of **360°** closes the circle without duplicating the first location. A shorter sweep includes both endpoints.
5. Preview the gold outline and check the volume difference. Moving one bore preserves the volume. Apply to keep the layout editable.

The selected wall, coaxial steps, countersink and flat or pointed bottom travel together. To protect adjacent features, use uninterrupted circular walls between flat shoulders. Keep enough room for the widest step at each location. An edit stops if a referenced step disappears, overlaps another bore or cuts through an edge.

Try a blind countersink on [First Plate](../Examples/01%20First%20Plate.maccad). Center a **4 mm** hole on the top face. Use **5 mm** blind depth with a **90°** drill point and an **8 mm** countersink at **90°**. Select the straight inside wall. Preview **Delete and Heal** with connected faces to restore the plate. Cancel, then choose **Bore Layout → Linear** with two positions and **12 mm** pitch along X. Section through the centers to see both conical seats and drill tips. A **7 mm** pitch would overlap the countersinks, so the preview rejects it.

### Inspect an STL reference

With a document open, choose **File → Inspect STL Reference…** and select [Chara-open.stl](../Examples/exchange/Chara-open.stl). Set **Scale** to **1** for millimeters or **25.4** for inch coordinates. X, Y and Z are offsets in millimeters applied after scaling. Choose **Inspect**.

At scale 1 the example spans **112 × 74 × 10 mm**. One missing triangle leaves three pink boundary edges. Step through them to read each length and both endpoints. The first edge measures **92.542 mm**. Choose **Show facets** to see every triangle. Orbit the mesh or switch to **Z section** at **5 mm** to trace its cut in gold. A cut along a shared edge counts it once. At a flat face, MacCad traces its boundary and omits internal triangle edges.

![Chara STL inspection with a missing triangle outlined in pink and its 92.542 mm diagonal selected in gold](../Examples/screenshots/223-chara-inspection.webp)

Inspection is temporary. Closing the panel leaves the document and the original STL unchanged. The inspector accepts single-solid ASCII and binary STL files up to 32 MB and 100,000 triangles. It matches exact vertex coordinates and counts open edges, edges shared by more than two facets and inconsistent winding. These checks do not certify a printable solid or test self-intersections.

[Automate both exercises with MCP](mcp.md#inspect-an-stl-and-rework-a-step-plate)

### Exchange solids with IGES

Try the [Spindle Cartridge](../Examples/collections/start.md#trace-the-bolt-circle-on-example-16) with a supplier that accepts IGES.

1. Choose **File → Export IGES… → All Visible**, then **Verify IGES**. MacCad checks that both solids come back in millimeters with matching positions, bounds, surface areas and volumes.
2. Choose **Save IGES…**. Open the result with **File → Open STEP or IGES…**. The two independent solids should still fit together. Hide **IGES solid 2** to inspect the first body.
3. Save a new `.maccad` file to keep edits. Use STEP when you need names, colors or a component tree. IGES exports a flat list of 1–256 solids in a file up to 64 MiB.

**Import STEP or IGES…** also accepts `.igs` and `.iges` files. For legacy surface exports, MacCad attempts to sew loose faces into one closed shell at a tolerance of 0.00001 mm. Look for **IGES sewn solid 1**. If a boundary stays open, faces disappear, or separate shells could represent a cavity, request a solid-mode IGES or STEP file. Separate wire and point geometry must be removed before importing.

With MCP, call `maccad_export_model` with `format: "iges"` and an absolute output path. Use `maccad_import_step` with the new document’s revision and the IGES path to import the result.

### Exchange tolerances with STEP AP242

Send a machinist the [counterbored plate](../Examples/02%20Counterbored%20Mounting%20Plate.maccad) with the bore limits and datum frame attached to the model.

1. Follow [Pilot bore](precision-inspection.md) through the change to **6 mm**. Choose **Model → Precision Inspection… → 3D PMI → Export PMI → STEP AP242…**. This writes the bodies with saved definitions, including hidden ones, in assembled coordinates. Each annotated rim needs a single definition so the diameter and geometric control pair unambiguously.
2. Open the `.step` file in a new document. Select **Pilot bore** in **3D PMI** and preview. Check **6.000–6.035 mm**, **0.030 mm** position at hole MMC, **5.970 mm** virtual diameter, **Ra 0.8 µm** and the three datum planes. Save as `.maccad` to keep the imported solid and editable definitions. Importing into an existing project is one undoable edit.
3. Try the [wheel spindle fit](precision-inspection.md) with both annotated bodies. Reopen the STEP and compare the shaft with the inner race again. The virtual overlap remains **0.010 mm**.

The exporter reads the generated file back before saving. It checks the product tree, geometry and semantic PMI against the original, including circular edge locations, asymmetric diameter deviations, position, perpendicularity, circular runout or parallelism, material modifier and ordered datum geometry. The exchange carries design intent. It does not include readings, rendered labels or parametric history.

MacCad restores editable definitions for its own AP242 profile. Other readers can access standard STEP dimensions, geometric tolerances and datum associations. The definition name, Ra and hole/shaft role use a MacCad descriptor. Applications that strip it can lose these fields and prevent editable PMI import. Ordinary STEP export and STEP sets remain geometry workflows. Use **Export PMI** when sending tolerances.

### Verify a STEP export

Choose **File → Export STEP…**, select the bodies, then choose **Verify STEP**. MacCad writes the AP242 data and reads it back to check that each selected body remains a valid solid at its world position. It checks millimeter units, bounds, volume, surface area, original names, and supported colors. Overlapping or coincident bodies stay separate.

Choose **Save STEP…** after verification. Changing the selection discards the prepared file. If the model changes, reopen export and verify the new revision. **Stop Verification** keeps the options open so you can try a different selection. A single STEP supports up to 2,048 bodies, 192 MiB and 180 seconds of native verification. Try **All Visible** on the [Leonardo Precision Tool Grinder](../Examples/collections/machine-tools.md#289-leonardo-precision-tool-grinder). Open the STEP file in a new document and look for the curved **Braided coolant hose** among its 1,631 solids.

### Keep components in one STEP file

Try [Gemini Twin Screws](../Examples/collections/mechanisms.md#24-gemini-twin-screws). Choose **File → Export STEP… → All Visible**. Check **Preserve assembly tree**, then **Verify STEP** and **Save STEP…**. Open the file and choose **By Assembly**. Expand **Test stand** to find **Left spindle** and **Right spindle**.

The option appears for grouped bodies in a single STEP file. Native component names and imported STEP branches become assembly products. Bodies keep their assembled coordinates. The exported tree contains only selected occurrences and their ancestors. Even when two branches share a title, they keep distinct identities. Changing this option requires a fresh verification.

To check a deeper branch, open [Galvani](../Examples/collections/machine-tools.md#294-galvani-five-axis-machining-center) and export only **Transfer quill** with **Preserve assembly tree** enabled. The imported product path should read **Root → Arm drive → Exchange arm → Transfer quill**. The intermediate components remain even when the file contains a single solid.

Each body remains an independent solid. Design history, component links, joints, motion and the original editable placement transforms stay in the MacCad package. For a flat list, leave the option unchecked. For smaller transfer files or an indexed list of body IDs, use the ZIP workflow below.

[Export the product tree with MCP](mcp.md#preserve-the-step-assembly-tree)

### Share a large assembly as a STEP set

Send the complete [Monarch lathe](../Examples/collections/lathe.md#204-monarch-toolroom-lathe) to another CAD system in one ZIP. MacCad places each solid at its assembled position in millimeters.

1. Open **File → Export STEP…** and select **All Visible**. Enable **Include body manifest in a STEP ZIP**. Leave this unchecked to send all 567 solids in a single STEP.
2. Check the counts. Monarch’s 567 bodies fit in three files of **256, 256 and 55**. MacCad groups bodies by component before packing files. Components over 256 bodies span multiple files.
3. Choose **Verify STEP Set**. MacCad reads every STEP file back. If any check fails, adjust the selection and verify again. Choose **Save STEP ZIP…** when the entire set passes.
4. Unzip the archive. In a blank document, use **File → Import STEP or IGES…** once per file. Keep the same origin and scale for all three. Re-centering individual files moves the parts out of alignment.

Each STEP name ends with the source body ID. Match it to `stepName` in `manifest.json` to recover the original name, component information where available, bounds, volume and surface area. The manifest also records the source document ID, revision, any unresolved problems and a SHA-256 checksum per STEP file. The geometry carries the assembled pose. Keep the editable MacCad document for feature history, joints and configurations.

[Plan and export the same set with MCP](mcp.md#export-a-verified-step-set)

### Export bodies for printing

Choose **File → Export STL or 3MF**, select the bodies to print and [choose a mesh quality](#choose-stl-mesh-quality). MacCad starts with your current body selection when you have one. Choose **3MF** to keep several named parts together in [one file](#send-a-fixture-to-a-slicer). Choose **STL** for a single binary mesh or, with multiple bodies, choose **Output Files**.

- **Per-body ZIP** writes one verified STL per body. Each file keeps its world position and includes an ordered, filesystem-safe name.
- **Separate shells** puts all selected bodies in one STL. MacCad checks nearby pairs for overlap, containment, and contact or near contact. It names any warnings and asks you to acknowledge them before saving. Choose **Per-body ZIP** if the slicer should handle the parts independently.
- **Native union** fuses connected material before meshing and retains disconnected solids. Choose up to 64 bodies. If the union cannot be verified, select fewer bodies or export separate files.

Both formats verify the exported float32 surface and use millimeters. Each verified mesh is limited to 100,000 triangles. The ZIP, 3MF and separate-shell files have a 64 MiB limit. Cancel an export from the progress row. MacCad checks the current revision before writing over an existing destination.

To automate the same print checks, use [Export STL or 3MF through MCP](mcp.md#export-verified-stl-files). The receipt reports the number of output files, triangle count and volume of the written meshes. Overlapping shells count shared material twice. Use **Native union** to count it once.

### Send a fixture to a slicer

Open a copy of [06 Modular Pin Fixture](../Examples/06%20Modular%20Pin%20Fixture.maccad). Change `column_pitch` from 23 to 25 mm. Choose **File → Export STL or 3MF → 3MF**, then **All Visible** and **Standard**. Review the shell check and choose **Save 3MF**.

[![Fixture base with twelve independent locating pins](../Examples/screenshots/06-modular-pin-fixture.png)](../Examples/06%20Modular%20Pin%20Fixture.maccad)

Open the file in your slicer. Before auto-arranging, check the 110 × 75 × 10 mm base and twelve 22 mm tall pins. The first and last pins in each row now sit 75 mm apart, center to center. The example produces 13 objects and 4,908 triangles at Standard quality. To export only the pins, use **Choose Bodies** and clear **Fixture Base**.

MacCad writes the committed assembly positions and a display color per object. Slicers can recenter objects, hide colors or combine parts on import. Assign materials and check clearances, supports and print orientation in the slicer. The file carries no printer profile, toolpaths or Studio textures. For touching parts, review the named pairs before accepting the warning. For a single joined mesh, use **STL → Native union** instead.

[Run the same export through MCP](mcp.md#export-a-3mf-assembly)

### Arrange parts on one build plate

With the fixture still open, choose **3MF → Arrange on plate**. Try **118 × 160 × 80 mm**, a **5 mm** margin and a **3 mm** gap. Switch on **Allow 90° turns**. The 110 mm side of the base now runs along the depth of the bed, with two columns of pins beside it. Turn rotation off and the base no longer fits the usable 108 mm width.

![The base and twelve pins on one build plate](screenshots/print-plate.png)

Point at a footprint to read the part name, orientation and lower-left corner. The preview uses rectangular bounds of up to 256 solids. Each exported mesh rests on Z = 0 and stays upright. These are export placements only. Switch to **As assembled** to export the model positions again.

The layout reserves even the empty space inside a ring. If it finds no fit, try a larger plate, a smaller selection or a different orientation. Check support needs and any extra space for a brim in the slicer.

[Preview and export the plate through MCP](mcp.md#preview-a-build-plate)

### Choose STL mesh quality

**Mesh Quality** controls how closely triangles follow curved surfaces. It applies to the current export and leaves the editable solid and viewport unchanged.

| Quality | Linear deflection | Angular deflection | When to use it |
| --- | ---: | ---: | --- |
| Standard | 0.1 mm | 0.25 rad | Start here for everyday prints and smaller files. |
| Fine | 0.025 mm | 0.125 rad | Use for curved ducts, round ports and other surfaces that show visible facets. |

Try both settings on [Zaurak Flow Bridge](../Examples/collections/surface.md#185-zaurak-flow-bridge). Set `bow` to **8 mm**, select **Bridge** alone, then save one file at each setting. Compare the round outlet and the outside of the bend in a slicer. Fine usually adds triangles to curves. Flat faces may look identical.

If Fine exceeds the triangle limit, switch to Standard. For a large assembly, **Per-body ZIP** gives each body its own triangle budget. Configuration archives and fabrication packages use Standard. [Compare both settings through MCP](mcp.md#choose-stl-mesh-quality).
