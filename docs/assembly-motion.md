# Assembly motion

[MacCad README](../README.md) · [Joint setup](solid-modeling.md#connect-bodies-and-check-motion) · [Travel checks](solid-modeling.md#interpret-a-travel-check) · [MCP](mcp.md#check-assembly-travel)

[Measure the effort required for a move](braccio.md) with Machine Loads in the 0.53 preview. Select a joint to see drive, bearing and support readings at each pose.

[Stabilize a three-axis camera mount](cardano.md) with feedback. Compare a rigid mount and a controlled one on the same moving base, then try a different motor.

To measure a moving assembly, [check the fork and rear shock on Tempesta](tempesta.md#bank-into-a-turn). **Stroke** plots the distance between two mounts over one drive revolution and lets you jump to a sampled limit violation.

For a geared drive, a synchronized chuck and a live stepped cut, [operate Torricelli](toolroom.md). For parallel shafts and folding arms, try [Rotor Clearance on Falco](#rotor-clearance).

To create motion from a path, start with [Motion Designer](motion-designer.md). For timed lifts, [design a cam](cam-designer.md) or [stage a motion sequence in Fantasia](fantasia.md).

To drive gears, pulleys or a feed together, [set up a motor](#run-a-motor-drive). You can also [export an MP4](#export-a-movie) from Model or Studio. These tools require MacCad 0.7.0 or later.

For joints, open **Model → Assembly Motion…**. Each joint moves a body and the parts attached to it. Choose the relationship by how the mechanism moves.

| Relationship | Motion | Example |
| --- | --- | --- |
| Fixed | Keep two faces aligned as their parent moves | [Lyra Transfer Arm](../Examples/collections/mechanisms.md#23-lyra-transfer-arm) |
| Hinge | Rotate around the fixed face normal | [Circinus Rotary Dial](../Examples/collections/clocks.md#66-circinus-rotary-dial) |
| Slider | Translate along the fixed face normal | [Acrux Incline Gauge](../Examples/collections/inspection.md#128-acrux-incline-gauge) |
| Helical | Rotate and advance the same body together | [Carina Helical Dial](../Examples/132%20Carina%20Helical%20Dial.maccad) |
| Cylindrical | Slide and spin independently around one axis | [Lacerta focus barrel](#move-independent-axes) |
| Pin-Slot | Travel along a straight slot and spin about its pin | [Lacerta saddle](#move-independent-axes) |
| Planar | Slide in two directions and rotate in the plane | [Lacerta carriage](#move-independent-axes) |
| Ball | Aim a body about a single pivot with yaw, pitch and roll | [Lacerta objective](#move-independent-axes) |
| Screw Drive | Rotate a modeled lead screw while its matching nut translates | [Meridian Screw Lift](../Examples/collections/mechanisms.md#try-the-meridian-screw-lift) |

[Run several motors together](carrello.md) to compare drive ratios, watch a travel switch cut power and measure how far the sled coasts.

## Build a subassembly

Open a copy of [Imperial Turret](../Examples/245%20Imperial%20Turret.maccad). Lift two complete tool cartridges together without changing the other four.

1. Choose **Model → Add Component…**, name it **Service Pair**, then open **Assembly** in the navigator.
2. Control-click **Cartridge 1** and choose **Move Into → Service Pair**. Repeat for **Cartridge 2**. Both cartridges stay in place. Expand the parent to inspect its members, or use its eye to hide the whole pair.
3. Control-click **Service Pair**, choose **Move Component…**, enter **20 mm** for Z and preview the change. Both cartridge origins rise from Z48 to Z68. Choose **Apply Placement**.
4. Choose **Make Rigid** on the parent. You can move the pair together. Choose **Make Flexible** to adjust a cartridge independently. To remove a cartridge from the pair without moving it, choose **Move Into → Top Level** on that cartridge.

Nest as many levels as the design needs within the document’s component limit. **Root** holds geometry authored outside named components. Its placement affects that geometry only. Parenting keeps the authored world placement. A parent move carries each descendant through the same translation and rotation about the parent origin. Source refresh preserves these placements and member identities.

**Flexible** is the default. Put a joint between two members to articulate them, or use **Move Component** on a free member. An external mate controls the child it drives. **Rigid** carries all members on the same external mate, including members nested further down. A rigid branch can have one incoming driver. Switch to Flexible before adding internal joints or additional drivers. Changing rigid membership can change the solved positions of followers. Use Undo to restore the previous assembly.

To reuse a whole mechanism, insert an editable native part with **Insert Scope → Component** and choose its parent. Each insertion gets fresh component, body and joint IDs. Keep both ends of any internal joint inside the selected branch. A linked occurrence instead keeps the accepted source solids together, so use **Refresh** to pick up edits in its source document.

For automation, read `maccad_list_components`, then preview `maccad_nest_component` with a child `componentID` and the new `parentID`. To lift the entire parent, use `maccad_place_component` on it. To change one child’s offset, choose `space: "parent"` on that child. [The Imperial check](../Scripts/verify-hierarchy.py) exercises a save, reopen and Undo on a disposable copy.

## Link dimensions between designs

Use [Kraz](../Examples/collections/hardware.md#234-kraz-adapter) with [Chertan](../Examples/collections/fixtures.md#233-chertan-fixture-plate) to try a supplier change. Open a duplicate of each package. Kraz follows three dimensions on the front face. The back pattern and the two sets of fixed inspection pins remain independent.

1. In Chertan, change **Model → Parameters… → pitch_diameter_1** from **78** to **78.2 mm** and apply.
2. In Kraz, choose **Model → Linked Dimensions…** and select **front_pitch**. Check the current and proposed sizes. Choose **Refresh All from Source** to preview the three links together. Apply the plan in the workspace.
3. Open **Model → Design Checks…**. Both fixtures pass. Try **80 mm** instead on disposable copies. The front holes move out by 1 mm relative to the original and the front fixture fails. [Check the proposal before applying with MCP](mcp.md#refresh-linked-dimensions).

[![Kraz previews Chertan’s revised pitch diameter with three dependent features](screenshots/kraz-linked-dimensions.png)](screenshots/kraz-linked-dimensions.png)

To create your own link, choose an independent dimension on the left, select a source document and a parameter of the same kind, then choose **Preview Link**. For a bore with 0.06 mm diametral clearance, multiply the shaft diameter by 1 and add 0.06 mm. Use **Detach…** to keep the accepted value as a local dimension. A source rename follows its identity. If the source is deleted, explicitly choose a replacement and preview the change.

Updates require a refresh. Opening a model uses the last accepted values and never opens external files. Keep a copy for older releases. A linked dimension is locked against ordinary edits. Choose an input outside configuration overrides and avoid circular dependencies between documents.

### Size a fixture from an assembly

Use the shaft centers of a gearbox to set the width of a fixture plate. Keep 30 mm of plate beyond the centers at each end. The fixture can follow the gears even when the gear train has no named dimension for the full shaft spacing.

1. Open disposable copies of [205 Monarch Change Gear Train](../Examples/collections/lathe.md#205-monarch-change-gear-train) and [233 Chertan Fixture Plate](../Examples/collections/fixtures.md#233-chertan-fixture-plate).
2. In Chertan, choose **Model → Linked Dimensions… → blank_width**. Select Monarch as the source design and choose **Assembly geometry**.
3. Choose **Center spacing in plane**, normal **Z**, then **Input shaft** and **Output shaft**. The projected center spacing is **120 mm**. Enter **60** in **Then add**, preview and apply the link. The plate stays **180 mm** wide.
4. In Monarch, change `gear_module` from **2 mm** to **2.5 mm**. In Chertan, reopen the link. The measurement is now **150 mm** and the proposed width is **210 mm**. Choose **Refresh All from Source** and inspect the preview. Apply to accept all changes in one undo step.

[![Linked Dimensions measures the new shaft spacing and previews the wider fixture with eleven dependent features](screenshots/context-shaft-spacing.png)](screenshots/context-shaft-spacing.png)

For a cover, try **Size** on the **Input gear** along **Z** with **15 mm** added to drive `enclosure_height` on [04 Rounded Aluminum Enclosure](../Examples/04%20Rounded%20Aluminum%20Enclosure.maccad). Changing `face_width` from **10 to 12 mm** takes the cover from **25 to 27 mm** after refresh.

Measurements use the world-aligned bounding boxes of assembled bodies, including hidden ones. They follow committed placements and ignore camera orientation, exploded offsets and temporary motor poses. Center means the midpoint of the bounds. For shafts, select bodies whose bounds are centered on the axis. A side boss or keyway can shift those bounds.

| Measure | What drives the target length |
| --- | --- |
| Size, Minimum position, Center position, Maximum position | A body's extent or a coordinate on the chosen axis |
| Shaft diameter | Diameter of a complete outer rim perpendicular to the selected axis. Choose an individual circular edge to measure a shoulder or bore. |
| Overall span, Signed gap | Combined extent or separation of two projected intervals. A negative gap means the intervals overlap. Use **Check Assembly** to check actual solid contact. |
| Center spacing, Center offset A → B | Absolute or signed distance between the two centers along one axis |
| Center spacing in plane | Straight-line center spacing projected onto the plane perpendicular to the chosen normal |

The link remembers body IDs, so a rename will not break it. If a body disappears, choose its replacement explicitly or detach to keep the accepted length. Keep the source open and unchanged between preview and Apply. Save both documents to retain the relationship. A closed source leaves the last accepted size in place.

#### Project a shaft into a second design

Make a clearance profile for Monarch’s output shaft. The sketch follows both the position and diameter of the shaft. Your machining allowance stays local.

1. In a fresh copy of [205 Monarch Change Gear Train](../Examples/collections/lathe.md#205-monarch-change-gear-train), select **Output shaft**. Create a blank design and choose **Model → Linked Dimensions… → Project profile**.
2. Choose Monarch and **Output shaft**. Select **Shaft circle**, **XY**, offset **−1 mm**, prefix `pilot` and **0.5 mm** clearance per side. Preview and apply. Extrude the new profile **4 mm** as a separate body.
3. In Monarch, change `gear_module` from **2 mm** to **2.5 mm**. In the new design, open **Linked Dimensions** and select `pilot_diameter`. Choose **Refresh All from Source**, preview and apply. The extrusion moves from **X = 60 mm** to **75 mm** and grows from **Ø12 mm** to **Ø14.75 mm**.
4. Change `pilot_clearance` in **Parameters** to **0.25 mm**. The diameter drops to **14.25 mm** at the new center. Save both designs. Reopening the destination alone retains the accepted profile.

[![Revised output shaft before clearance, with a 13.75 mm outer rim centered at X75](screenshots/context-shaft-projection.png)](screenshots/context-shaft-projection.png)

Choose **Rectangular envelope** for a body’s rectangular footprint including clearance on all sides. Both profiles default to the center of the assembled bounds, with sketch coordinates `_u` and `_v` in the order shown by the plane name. Positive offsets follow the plane normal (+Z on XY, −Y on XZ and +X on YZ). Use a round shaft pointing along that normal for **Shaft circle**. The default **Outer shaft rim** needs a complete circle matching the assembled outline. For a shoulder or bore, choose a specific **Circular edge** by diameter and center. MacCad then follows the exact center and diameter of that rim across edits. If it disappears or tilts away from the plane, refresh stops and the last accepted sketch remains.

#### Drive the links through MCP

Open both documents and get the source body IDs from `maccad_get_model`. Send the following fields to `maccad_edit_dimension_links` on the fixture, filling in the handles, IDs and current revisions. Each binding takes either a `geometry` selection or a `source` parameter name.

```json
{
  "document": "<fixture handle>",
  "revision": 1,
  "action": "link",
  "source": {"document": "<gear train handle>", "revision": 1},
  "bindings": [
    {"target": "blank_width", "geometry": {"body": "<input shaft ID>", "other": "<output shaft ID>", "axis": "z", "measure": "radialPitch"}, "offset": 60},
    {"target": "blank_thickness", "geometry": {"body": "<input gear ID>", "axis": "z", "measure": "size"}, "offset": 6}
  ]
}
```

Use `size`, `minimum`, `center`, `maximum` or `diameter` for one body. For two distinct bodies use `span`, `gap`, `pitch`, `offset` or `radialPitch`. Axes are `x`, `y` or `z`. The target equals the measurement times `factor` plus `offset`, in millimeters. After checking the plan, apply it. `maccad_list_dimension_links` reports the saved geometry, accepted value and proposed measurement and value while the source is available. To refresh, follow the [linked dimension workflow](mcp.md#refresh-linked-dimensions). The [verification script](../Scripts/verify-context.py) checks grouped updates, stale previews, undo and reopening on scratch copies.

For a new linked sketch, use `maccad_edit_dimension_links` on the receiving design with the same source handle and current revisions. No destination parameters are required.

```json
{
  "document": "<receiving handle>",
  "revision": 1,
  "action": "project",
  "source": {"document": "<gear train handle>", "revision": 1},
  "projection": {"body": "<output shaft ID>", "plane": "XY", "profile": "circle", "prefix": "pilot", "clearanceMM": 0.5, "offsetMM": -1}
}
```

Keep `projection.featureID` from the preview. When the plan is ready, apply it and pass the ID as `sketch` to `maccad_extrude`. Use `profile: "rectangle"` for an envelope. To project an individual rim, call `maccad_get_topology` with `kind: "edge"` and `filter: {"curve": "circle"}` in the source design. Supply its `reference` as `projection.edge` on a circle request. Choose a fresh prefix per profile and refresh all the source links together to update the center and size in one step.

To compare with the shaft exercise, choose the **Output gear** edge at **5.6 mm** radius with no clearance. With `gear_module` at **2 mm**, the projected bore measures **Ø11.2 mm**. Refresh at **2.5 mm** to see **Ø14 mm** at **X = 75 mm**.

## Review design advisories

Change a journal and see which bearing seats and drawings need attention. The sidebar scans after edits even if the document has no saved checks. Click the advisory line to review nominal fits, thin stock, rebuild issues and associated drawings. The switch pauses automatic checks in all windows. You can still run **Model → Design Checks** manually.

Try [Atlas Bearing Cartridge](../Examples/collections/hardware.md#236-atlas-bearing-cartridge) on a copy. Save an assembly drawing, edit the first sketch and change the spindle’s outer radius from 20 to 17.5 mm. Two 40 mm bearings now surround a 35 mm spindle. A 6207 has a matching bore, but a different outside diameter, width and load rating. Check the housing and application before substituting it. Open **Review design** and select a journal diameter. On Atlas, preview 40 mm nominal or trial diameters of 39.98 and 39.96 mm. Cancel before trying the next one. MacCad rechecks the journal and saved requirements before accepting the preview. Use **Undo** to restore the cartridge after the exercise.

Suggestions require one identifiable extruded circle with a directly editable radius and matching measured seats. Formula-driven radii, projected edges and ambiguous profiles need manual review. The clearance trials illustrate the screening range. Establish application-specific fit and manufacturing tolerances independently.

![Two journal warnings and two drawing views to review on Atlas](screenshots/atlas-diagnostics.png)

The advisory screen checks labeled catalog bores on coaxial cylindrical journals and authored wall and stock dimensions. It groups thin extrusions separately so thin washers and trim stay out of the way. Use [MCP to inspect a pending plan](mcp.md#check-fit-and-drawing-impact-before-applying-a-plan) and choose specific thresholds. Use saved checks below to enforce design requirements.

## Review design checks

Before changing a part, see which fits and motions the model needs to preserve. Open a copy of [Janus](../Examples/collections/mechanisms.md#230-janus-captive-slide) and choose **Model → Design Checks…**. MacCad runs the checks saved in the document. The left side counts a check as passed only when the nominal design and every tested limit pass.

[![Janus removal steps and selectable key widths in Design Checks](screenshots/janus-design-checks.png)](screenshots/janus-design-checks.png)

1. Select **Withdraw slide**. The red key leaves first. Then the pin lifts and the slide moves right. Click **13.85 mm** or **14.15 mm** to review either limit. These previews leave the saved dimensions alone.
2. Click **Done**. In **Model → Parameters…**, set **key_width** to **14.4 mm** and apply the change.
3. Open **Design Checks** again. The first failing limit is **14.55 mm**. The illustrated section shows the key approaching a guide lip. [Trace the obstruction](mcp.md#find-where-a-pull-stops) to inspect it through MCP. Click **Nominal** to confirm that the 14.4 mm key itself can still slide free.
4. Under **Find a repair**, choose **key_width**, leave the step at **0.1 mm** and click **Try up to ±3 steps**. MacCad checks nearby values against the saved requirements, starting with the smallest changes. Click **Compare with current** to see up to three passing results side by side. Choose **Preview 14.3** to inspect the smallest passing change. Apply it to keep the new width or cancel to keep 14.4 mm. To try several dimensions together, [search through MCP](mcp.md#find-the-smallest-permitted-repair).

[![Janus with the current key and three passing alternatives](screenshots/janus-options.png)](screenshots/janus-options.png)

[![Janus showing the obstruction at 14.55 mm and the repair controls](screenshots/janus-repair.png)](screenshots/janus-repair.png)

For an assembly without saved checks, the same command checks all active bodies for overlap, even hidden parts. Touching is allowed. Choose **Keep Check in Model** to add the check to the undo history, then save the document. [Use MCP to define other checks or change the set](mcp.md#carry-design-checks-with-the-model). With saved checks, the sidebar updates after each committed edit. Select the result to see the first failure, or pause automatic checking with the switch next to it. Pending edits and paused checks have no verdict. Manual editing stays available. For an automated review, [verify the same saved checks through MCP](mcp.md#carry-design-checks-with-the-model).

## Move independent axes

Open [Lacerta Optical Stage](../Examples/collections/products.md#219-lacerta-optical-stage) and choose **Model → Assembly Motion…**. Select **Traverse slot**, change **U travel** from **13 mm** to **−13 mm** and choose **Preview**. The brass saddle and lens move 26 mm along the blue guide. Change **Spin** to **0°** to square the saddle without affecting its location. Choose **Apply** to save both changes as one edit.

For a new joint, choose **Add Joint**, pick the fixed and moving faces and choose **Fixed Edge** to orient the joint. At zero the face centers coincide, the normals oppose and the edge directions align. U follows the fixed edge. V lies 90° counterclockwise from U as seen from outside the fixed face.

- **Planar** moves the entire stage along U and V. Spin rotates around the translated center.
- **Pin-Slot** uses U as the straight slot centerline. Enter the pin center’s travel limits from the usable stroke. MacCad does not infer the ends or cut a slot.
- **Cylindrical** moves along the fixed face normal. Slide **Focus barrel** from **−11 mm** to **−7 mm** for a 4 mm lift with no change to spin.
- **Ball** keeps the moving pivot at the fixed center. **Aim objective** turns around the normal, pitches about the rotated V and rolls about the resulting U. Enter angles in degrees. Pick a pivot with enough room to tilt and check the overlap report before applying.

Each coordinate has its own limits. **Move Joint** and **Check Travel** can drive any one coordinate. The joint panel can set several coordinates together. [Control individual axes through MCP](mcp.md#define-and-edit-assembly-joints).

### Move the Mirzam crank

Open [Mirzam Slotted Crank](../Examples/224%20Mirzam%20Slotted%20Crank.maccad). Recall **Mirzam • Crank throw**, return to **Model** and choose **Model → Move Joint**.

[![Mirzam in Move Joint with the sleeve spin set to 90 degrees at a fixed lift](../Examples/screenshots/224-mirzam-spin.webp)](../Examples/screenshots/224-mirzam-spin.webp)

1. Select **Crank throw**. Use **U** to move the brass shoe from **14** to **−14 mm**. The grip travels 28 mm along the slot. Choose **Apply** to keep it. Switching axes or joints discards the current preview.
2. Reopen **Move Joint** and choose **Grip lift**. Set **Slide** to **6 mm** to lift the sleeve 4 mm. Switch to **Spin** and enter **90°**. The sleeve returns to its saved lift of 2 mm and turns on the shaft. The shoe stays put. Use **Cycle** to turn between the spin limits or **Apply** to commit the checked angle.
3. Select **Main pivot** in a fresh session and enter **90°**. Both the shoe and the counterweight follow the blue arm. The base remains stationary. **Cancel** restores the last committed pose.
4. To inspect a path, choose **Model → Assembly Motion…**, select **Crank throw** and change **Spin** to **−45°**. Choose **Spin** under **Check axis**, then **Check Travel**. MacCad sweeps that angle from the saved value with all other coordinates held at their proposed values. Check each motion separately. A single sweep cannot certify simultaneous changes.

On the original example, choose **Adaptive** with **Minimum gap** at **0 mm**. The brass shoe rests flat against the arm as it spins to −45°. All eight intervals should clear. Try **0.01 mm** with **Gap against → Slotted crank**. The same faces now fall short of the required gap. **Stop at contact** allows this turn because the two flat faces stay flush throughout the motion. For a second exercise, [check whether the extended grip fits the travel case](solid-modeling.md#check-product-options).

### Drive a cam follower

Give the red sleeve of [Mirzam](../Examples/collections/mechanisms.md#224-mirzam-slotted-crank) a 4.8 mm lift. A harmonic cam brings the sleeve to rest at both ends. A linear spring pulls it back toward its neutral position.

[![Mirzam’s sleeve at the 6 mm stop with a live cam trace, −24 N spring force and 0.0576 J stored energy](../Examples/screenshots/224-mirzam-follower.webp)](../Examples/screenshots/224-mirzam-follower.webp)

1. In **Model → Assembly Motion…** select **Grip lift**. Keep the stops at **1.2** and **6 mm**. Turn on **Cam follower**. Start with a 120° rise, a 60° high dwell and a 120° return. The remaining 60° hold the sleeve at the lower stop.
2. Enable **Return spring**. Enter **5 N/mm** for the rate and **1.2 mm** for neutral. Enter **60°** under **Cam angle**, then choose **Set from angle**. The sleeve moves to **3.6 mm**. Preview and apply.
3. Choose **Model → Move Joint → Grip lift → Slide** and press **Cycle**. Follow the orange dot through one revolution. The sleeve holds at 6 mm from 120° through 180°. The spring exerts **−24 N** and stores **0.0576 J**. Cancel to return to 3.6 mm.
4. In **Assembly Motion…**, enter **30 N** under **External load**. **Set from load** releases the cam for this calculation. The upper stop holds the sleeve at 6 mm and supplies the remaining **−6 N** reaction. Try **12 N** to see the sleeve balance at **3.6 mm** with no stop reaction.

The cam drives the primary slide of a slider or cylindrical joint, or U on a pin-slot joint. Spin stays independent. The cam prescribes lift between the entered stops without inferring contact from a solid. Dragging the slide freely resumes the next cycle on the rise. The saved settings are the profile, spring and joint position. Angle and external load are temporary inputs. Spring force is positive toward increasing travel and the static balance ignores inertia, friction and other bodies. Use **Check Travel** for interference and [MCP](mcp.md#drive-a-cam-and-check-a-spring) for repeatable loads.

## Solve a mechanism

Choose **Model → Assembly Constraints** to connect rigid groups, including closed loops. For a pair of double wishbones with two travel inputs and a steering rack, choose **Model → Suspension Study**.

### Measure bump steer on Ascari

Open a copy of [Ascari](../Examples/collections/transport.md#270-ascari-front-suspension) in Model. Choose **Model → Suspension Study**. Look down the length of the car and press **Cycle**. The front wheels travel in opposite directions. The wishbones rotate, the steering links follow the uprights and the pushrods turn the rockers. **Pause** freezes the pose. **Reset** returns to ride height with straight steering.

[![Ascari in the Paddock exploded view](../Examples/screenshots/270-paddock.webp)](../Examples/screenshots/270-paddock.webp)

[Open the inspector screenshot](../Examples/screenshots/270-study.png). Turn **Trails** on to follow the wheel centers, steering arms, rocker inputs and damper eyes. Each dot marks the current position on the corresponding path.

1. Under **Travel**, keep **Rack** at 0. Drag the graph to its right edge. Both wheels move up 25 mm. Toe reaches about 0.191° and each damper compresses 14.46 mm. Switch the graph to **Camber** or **Motion ratio**. The mint +X and dashed orange −X curves coincide at straight steering. Drag a wheel in the viewport to move just that corner, or use the separate travel sliders. Move the rack to steer. Save or revert staged edits before dragging a wheel.
2. Under **Search**, leave travel at ±25 mm and both search bounds at 15 mm. Compare 49 rack placements. The baseline is the largest absolute change in toe from each wheel’s ride-height toe across 21 sampled positions at the selected rack displacement. The best five qualifying results are listed in ascending order. The first shifts the rack to Y 117, Z 310 mm, reducing peak change to about 0.069°. Click a result to preview its graph, or **Baseline** to return. Use **Save Study** to retain hardpoints with the document.
3. In **Setup**, edit a hardpoint on the +X side. The other wheel mirrors it across the YZ plane. X runs across the car, Y points aft and Z points up. Assign groups of neutral solids to a side and member. The cylinder pivots at the fixed mount and the piston follows the rocker eye. A single rack body only needs one assignment. These previews move rigid solids. Edited rack points move the rack and rod ends in preview. The neutral rod length change is shown under Travel. If you remodel the solids to match, click **Use current points as solid reference** before saving.
4. Expand **Spring and damper** and change **Test speed**. Positive speed means upward wheel travel on the prescribed path. Motion ratio is damper compression per unit of wheel travel. The spring contributes preload plus rate times compression, clipped at zero. Damping adds the rate times shaft speed. The displayed wheel force is the combined force times the motion ratio. These are prescribed-motion estimates. The animation clock is independent of test speed.

**Stop** tests a cylindrical tire envelope against chassis side planes and an optional mirrored keep-out sphere at the requested positions. Enter the center on either side of the car. Each tire is checked against both copies. To check real geometry, pause and choose two solids under **Measure solids at this pose**. The exact gap and shared volume apply only at that pose. A sampled sweep can miss contact between samples. [Run it through MCP](mcp.md#study-bump-steer-through-mcp).

### Read roll center, wheel rate and anti-dive

Open a copy of [Ascari](../Examples/collections/transport.md#270-ascari-front-suspension), choose **Model → Suspension Study** and reset to straight steering. Use **Trails** in front view. The dashed lines run from the tire contact patches to a white roll center marker. The vertical arrows show relative wheel forces. The larger absolute force fills one tire radius, so read **Wheel N** for the actual magnitudes.

- Drag the heave graph from zero to **+25 mm**. Roll center height falls from **74.34 to 38.04 mm** above the line joining the tire patches. Move one wheel by itself to see lateral migration. Each patch sits at the bottom of the wheel’s center circle. For each side, slice both wishbone planes through the patch in front view. Draw a line from the patch through the intersection of these two projected arms. Where the left and right lines meet is the geometric roll center.
- Graph **Camber gain** to see the local change in degrees per mm of bump at a fixed rack. At ride height the gain is **−0.0204°/mm**. **Wheel rate** rises from **23.69 to 26.58 N/mm** in the same stroke. This is the spring rate times the squared motion ratio while the spring carries load. It excludes damping, tire compliance and the geometric stiffness from varying leverage under preload.
- Reset. Under **Setup**, change **lowerRear** Z to **232** and **upperRear** Z to **479.2 mm**. Both pivot axes now rise 2.5% toward the rear. With the defaults under **Vehicle and braking**, **Travel** shows **14.5%** anti-dive. Doubling CG height to 640 mm halves the estimate. Revert to keep the original pivots. The calculation uses the same wishbone-plane construction in side view, with Y pointing aft. The slope from contact patch to instant center times wheelbase divided by CG height times front braking percentage estimates anti-dive with outboard front brakes. Parallel arm projections use their common direction. A dash indicates an undefined construction.

Through [MCP](mcp.md#study-bump-steer-through-mcp), call `maccad_suspension` with `action: "pose"`. Each corner includes `camberGainDegreesPerMM` and `wheelRateNPerMM`, also available as comparison goals. Read `geometry.rollCenter`, `rollHeightMM` and the two anti-dive percentages. For a sweep, `axleGeometry` follows the sample order. Undefined fields are omitted. Set `setup.wheelbaseMM`, `cgHeightMM` and `frontBrakePercent` with a pose or save. Defaults are 3200 mm, 320 mm and 58%.

### Check the gap between suspension poses

On [Ascari](../Examples/collections/transport.md#270-ascari-front-suspension), choose **Model → Suspension Study**. Reset, expand **Measure solids at this pose** and select **R · racing slick** and the second **Carbon endplate** (right front wing). Under **Continuous clearance**, enter **25 mm** as the threshold. Keep travel at **±25 mm**, steering centered and **21 keys**. Click **Check full travel**. Expect **Clear throughout**. Try **300 mm** to see a shortfall. **Show threshold pose** moves to the observed shortfall with tire **Stop** turned off.

The continuous check covers one selected pair on a prescribed heave path. It solves equal wheel heights at the keys and moves both lower arms linearly in angle between adjacent keys. At every probe the linkage closes and MacCad measures the actual rigid solids. An interval is clear only when the gap exceeds the requested clearance plus bounds on how far both solids can move. Otherwise the interval is subdivided. Near grazing, a toggle or a tight gap, increase the probe budget or narrow the travel. **Unresolved** leaves part of the path unchecked. Changing the key count changes the path slightly. This check is independent of tire **Stop**, which still checks sampled poses against an envelope.

Use `maccad_suspension` with `action: "continuous"`, the document and revision, `pair` containing two active body IDs, `travel: 25`, `rack: 0`, `count: 21`, `clearanceMM: 25` and `budget: 150`. The result under `continuous` has a `status` of `clear`, `contact` or `unresolved`. A contact means the threshold was reached, even if overlap volume is zero. The first possible shortfall lies between `clearThroughMM` (or the start if absent) and `hit.travelMM` when present. The travel coordinate interpolates between keys. Use `hit.positiveMM` and `hit.negativeMM` for the solved wheel displacements. `closestProbe` is the smallest gap measured at the probes. The true minimum can be smaller.

### Close a four-bar linkage

Open a copy of [Rivola](../Examples/collections/mechanisms.md#271-rivola-four-bar), recall **Rivola** and return to Model. Choose **Assembly Constraints…**. The diagram shows the two grounded pivots as squares and the three moving groups as numbered links. Each group can contain several bodies. Motion keeps the group's collars, pins and inlays together.

![Four hinged joints and three moving rigid groups](../Examples/screenshots/271-linkage.png)

1. In **XY**, drag the mint or cyan hinge between links 1 and 3 until link 1 stands straight up. The opposite arm swings by the same angle. The perforated bridge translates without rotating. The header still reads **1 degree of freedom**.
2. Choose **Apply** and compare with the [upright pose](../Examples/screenshots/271-sweep.webp). Reopen the editor to drag farther, or choose **Reset pose** and **Apply** to return to the authored starting geometry.
3. To build a new linkage, use **Rigid groups → New group from body…**, then **Attach another body…** for any hardware that moves with the same link. Leave the base outside all groups. Under **Constraints**, choose a type and click **Add**. Pick the endpoints and enter XYZ anchor coordinates in the original assembly, in millimeters. Choose **Ground** for an endpoint fixed in space.

**Spherical** joins points with three rotations free. **Universal** also keeps two shaft axes perpendicular. **Hinge** aligns the two axes. **Parallel** aligns directions only. **Fixed** joins two points and locks the relative rotation at the authored orientation. **Slider** locks orientation while allowing travel along the first axis. **Distance** fixes the gap between anchors. **Offset** fixes the signed displacement along the first axis while leaving the other coordinates free.

The solver works on all the links together. A drag requests a reachable position. If a handle cannot reach the pointer, the hard constraints take priority. The header counts independent motions near this pose. A group's own freedom count describes how it can move within the whole linkage. A redundant row adds no new restriction. If a loop cannot close, check the numbered rows and try a nearby starting pose. Use each moving body in only one group. Bodies already controlled by ordinary assembly joints, screw drives or following a fitted placement need their existing placement released first.

[Repeat the exact movement through MCP](mcp.md#solve-a-closed-mechanism).

## Move a joint by hand

Open a copy of [215 Saros Crank](../Examples/collections/clocks.md#215-saros-crank). Turn the red grip through a quarter circle. The grip, its post and the crank move together around the small bore while the gear stack stays put.

[![The Saros crank after a quarter turn, with Move Joint controls in the inspector](../Examples/screenshots/215-saros-move-joint.webp)](../Examples/screenshots/215-saros-move-joint.webp)

1. Choose **Model → Move Joint**. In the inspector, select **Crank swing** and choose **View → Swing plane**. You can also start from the **Motion** menu in the workspace. MacCad starts with the selected body’s saved motion when possible.
2. Drag the cyan ring or a moving part. The white mark shows where you started. Drag the background to orbit and Shift-drag to pan. If the ring is edge-on, choose **View → Face the shaft** in the inspector. Choose **View → View from the side** to follow a slider. Use the slider or enter **90** in the angle field and press Return for a precise quarter turn.
3. Press **Cycle** to reverse at both limits. At 1× a one-way stroke takes six seconds. Try 0.25× to inspect the mechanism slowly. **Pause** or release the mouse to solve the current pose and check it for overlap. Orange indicates a travel limit.
4. **Reset** returns to the saved position. **Cancel** leaves the model unchanged. **Apply** stores the checked position as a single undoable edit. Save the model to keep it.

| Try this mechanism | What moves |
| --- | --- |
| [Acrux incline gauge](../Examples/collections/inspection.md#128-acrux-incline-gauge) | Drag the arrow along the incline. **Climb** stops at 24 and 74 mm. |
| [Carina helical dial](../Examples/collections/clocks.md#132-carina-helical-dial) | Turn from 90° to 180°. The dial rotates a quarter turn and rises 3 mm. |
| [Meridian screw lift](../Examples/collections/mechanisms.md#try-the-meridian-screw-lift) | Drag the nut or turn the handwheel. Going from −360° to 0° moves the nut, guard and carriage 10 mm along the shaft. |

Move Joint previews one saved motion at a time. Switching joints drops the uncommitted pose. For a moving branch with dependent alignment constraints, use **Assembly Motion…** to solve each position. Use [Motor Drive](#run-a-motor-drive) to play a transmission.

### Stop at contact

Open [Saros Contact Stop](../Examples/collections/clocks.md#220-saros-contact-stop), choose **Model → Move Joint** and enable **Stop at contact**. Enter **180°**. The grip should stop at the trip pin even though it would clear the pin at 180°. Drag back toward the white start mark to release it. Try **Cycle** for the same stop during playback.

Toggling the option restores the saved position. The first move in each direction checks the path to that travel limit, including hidden solids. The preview waits for this check, then reuses the verified range for dragging, typed targets and cycling. An orange contact stop identifies the limiting bodies and, when measurable, their gap at the retained position. An unresolved interval also stops motion, without claiming a collision. **Apply** stores the retained position and **Cancel** restores the original pose.

With contact stops off, releasing the mouse checks only the stopped pose. Use [Check Travel](solid-modeling.md#interpret-a-travel-check) to inspect the intervals or test a specific clearance. For automation, see [Enforce contact stops](mcp.md#enforce-contact-stops).

## Smart joints

Open a copy of [Saros Crank](../Examples/collections/clocks.md#215-saros-crank). Recall **Crank travel** and open **Model → Assembly Motion…**. Choose **Crank swing** and expand **Suggested joints**. The shaft passes through a bore offset from the center of the arm. Change **Angle** to **90°** and preview to see the grip follow the arm around that bore.

[![The Saros crank inspector shows two 9 mm rims, their seat coordinates and the one remaining rotation](screenshots/saros-smart-joint.png)](screenshots/saros-smart-joint.png)

### Find a joint

1. Choose **Add Joint → Smart Joint**. Choose a **Fixed Body** as the reference and a **Moving Body** to position. A fixed body can itself follow an upstream joint.
2. With **Type** set to **Automatic**, inspect **Suggested joints**. Click a match to preview its anchors. For a shaft and bore, compare the diameters, seat coordinates, radial clearance and insertion depth. A negative axial offset inserts the shaft. Clearance here measures only the selected rims.
3. To control the motion, choose a specific **Type**. For example, change a suggested hinge to **Concentric** to allow axial slide as well as rotation. For planes you can pick the two faces directly in the viewport. For a **Distance** constraint, enter **Separation** in document units.
4. Choose **Preview** and check the highlighted parts for interference. Choose **Apply** and save the document. When dimensions change, MacCad resolves the saved references again. If a cut removes a reference, edit the joint and choose a replacement.

### Rebuild a missing relationship

Use a disposable copy and the original dimensions. In **Assembly Motion**, choose the joint below, click **Remove Joint**, then preview and apply. Reopen **Assembly Motion** and choose **Add Joint → Smart Joint**. Select these bodies and click the suggested match. Preview and apply again.

| Example and joint to remove | Fixed Body | Moving Body | Match to choose |
| --- | --- | --- | --- |
| [Saros Crank](../Examples/collections/clocks.md#215-saros-crank) · Crank swing | Crank spindle | Pierced crank | Ø9 mm hinge at −4.6 mm axial offset |
| [Alhena](../Examples/collections/gears.md#216-alhena-gear-cluster) · Mesh · Output wheel | Center wheel | Output wheel | Gear Mesh at 72 mm centers |
| [Capella](../Examples/collections/hardware.md#217-capella-bearing-carrier) · Socket B | Carrier | East screw | Fastener at (30, 0, 10) mm |

The moving part returns to its original location. In Capella, **Socket A** still occupies the west seat, so only the east seat should appear for the screw.

### Read the freedom indicator

The six marks count independent motions relative to the fixed body. **U** and **V** are translations along the plane, **Normal** is a translation perpendicular to it and **Spin** is rotation about the axis. These describe the relationship. Use a moving joint for an interactive travel control.

| Type | What MacCad maintains | Free motions |
| --- | --- | --- |
| Concentric | Align circular axes and retain axial position. A shaft must fit its bore. | Slide and spin |
| Coincident | Bring opposing planes together without centering their faces. | U, V and spin |
| Parallel | Align plane normals in the nearer direction while keeping the moving face center in place. | U, V, normal and spin |
| Tangent | Set two parallel round parts an outside radius sum apart along the line between their axes. | Slide, spin and orbit |
| Distance | Keep opposing planes at a signed separation along the fixed face normal. | U, V and spin |
| Gear Mesh | Center the face widths, set pitch distance and turn a tooth into a gap. | None independent of the driver |
| Fastener | Center a socket screw in a hole and seat the underside of the head. | None |

**Gears.** Start with two native gears near the desired line of centers. Choose the driver first. Match module, pressure angle, tooth style and absolute helix angle. External gears need opposite hands. A ring and pinion need the same hand. Automatic spacing requires zero profile shift. Try changing [Alhena](../Examples/collections/gears.md#216-alhena-gear-cluster) from 28 to 34 output teeth and inspect the 78 mm center distance. For timed playback use [Motor Drive](#run-a-motor-drive).

**Bearings and screws.** Use parallel ends with complete circular boundaries. In [Capella](../Examples/collections/hardware.md#217-capella-bearing-carrier), compare the fixed sleeve with the concentric spindle. For a socket screw, choose the plate first and the screw second. MacCad skips occupied seats and recalculates shank depth when length changes. Check the surrounding solids and the far side of the hole in Preview.

**Conflicts.** Each moving body takes one placement relationship. Edit its existing joint to change how it moves. To break a cycle, choose a reference outside the moving body’s followers. If two screw joints name the same seat, choose a different hole for one screw. A shaft larger than its bore requires a dimension change. Review a failed joint before moving its followers.

[Suggest the same relationships through MCP](mcp.md#suggest-assembly-joints)

## Choose between a joint and a parameter

Use **Assembly Motion** when you want to move existing parts through a range and check the space they sweep. Use **Model → Parameters…** when changing the mechanism also changes its geometry.

- **Turn and lift one part.** In [Carina](#turn-and-lift-the-carina-dial), a helical joint turns the rotor and lifts it along the same axis. Change **Lead** to change the distance traveled per revolution.
- **Turn one part to move another.** In [Meridian](../Examples/collections/mechanisms.md#try-the-meridian-screw-lift), preview **Screw Angle** from −360° to 0°. The screw rotates while the nut and carriage drop 10 mm. See [how to connect a screw drive](solid-modeling.md#drive-a-lead-screw-and-nut).
- **Rebuild a gear train at a chosen angle.** In [Ankaa](whats-new.md#check-a-planetary-drive), `sun_angle` drives tooth phases through formulas. Use [Check Groups](inspection-and-exchange.md#compare-groups-of-bodies) at each position of interest. Changing a parameter does not run a travel check between positions.

For a physical winding, use [Helical Coil](solid-modeling.md#wind-a-helical-coil). To place successive copies of a part around an axis at different heights, use [Helical Body Pattern](solid-modeling.md#pattern-bodies-along-a-helix).

## Turn and lift the Carina dial

1. Open a copy of [Carina Helical Dial](../Examples/132%20Carina%20Helical%20Dial.maccad). Under **Model → Assembly Motion…**, select **Dial lift**. The saved angle is **90°**. The **12 mm/turn** lead gives **3 mm** of axial offset.
2. Set **Angle** to **180°** and choose **Preview**. The rotor, needle and crown rotate another quarter turn. The axial offset reaches **6 mm** while the bezel stays in place. Orbit to a low angle to see the lift.
3. Choose **Adaptive → Check Travel** and expand **Sampled Positions** to compare angles and axial offsets. **Quick** checks five positions. Adaptive also bounds the curved sweep between samples and refines uncertain intervals. An unresolved interval still needs investigation. See [how to interpret the report](solid-modeling.md#interpret-a-travel-check).
4. Choose **Apply** to save the new pose or **Cancel** to keep the original.

## Create a helical joint

Choose **Add Joint → Helical**. Pick the fixed and moving bodies and a planar face on each. At zero, the face centers meet and their normals oppose. The fixed face normal defines the positive axis. Use [clocking edges](solid-modeling.md#orient-a-joint-with-two-edges) to set the starting orientation. The faces define the motion, so the solids can be unthreaded.

Enter **Lead** in the document's length units per turn. Positive angles follow the right-hand rule. A positive lead advances along the positive axis. A negative lead reverses the axial movement. The axial offset is the angle in degrees divided by 360, multiplied by the signed lead.

The default range is 0° to 360°. Limits can extend ten turns in either direction. The magnitude of the lead must be between 0.001 and 100,000 mm per turn. The end positions must stay within 100,000 mm of zero. Check travel again when changing the lead. MacCad uses the proposed lead throughout the check.

## Drive a helical joint with MCP

Call `maccad_list_motions` to obtain the document revision and the `motionID` of **Dial lift**. Read `leadMMPerTurn` and `axialOffsetMM` in millimeters. Angular positions and limits use radians.

For a read-only check, send these arguments to `maccad_check_travel` on a freshly opened copy of Carina. Substitute the current document ID and revision.

```json
{
  "document": "<document ID>",
  "revision": 1,
  "motionID": "41850b7e-af4e-4a93-b121-4f1d4fa5d420",
  "target": 3.141592653589793,
  "adaptive": true
}
```

The first and last samples report `axialOffsetMM` of 3 and 6. Review `travelStatus` and `intervals`. To preview the new pose, use the same arguments without `adaptive` in `maccad_set_motion`. Inspect the proposed bodies and [apply or cancel the plan](mcp.md#preview-and-apply-a-modeling-plan).

To define the relationship, use [joint face selectors](mcp.md#define-and-edit-assembly-joints) and supply `"kind": "helical"` and a signed `leadMMPerTurn` in `maccad_create_joint`. The same two fields convert an existing joint using `maccad_edit_joint`. To change an existing helical lead, supply only `leadMMPerTurn` alongside the document, revision and joint ID.

## Run a motor drive

[Atlas](mechanical-design.md#try-the-mechanism) shows the new **Worm wheel** stage. Drive an external gear from a native lead screw on a perpendicular, offset axis. The screw’s hand, starts and the gear’s tooth count determine the signed ratio. The relationship drives motion without validating tooth contact.

Open a copy of [Monarch Open Drive](../Examples/collections/lathe.md#209-monarch-open-drive) and click **Play Drive**. At **30 RPM** the spindle makes three turns in six seconds and the carriage advances **24 mm**. In 0.7.0, use the slider and **Close** in the Motor Drive panel. In the [adaptive workspace](getting-started.md#navigate-the-adaptive-workspace), the model fills the window.

[Measure clearance during a drive](mcp.md#check-a-running-gear-mesh) through MCP. Choose two bodies and a time range, or check one tooth pitch on a saved gear pair. Use the returned motor position to inspect the closest sampled gap.

### Find a tight spot during a turn

Open [Pyxis Corner Gauge](../Examples/collections/inspection.md#91-pyxis-corner-gauge). Its steel pin passes a rounded corner less than a quarter millimeter away.

1. Choose **Motion → Edit Motor Drive → Clearance**. Pyxis recalls **Orbit pin** and **Radius stop** from the saved full-turn check. The 0.10 mm minimum clears.
2. Enter **0.13** in **Min mm** and choose **Check Full Drive**. The motor pauses near 98.44° with a measured gap of about 0.12532 mm. This misses the requested minimum while still leaving space between the parts.
3. Choose **Widest** to see where the parts separate, then **Tightest** to return. Click anywhere on the graph to visit the nearest measurement. Close the panel to restore the original pose. Close without choosing **Update Check** to leave the saved limit intact.

![The native Clearance tab showing the saved Pyxis check over a full turn](screenshots/pyxis-motor-clearance.png)

The graph shows measured gaps across the selected travel. Dashed lines mark your limits. Light green shading marks the acceptable range. The line connects the samples for orientation. The strip beneath it marks verified intervals in green, intervals touching failed measurements in red and unresolved intervals in orange. Use **Check first unresolved interval** to spend the selected budget on that portion alone. A result for a smaller range only describes that range.

**Stages → Check for Collisions** offers [sampled and continuous checks](#check-for-collisions) across the assembly. **Clearance** follows one pair between positions and treats contact as a failure. Select a moving part or a follower, then any other body, including a hidden one. Leave **Max mm** blank to check just the lower limit. Use **Save Check** to keep a full-drive result as a requirement or [set the same limits through MCP](mcp.md#check-clearance-between-motor-positions).

For a check that covers a complete orbit, open [Hyperion](../Examples/collections/gears.md#229-hyperion-planetary-drive) and choose **Motion → Edit Motor Drive → Clearance**. The first planet can spin and orbit without moving along Z. Its bottom face stays **4 mm** above the back plate. MacCad uses that separation to verify the **3.9 mm** minimum between the two measured endpoints. The separation sets a lower bound. A maximum gap can still require more measurements.

![Hyperion’s fixed Z separation during one orbit](screenshots/hyperion-plate-gap.png)

### Check a spindle journal through two turns

Open a copy of [Achernar Spindle](../Examples/collections/machine-tools.md#225-achernar-spindle) and choose **Motion → Edit Motor Drive → Clearance**. The journal has a 40 mm outside diameter and turns in a 40.06 mm bronze liner. Half the diameter difference gives **0.030 mm** radial clearance.

![The measured gap inside the green band between 0.015 and 0.045 mm](screenshots/achernar-running-gap.png)

The X-axis label means MacCad confirmed that spinning the journal preserves its solid geometry. The two endpoint measurements and that geometric check cover the full 720° turn. Other parts of the spindle still need their own checks.

1. Close the motor editor. Change `journal` in **Model → Parameters…** to **40.04 mm** and run **Model → Design Checks…**. The 0.010 mm gap falls below the minimum. Undo.
2. Change `bore` to **40.10 mm**. The 0.050 mm gap exceeds the maximum. Undo to restore the running fit.

[Try the same checks through MCP](mcp.md#check-clearance-between-motor-positions).

#### Test an offset spindle axis

On a fresh copy of Achernar, choose **Motion → Edit Motor Drive → Stages**. Under **Custom center (mm)** set **Y** to **0.005**. Leave X and Z at zero. Switch to **Clearance**. The journal’s center now describes a circle 0.010 mm in diameter. Its measured gap at 180° is **0.020 mm**, still within the saved limits.

![Three measurements over two turns show a minimum running gap of 0.020 mm](screenshots/achernar-offset-gap.png)

Return to **Stages** and set **Y** to **0.010**. This time **Clearance** finds a **0.010 mm** gap at the same angle, below the 0.015 mm requirement. Click **Tightest** to inspect that position. Close without saving to restore the centered axis.

| 0.005 mm axis offset | 0.010 mm axis offset |
| --- | --- |
| [![The 0.020 mm gap passes](screenshots/achernar-offset-clear.png)](screenshots/achernar-offset-clear.png) | [![The 0.010 mm gap fails](screenshots/achernar-offset-violation.png)](screenshots/achernar-offset-violation.png) |

[Try the same exercise over 32 turns through MCP](mcp.md#check-an-eccentric-shaft). This is a geometric test of rotation about a displaced axis. Bearing deflection and load effects are outside its scope.

### Keep more than one drive check

On a copy of Hyperion, add a second check to cover the carrier.

1. In **Clearance**, choose **New check** from the **Check** menu. Set **Moving** to **Planet carrier** and **Against** to **Back plate**.
2. Set **Min mm** to **0.6**, leave **Max mm** blank and set **Budget** to **9**. Choose **Check Full Drive**. The carrier stays about **0.667 mm** above the plate. Try **0.7** to see both measured endpoints fail, then restore **0.6** and run again.
3. Enter **Carrier to back plate** as the name and choose **Save Check**. Save the document. **Model → Design Checks…** now checks both the planet and carrier.
4. Reopen **Clearance** and choose either saved pair in the **Check** menu. To revise one, change its limits, recheck the full drive and choose **Update Check**. Undo once to revert that edit. Changing either body starts a new check.

**Budget** limits each adaptive check to 2–61 measurements. The document allows 64 requested drive measurements across all saved checks, including tolerance corners. A failed check can be saved as a target for a repair. To save a check after refining an interval, rerun the full drive. Save motor edits first. Checks scoped to a tooth, a partial drive or tolerance corners stay available through MCP.

### Export a drive clearance PDF

On [Achernar](../Examples/collections/machine-tools.md#225-achernar-spindle) choose **Motion → Edit Motor Drive → Clearance**. Wait for the full-drive check, enter **Achernar / Running journal** in the name field, then choose **Export PDF…**. The name sets the title on this export. Close without updating the saved check to leave the model unchanged.

[Open the verified Achernar sheet](../Examples/drawings/225-achernar-clearance.pdf) · [Compare a Pyxis shortfall at 98.4375°](../Examples/drawings/91-pyxis-clearance.pdf)

To reproduce the Pyxis result, use the **0.13 mm** minimum in [Find a tight spot during a turn](#find-a-tight-spot-during-a-turn). Choose **Check Full Drive** before exporting. The sheet marks the limiting measured pose and magnifies the gap when MacCad can resolve a section. Contact and overlap get a body view and a numerical result.

The dots show measurements, and the strip below the graph shows which intervals were verified. **Unresolved** means at least one interval still needs checking. **Verified** covers only the selected pair and range at that model revision. Regenerate the PDF after editing. Save any drive changes before exporting. [MCP can also export a preview or study row](mcp.md#export-a-drive-clearance-pdf).

### Check how much space the drive needs

Open a copy of [Mintaka Travel Case](../Examples/collections/products.md#240-mintaka-travel-case). Choose **Motion → Edit Motor Drive → Space**. MacCad recalls the case and gap from the first simple full-drive check. The blue trail shows intermediate positions, gold shows the end pose, and the dashed outline includes the gap.

![Mintaka's rack travel and the six spare margins in the Space tab](screenshots/mintaka-motor-space.png)

1. With **Motion enclosure** selected, enter **2.5** in **Gap (mm)** and click **Measure**. The two ends and top each fall short by 0.5 mm. A red edge indicates a measured shortfall. An amber edge means the available measurements could not prove fit.
2. Try **1.5 mm**. The smallest spare margin becomes **0.5 mm**. Rename the check to **Rack travel** and choose **Update Check**. Reopen **Model → Design Checks…** to see the new requirement. Undo once to restore the original.
3. For a mechanism without a case, choose **Space needed only** and click **Measure**. Read width, depth and height in X, Y and Z order. This covers all motor stages and followers. The [case sizing guide](mechanical-design.md#size-a-case-around-a-motor-drive) explains how to include stationary supports as well.

Choose a stationary rectangular enclosure to enable **Save Check**. You can measure an experimental drive before saving it. Save the drive and reopen Space to keep its check. Custom selections, interval settings and tolerance checks stay separate. A passing case check does not test collisions between the moving parts.

### Follow the power feed

These playback controls require MacCad 0.8.0 or later. For the 0.7.0 controls, see [Find the motion commands](#find-the-motion-commands).

1. Pause playback and choose **Power feed** from the camera menu at the upper left. Drag the slider to **2.4 s**. The carriage has traveled **9.6 mm** of its **24 mm** stroke.
2. Switch to **Gear quadrant** to see the same instant at the headstock. Switching cameras during playback uses the saved angle and framing. To recall a view’s Studio lighting too, finish playback and use **Saved Views**.
3. Choose **0.5×** in the speed menu, turn on **Loop** and press **Play**. A complete pass now takes twelve seconds to watch. The timeline still runs from 0 to 6 seconds.

![Power feed paused at 2.4 seconds with 9.6 mm of carriage travel and the playback controls along the bottom](screenshots/workspace-playback.png)

| To do this | Choose |
| --- | --- |
| Study motion at a different speed | **0.25×**, **0.5×**, **1×**, **1.5×** or **2×**. Speed and looping affect this preview only. |
| Change the saved motion | **Edit Drive** pauses at the current position. Set **60 RPM**, replay, then choose **Save Drive** for a three-second stroke. |
| Make a movie | **Export → Motor drive** uses the saved RPM and turns. [Choose a camera and export an MP4](#export-a-movie). |
| Restore the assembled pose | **Done** or **Esc**. Starting playback from Studio temporarily switches to Model and returns to Studio when you finish. |

For a drive with multiple linear stages, **Travel** shows the first one. Hover over the distance to see the body name.

### Find the motion commands

[![Monarch in Model with Play Drive and Motion beside Saved Views in the upper right](screenshots/monarch-motion-controls.png)](screenshots/monarch-motion-controls.png)

**Play Drive** appears when the model has a saved motor drive. To create one, use **Motion → Set Up Motor Drive**. In a compact window, choose **Views → Motion Setup…**. If playback is unavailable, return to **Model**, close Section and Blueprint and finish any active edit. You can also press **⌘K** and search for `play`, `animate` or `video`.

| What you want to do | Choose in Motion |
| --- | --- |
| Turn a shaft or drive gears together | **Set Up Motor Drive** or **Edit Motor Drive** |
| Try a hinge, slider or screw drive | **Assembly Motion** |
| Pull an assembly apart | **Set Up Exploded View** or **Play Exploded View** |
| Make an MP4 | **Export Animation…** |

[![Motor Drive settings and movie export in MacCad 0.7.0](screenshots/monarch-motor-drive.png)](screenshots/monarch-motor-drive.png)

On Monarch the 20-tooth input drives a 30-tooth idler and a 40-tooth output. Three input turns produce 1½ output turns. At 16 mm per output turn, the carriage travels 24 mm regardless of speed. **Save Drive** records changes as one undoable edit. Save the document to keep the study between sessions.

### Turn the crank on Saros

Open [Saros Orrery](../Examples/collections/clocks.md#214-saros-orrery). One crank turns four pinions stacked on a common shaft. Each pinion drives its own wheel and a nested shaft carrying a planet. A separate orbit stage moves the Moon around Earth. The planetary speeds approximate their relative periods. The Moon follows a prescribed motion of 13.37 turns per Earth year.

1. Choose **Play Drive**, then **Hand Crank** beside the camera menu. This pauses playback. Choose **Time machine** or the overhead **Celestial** view. If the shaft is edge-on, turn the camera until you can see the ring.
2. Press **Rewind** and drag anywhere on the cyan ring clockwise. The dot follows the handle. At **−120°** the timeline reads **2 s** and Earth has moved 90°. Drag backward to retrace the motion. The crank stops at either end of the study.
3. Press **Play** to resume timed playback. Choose **Edit Drive** and change **RPM** from **−10** to **−20**. The same 1⅓ crank turns now take four seconds. **Save Drive** keeps the change.

[![Saros at 2.4 seconds with the cyan crank ring around the input shaft and the angle at −144°](screenshots/saros-hand-crank.png)](screenshots/saros-hand-crank.png)

In this view, another 24° of clockwise travel has moved the timeline from **2 s** to **2.4 s**. To see the Moon up close, finish playback and recall **Lunar carriage**. For the [eight-second movie](../Examples/videos/saros-orbit.mp4), use the original speed, recall **In motion** and export **Motor drive** at **24 fps**.

### Build a transmission

1. Choose **Motion → Set Up Motor Drive** or **Model → Motor Drive…**. Choose the first **Body**, its world **Axis**, **RPM** and **Turns**. Positive rotation follows the right-hand rule. Negative RPM reverses the input. Set **Custom center (mm)** if the automatic center misses the shaft. Enter a point on the axis in world coordinates.
2. Expand **Move together** and filter by name to include a chuck, its jaws or a timing mark. A moving body can belong to only one stage.
3. Use **+** to add a stage. Pick the driven **Body**, an earlier rotating stage under **Driven by**, and a **Link**. The minus button removes the last stage. Branches can share a driver. A native gear included under **Move together** can also drive a branch. It shares the shaft speed and supplies its own pitch diameter. In Saros the 27-tooth Earth pinion drives the 36-tooth Earth wheel, which turns three quarters of a revolution in the opposite direction per crank turn.
4. Check the signed RPM or mm/min below the stage settings. Use **Reverse direction** to flip one branch. A native gear supplies its pitch diameter. For other wheels, enable **Manual pulley diameter** and enter the pitch diameter in millimeters. Update manual values when you resize a pulley.

| Link | Result for one turn of its driver |
| --- | --- |
| [Gear mate](../Examples/collections/lathe.md#205-monarch-change-gear-train) | Driving pitch diameter divided by driven pitch diameter, in turns. Two external gears turn in opposite directions. A pinion and an internal ring turn together. |
| [Open belt or Crossed belt](../Examples/collections/gears.md#174-algedi-belt-drive) | The same diameter ratio. An open belt preserves direction and a crossed belt reverses it. |
| [Rack and pinion](../Examples/collections/gears.md#144-mintaka-opposed-racks) | Travel equals π times the pinion pitch diameter along a perpendicular axis. Reverse one rack on an opposed pair. |
| [Linear feed](../Examples/collections/lathe.md#204-monarch-toolroom-lathe) | The distance entered in **mm / turn** along the chosen travel axis. |
| [Planet carrier](#drive-a-planet-carrier) | Sun tooth count divided by the sum of sun and ring tooth counts, with the ring stationary. |
| [Planet gear](#drive-a-planet-carrier) | One orbit and a spin of 1 minus the ring tooth count divided by the planet tooth count, in turns. |
| [Orbit](#turn-the-crank-on-saros) | The selected center travels around the **Carrier** once. **Spin turns** sets the body's own rotation against the fixed model. |

For **Orbit**, select an earlier fixed-axis stage or one of its native gears as the **Carrier**. Set a parallel axis and use **Custom center (mm)** to locate the moving pivot in the starting pose. Set **Spin turns** to **0** to hold the body’s orientation as it travels or **1** to turn with the carrier. **Reverse direction** reverses the spin alone. Add the parts riding on this pivot under **Move together**. An orbit ends its branch.

Use parallel axes for wheels and matching modules for meshing teeth. MacCad applies motion to the starting arrangement. Place the parts, phase the teeth and model the belt path before playing. The study preserves the modeled geometry and does not calculate forces, slip or belt deformation.

### Drive a planet carrier

[![Hyperion’s five planets and fixed ring](../Examples/screenshots/229-hyperion.png)](../Examples/videos/229-hyperion.mp4)

Open [Hyperion](../Examples/collections/gears.md#229-hyperion-planetary-drive). Select **Satellite 1 · 20T** and choose **Motion → Edit Motor Drive**. The editor opens on that gear. Select its carrier under **Stage** to see which parts set its speed. Selecting a follower opens the stage it rides with.

| Carrier | Planet |
| --- | --- |
| ![Carrier driven by the sun with a fixed ring at 10 RPM](screenshots/hyperion-carrier.png) | ![First planet showing spin of minus 20 RPM](screenshots/hyperion-planet.png) |

To set up your own assembly, use [the MCP generator](mcp.md#design-a-planetary-reducer) or start with positioned, straight, unshifted spur gears with matching module and pressure angle.

1. Drive the external **sun** around its shaft. Center the stationary internal **ring** on the same shaft. Give the sun and ring parallel axes.
2. Add the carrier plate with **+**. Choose **Planet carrier**, select the **Sun gear** and **Fixed ring**, and choose the shaft axis. Include the planet pins under **Move together**. Keep the ring out of moving stages.
3. Add each planet separately. Choose **Planet gear** and the plate under **Carrier**. Put timing marks for that gear under **Move together**. Each planet needs half the difference between the ring and sun tooth counts. Set its center at the sum of the sun and planet pitch radii, with both tooth faces engaged.
4. Check the speeds and press **Play**. Save the drive when ready. On Hyperion, **40 rpm** at the sun gives **10 rpm** at the carrier. Each planet spins at **−20 rpm** relative to the case. Reverse the sun to reverse the assembly.

The links derive motion from the gear sizes and positions. They leave the starting tooth phase as modeled. Inspect the initial fit and check for collisions before relying on the motion.

### Shift a planetary drive

Try [Antikythera](../Examples/collections/gears.md#241-antikythera-precision-gearbox) in **Motion → Edit Motor Drive**. Select a carrier and change **Link**. In **Planet carrier** the ring is fixed. In **Carrier · Direct drive** the ring brake is released and the ring, carrier and sun rotate together. The planets keep their angular orientation relative to the carrier. Only the kinematic state changes. Save to keep the selection, or use Undo to reverse it.

| Input carrier | Output carrier | Output at 90 rpm input |
| --- | --- | ---: |
| Reduction | Reduction | 7.50 rpm |
| Reduction | Direct | 24.55 rpm |
| Direct | Reduction | 27.50 rpm |
| Direct | Direct | 90.00 rpm |

Through MCP, use `maccad_motor` with `action: "status"`. Change the selected carrier stage’s `kind` from `carrier` to `lockedCarrier` in the returned drive. Retain its `fixedRing` ID. Resolve the modified drive before saving it at the current revision. The returned stage ratios multiply input speed. A locked ring belongs to that moving stage, so omit it from other stages. Use the current app to reopen a saved direct-drive design.

### Synchronize independent tracks

[![Aurelia’s balance rim and pallet fork under the seconds hand](../Examples/screenshots/218-aurelia-escapement.webp)](../Examples/videos/218-aurelia.mp4)

Open [Aurelia](../Examples/collections/clocks.md#218-aurelia-chronograph), recall **Escapement** and press **Play Drive**. The wheel train runs continuously. The balance swings through 104° and back twice a second while the pallet fork alternates between two held positions. At the end of the six-second study, the elapsed counter advances one index.

Give a balance wheel its own rhythm while the gears run continuously. Open **Edit Motor Drive**, use **+** to add a stage, select the wheel and choose **Rotation track** under **Link**. Choose the axis and set **Custom center (mm)** if the wheel is off center. Use **Move together** for the spokes, hand or other parts fixed to this wheel.

1. Set the motor to **15 RPM** and **1 turn** for a four-second study. Set **Cycles** to **2** on the wheel.
2. Choose **Smooth**. Keep the endpoints at 0° and set the middle key at 50% to **60°**. Scrub to one second. The wheel has swung 60° while the motor has advanced 90°. At two seconds the wheel is back at its starting position and the motor has completed half a turn.
3. Add a **Slide track** for a push button, with positions in millimeters. Insert keys with **+** beside an existing key. Set consecutive keys to the same position to hold the button down. **Linear** keeps a steady speed between keys. **Smooth** slows to a stop at each key.
4. Choose **Save Drive**. **Play Drive**, the hand crank, [movie export](#export-a-movie) and [MCP](mcp.md#synchronize-independent-tracks) use the same clock.

Track values are offsets from the saved pose. Each cycle spans 0–100% in strictly increasing time order. A repeated track must return to zero or end on a whole turn. Negative RPM reverses the motor train. **Reverse direction** on a track negates its own offsets.

### Check for collisions

Choose **Motion → Edit Motor Drive → Stages** and scroll to the collision controls. Leave **Sampled** selected for a quick overlap check. Choose **2–61 sample positions** and press **Check for Collisions**. The check includes both endpoints, tests solid overlaps and pauses at the first overlap or incomplete check. Close the preview to return to the assembled pose. A clear result applies only at the sampled positions. Closely spaced samples can help find brief contacts. An incomplete check leaves some pairs unresolved.

With **Continuous**, enter a **Running gap (mm)** and press **Check for Collisions**. Leave **Watch** on **All moving bodies** to check moving bodies against each other and the frame, including hidden parts. To investigate one part despite intended contacts elsewhere, choose that body or follower under **Watch**. A pair fixed in the same rigid group may touch internally, but overlapping material still blocks it. For other pairs the gap must exceed your setting by more than 0.0000001 mm. Zero checks for contact.

- **Clear** means the full drive passed. MacCad compares endpoint gaps against bounds on how far the parts can travel between them. It subdivides uncertain intervals in time order, including reversals, orbits and repeated turns.
- **Blocked** pauses at an observed violation. **Show violation** returns to that pose. The displayed time range brackets the first violation in the selected scope. If refinement stopped early, the pair shown may be a later witness.
- **Unresolved** means some travel remains unchecked. Increase **Pair probes** if MacCad exhausted the budget. The budget counts individual solid distance measurements, so a complex assembly may require many more probes than a two-body drive.

[![The steel orbit pin reaches its running gap limit at the rounded stop](../Examples/screenshots/91-pyxis-sweep.webp)](../Examples/screenshots/91-pyxis-sweep.webp)

Try [Pyxis](../Examples/collections/inspection.md#91-pyxis-corner-gauge) with **Watch → Orbit pin**. A **0.10 mm** running gap clears the full turn. Raise it to **0.13 mm** to catch the first shortfall about **1.635 seconds** into the drive. The pin still has space to turn. The gap is smaller than requested. [Run the continuous check through MCP](mcp.md#check-a-continuous-drive).

### Repeat the Antikythera motion checks

[Check the saved results](../Examples/studies/241-antikythera-motion.json) against the SHA-256 of the [gearbox](../Examples/collections/gears.md#241-antikythera-precision-gearbox) manifest. From the repository root run `python3 Scripts/verify-antikythera.py /Applications/MacCad.app/Contents/MacOS/MacCad` with a build that supports locked carriers. It uses an independent copy. For [background verification](development.md#build-and-test) on a current source build, run all four sweeps and compare the result with the saved report.

```sh
MACCAD_BACKGROUND_TESTS=1 python3 Scripts/with-maccad-scratch.py \
  python3 Scripts/verify-antikythera.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad
```

A rigid group can reuse an internal overlap check after a complete, collision-free pose. Each position still checks the group against other moving bodies and the frame. MacCad uses conservative radial bounds and tooth profiles to exclude separated gear pairs. When separation is uncertain the solid kernel measures the overlap.

| Input carrier | Output carrier | Input turns | Output at 90 rpm | Clear samples |
| --- | --- | ---: | ---: | ---: |
| Planetary | Planetary | 12 | 7.5 rpm | 60 |
| Planetary | Direct | 11/3 | 24.55 rpm | 60 |
| Direct | Planetary | 36/11 | 27.5 rpm | 60 |
| Direct | Direct | 1 | 90 rpm | 60 |

Each sweep includes both ends of one complete output revolution. MacCad tests for positive-volume overlap at those poses. This leaves gaps between sample positions. It does not assess tooth loading, lubrication or clutch engagement under power.

## Export a movie

With a saved drive, use **Export Animation…** in the motor editor. To use a specific camera, close the editor, choose Model or recall a Photo Studio view, then choose **Motion → Export Animation…** or **File → Export Animation…**. Select a mode in the save panel and save the MP4. MacCad renders 1920 × 1080 H.264 at 24 fps with an opaque background.

- **Motor drive** uses the saved turns and RPM. Keep the duration between 0.25 and 60 seconds. For the [Monarch movie](../Examples/videos/monarch-power-feed.mp4), recall **Power feed** first.
- **Turntable** orbits the subject once and keeps the Studio separation. [Watch Spica rotate](../Examples/videos/spica-turntable.mp4).
- **Cinematic orbit** moves the camera through a return arc with a focus pull and moving reflections. Choose a Photo Studio rig first or use the Gallery default.
- **Cinematic cutaway** combines the section sweep with a moving camera, reflections and a focus pull. Select a housing before opening Export Animation and check **Ghost selected body** to render it as glass for the movie. The body keeps its original finish afterwards.
- **Section sweep** cuts into the assembled model and returns to the outside, playing the saved motor when present. Start above the model for a horizontal cut. Start from the front or side for a vertical cut. MacCad rebuilds the section at each frame.
- **Explode and assemble** follows the [saved layout](inspection-and-exchange.md#exploded-views) out and back. [Watch Spica come apart](../Examples/videos/spica-exploded.mp4).

For captioned installation steps, choose **Model → Assembly Lens → Assembly order** and select a target. A clear route enables **Export Installation…**. [Watch Janus](../Examples/videos/230-janus-install.mp4). Camera and layout exports default to six seconds. [MCP](mcp.md#run-a-motor-and-export-a-movie) can override timing and frame rate. The Spica movies use five and four seconds respectively.

## Check a service route

Can the battery slide out without taking an arm off? Open [357 Falco Pro II](../Examples/collections/transport.md#357-falco-pro-ii), choose **Model → Assembly Lens → Assembly order**, then **Service Route…**. A route is a temporary inspection. Checking it leaves the model assembled. If Assembly Lens already found a route, you can edit its moves here. Delete any extra rows before starting the exercise.

[![Falco Pro II with the latch lifted and the battery cartridge sliding out](screenshots/falco-pro-ii-service-route.png)](screenshots/falco-pro-ii-service-route.png)

1. Click the part name in the first row, search for **Battery cartridge**, select the whole group and confirm. Pick **+Y** and **Exit**, then **Check route**. The cyan pack catches the **Release tab** after about 1.7 mm. The red **Latch bar** and five ridges also obstruct a full exit. The illustration stops before the blocked move.
2. Choose **Add move**, select the **Pack latch** group and leave **+Z** and **Exit** selected. Click its up arrow to release the latch first. Check again. MacCad lifts the latch 31.3 mm and sets it aside before sliding the pack out 221.86 mm. Read the installation order below the illustration and use **Export Installation…** to save a captioned movie.
3. Change the battery row to **Move** and enter **100** mm. Add another move, keeping the same group, and choose **+Y** and **Exit**. Check again to see the cartridge partway out. The final leg starts at the new position. A different axis here lets you test a turn around an obstruction.

**Move** translates a rigid group by the stated distance. **Exit** pulls until the entire group clears the original assembly bounds by the exit margin (default 2 mm). Keep each group together until exit. You can specify up to nine moves. MacCad checks the continuous swept solids against the remaining bodies, even hidden ones. Contact is allowed. Amber indicates an unresolved check. Only a fully clear route earns an installation sequence. Check internal fits, tool room, joint release, cables and space beyond the model separately.

### Repeat a route through MCP

Open [Janus](../Examples/collections/mechanisms.md#230-janus-captive-slide) and send these fields with its document and revision to [`maccad_plan_removal`](mcp.md#plan-a-removal-sequence). The last two moves use the target group from the top-level `bodyIDs`.

```json
{
  "bodyIDs": ["28b76a5d-cb9d-47ec-8e60-16db4d9ad7c5"],
  "serviceSteps": [
    {"bodyIDs": ["5a348dd3-3d75-4a1f-9c68-c57583ca11bc"], "direction": "-y"},
    {"bodyIDs": ["b3aec38b-9d89-43f8-8e18-87bd32df0a0b"], "direction": "+z"},
    {"direction": "+x", "distanceMM": 5},
    {"direction": "+x"}
  ]
}
```

The cross key exits first, then the keeper pin. The slide advances 5 mm before completing its exit. Request `includeImage: true` and `page: 2` for the last leg. Compare `steps` with the reverse `installation`. Pass the JSON above as `removal` in [`maccad_export_animation`](mcp.md#make-an-assembly-or-removal-movie) with `mode: "removal"` and `sequence: "install"`.

Repeat the inspection with `variation: [{"name":"key_width","value":15}]`. Both throat pieces block the wider key on move 1. Inspect `stoppedAtStep` and `obstacles`. For a blocked move, read `firstHit.clearThroughMM` and `firstHit.hitByMM` as bounds on the travel from **that move’s start**. Only `localized: true` narrows the first obstruction to 0.01 mm or finds an overlap at the start. The 1,024-probe budget or uncertain geometry can leave a wider interval or no proven lower bound. The final entry of `checkedSteps` describes the attempted move. It does not authorize travel. Use `serviceSteps` on its own without the automatic search options.

## Run the Tourbillon

[Open example 244](../Examples/collections/clocks.md#244-tourbillon) in MacCad 0.14.0 or later. It has 325 bodies and 649 editable features. In **Motion → Play Drive**, pause at five seconds. The escape pinion has traveled from X = 12 mm to X = −12 mm and spun through 360°. The carriage has turned 180°. Continue to ten seconds for a complete revolution.

The ten stages move 131 bodies. A 60-tooth great wheel turns the cage at 6 rpm and meshes with four surrounding wheels. An orbit stage carries the pinion around a fixed sun. The balance and fork follow synchronized tracks. The minute and hour hands advance 6° and 0.5° during the demonstration. These are accelerated display timings. The split rings suggest a hairspring. This kinematic model does not solve escapement contact, spring flexure or timekeeping accuracy.

### Check the hand gap

1. Stop playback and choose **Motion → Edit Motor Drive → Stages → Continuous**. In **Watch**, select **Minutes · lancet**. Enter **0.03 mm** for the running gap and check for collisions. The blade clears over the whole drive.
2. Raise the gap to **0.15 mm**. The hour-hand roundel is already only **0.07 mm** away at the start. This is a clearance failure with zero overlap.
3. Through MCP, read `maccad_motor` with `action:"status"` and the current document and revision. Use `maccad_design_brief` to find the minute blade’s body ID. Call `maccad_motor` again with `action:"sweep"`, that `bodyID`, `probeBudget:512` and each `minimumMM` above. Read `sweep.status`, `interval` and `witness`. A clear watched blade says nothing about other pairs.

For a repeatable check from the project root, use the installed app or substitute the path to your local build. The script opens a temporary copy, checks all 52,650 body pairs at the initial pose, measures the pinion at half travel, samples the assembly at 60 positions and runs both continuous blade checks. The sampled assembly check leaves gaps between positions.

```sh
MACCAD_BACKGROUND_TESTS=1 python3 Scripts/with-maccad-scratch.py \
  python3 Scripts/verify-tourbillon.py \
  /Applications/MacCad.app/Contents/MacOS/MacCad
```

### Film the movement

Recall **Playback**, then choose **Motion → Export Animation… → Motor drive**. At the saved motor speed MacCad exports 10 seconds at 24 fps. This shot uses [Cinema lighting](inspection-and-exchange.md#shoot-capella-in-cinema), one mirror bounce, fast shadows and screen-space ambient occlusion. **Midnight** keeps the same angle with the more demanding two-bounce lighting for still images.

Through MCP, call `maccad_saved_view` with action `list`, then `recall` with the **Playback** view ID. Use `maccad_export_animation` with `mode:"motor"`, `seconds:10`, `fps:24`, the document, revision and an absolute MP4 path.

## Link all six Imperial cartridges

Open copies of [Imperial Turret](../Examples/collections/machine-tools.md#245-imperial-turret) and [Imperial Cartridge](../Examples/collections/machine-tools.md#246-imperial-cartridge) in the same MacCad session. The turret has six stations, each with its own placement and the same source. Use MacCad 0.16.0 or later. Copy both packages from the [matching examples](https://github.com/dshills/MacCad/archive/refs/tags/v0.16.0.zip).

[![Imperial with six lifted cartridges, the slotted Geneva wheel and the reduction gear](../Examples/screenshots/245-imperial-exploded.webp)](../Examples/screenshots/245-imperial-exploded.webp)

1. In the cartridge, choose **Model → Parameters…**. Change `cap_height` from **5.6 mm** to **7.6 mm**, preview and apply. Save the cartridge.
2. In the turret choose **Model → Linked Assemblies…**. Select **Cartridge 1** and leave **Refresh every occurrence of this source** on. Choose **Preview Refresh**. Check the translucent comparison, clearance and machining summary. Each of the six socket heads should grow 2 mm while the tool tips stay put.
3. Apply, then choose **Edit → Undo** once to return all six heads to their original height. The source still has your edit. To preview the change across multiple designs, choose **Model → Linked Assemblies…** in the source and **Preview in Open Assemblies**. Review each parent in its own window before accepting it.
4. With the preview closed, choose **Motion → Play Drive**. The plunger retracts, the crank roller enters a slot and the carrier indexes 60° clockwise. Halfway through the cycle the plunger is down 7.6 mm and the dial has turned 29.43°. At the end the pin is back in a locating hole.

The drive uses a 48-tooth wheel and a 24-tooth pinion. The wheel carries a 40.5 mm throw on an 81 mm center distance. In the drive editor choose the rotation track for the six-slot star. **Roller and slot contact** reads the crank roller and slotted wheel from their solid edges. The 8 mm roller takes up 0.4 mm of side clearance in an 8.8 mm slot before the flank starts driving. An ideal detent seats the last fraction of a degree. Reverse the motor to index the other way. Use one turn starting at outer dead center. The locking pin still follows a separate slide track. Its spring is a reference shape. This constrained model assumes straight radial slots and does not predict wear or impact stress. The [MCP exercise](mcp.md#refresh-the-imperial-through-mcp) checks 61 poses and keeps the original models intact.

### Edit a cartridge in context

![One Imperial cartridge in full color against the transparent turret and five other stations](screenshots/imperial-edit-in-context.png)

Open disposable copies of the turret and cartridge together in Model view. Keep the cartridge at the revision accepted by the turret.

1. In the turret, double-click a cartridge face or choose **Model → Linked Assemblies… → Cartridge 1 → Edit in Context**.
2. The cartridge editor opens from the turret’s viewpoint. Choose **Focus** to center the station. The surrounding parts appear in translucent blue. Toggle the eye to hide them. They stay out of ordinary selections, the feature tree and solid exports.
3. Change the cartridge’s `cap_height` parameter from **5.6 mm** to **7.6 mm** and apply. You can edit sketches and other features here just as in the standalone source.
4. Choose **Review in Assemblies…** to stage updates in every changed open parent. Inspect the clearance report, then apply each parent you want to update. Imperial’s six occurrences all pick up the taller cap. **Done** instead keeps the source edits and leaves the accepted parent geometry unchanged. Save each changed document separately.

#### Use a neighboring face or edge

In the context bar, open **Reference**. Ordinary clicks continue to select the source until you choose a reference tool.

- **Use Planar Face… → Project Boundary** projects the face and its openings into a new sketch on a parallel XY, XZ or YZ plane. Adjust the plane offset before previewing.
- **Project Edge…** projects a straight edge, compatible circle, arc or supported cubic curve. A projected line needs a nonzero length on the destination plane.
- **Use Planar Face… → Extrude to Face Plane** creates a solid from a solved source profile. Choose a parallel face and enter a clearance, for example **0.25 mm**, to stop short of the plane. The infinite plane sets the distance. Check the actual footprint before machining.

The source stores the accepted geometry and its parent reference. It opens offline. If the turret changes during editing, close the context, refresh the occurrence if needed and reopen it. Choose **Reference → Preview Refresh** on the original occurrence to remeasure a saved feature. Check the preview and apply it, then review the updated parent separately. If a face disappears or the boundary changes topology, make a new reference. This explicit review avoids a circular rebuild between the two files.

#### Automate the same edit

Use `edit_assembly_link` with the current document revision for each call. On the parent, send `beginContext` with the occurrence’s `featureID` and `source` from `list_assembly_links`. On the source, poll `inspectContext` until `ready`. Supply a neighbor’s `bodyID` for its available face and edge numbers. These numbers are scoped to the open context.

- `showContext` takes `visible` and optional `focus`. A viewport PNG captures the same translucent geometry.
- `projectContext` takes `bodyID`, `face` or `edge`, `plane` and optional `offsetMM`.
- `extrudeToContext` takes `bodyID`, `face`, `sketchID` and optional `clearanceMM`.
- `refreshContext` takes a saved source `featureID` from `inspectContext.references`.

Review and apply or cancel each feature plan. Use `closeContext` to restore the source camera. Then use `refreshParents` on the source and review each returned plan in its parent.

### Drill one axis through linked designs

Open copies of [First Plate](../Examples/01%20First%20Plate.maccad) and [Counterbored Mounting Plate](../Examples/02%20Counterbored%20Mounting%20Plate.maccad). Use First Plate as the assembly.

1. Insert the mounting plate as **Cover**. Set its position to **55, 0, 12 mm** and rotation to **0, 0, 90°**. Preview and apply.
2. Choose **Model → Engineering Project… → Drill through the assembled stack**. Select both plates, set the centerline point to **25, 25, 60 mm**, the axis to **0, 0, 1** and the diameter to **5 mm**. The axis points toward the tool. Here it drills downward from the top faces.
3. Preview the drill and inspect both documents before applying. Each part gains its own editable **Stack Drill** through hole. The local centers differ because the cover is rotated. The assembled holes are coaxial. Save both designs.

Use 2–64 active solids with perpendicular planar entry faces. Open current linked sources and choose each underlying source body only once. Every occurrence of an edited source inherits its hole. The operation measures the current placement. If you move a component later, check alignment again. Try **58, 25, 60 mm** as the point before applying. It misses the cover, so the whole proposal is rejected.

Through MCP use `project` with `action: "drill"`, the root revision and a `stack` object containing `bodies` (assembly body IDs), `pointMM`, `axis` and `diameterMM`. Inspect the proposal and use its `proposalID` to apply or cancel.

### Build a linked assembly

- Open a source design, then choose **Model → Linked Assemblies… → Insert Link** in the receiving design. Choose the source, name the occurrence, set XYZ position in millimeters and rotation in degrees, then preview. Set a minimum clearance if a gap matters. The check uses the assembled pose. Check moving clearances separately.
- Use **Preview Replacement** with a different open source. A single body maps directly. For a multi-body replacement keep the same set of unique body names. MacCad retains the local identities and placement and rebuilds dependent references. If the source lost a required solid or a reference fails, resolve the change before applying.
- Choose **Detach…** to keep the accepted solids as local geometry. Editing the original will no longer change this occurrence. The editable feature history lives in the source.
- For nested designs, refresh from the innermost source outward. Only open, direct parents receive previews. Closed documents retain their last accepted geometry. Links use document identity, so moving a package does not redirect it. MacCad rejects circular references.
- Choose **Package Project…** with one current copy of each dependency open. The ZIP contains `Assembly.maccad` and a `Sources` folder with one editable package per dependency, including linked dimensions. Unzip before opening. When a revision is stale, refresh the link or undo the source change before packaging.

Review any affected drawing sheets and regenerate manufacturing outputs after an edit. MacCad flags bodies to recheck. Previously exported files remain unchanged.

## Repair lost solid references

Use [Spindle Cartridge](../Examples/16%20Spindle%20Cartridge.maccad) to simulate a supplier sending back a new STEP file. You can keep your assembly placement and local body IDs even if the housing and spindle have new names and source identities.

1. Open the cartridge. In a blank design choose **Model → Linked Assemblies… → Insert Link**, choose the cartridge, name it **Spindle** and set X to **100 mm**. Preview and apply.
2. Export the original cartridge as STEP. Import it into a second blank design and save that design. Leave both designs open.
3. Back in the assembly, select **Spindle** under **Linked Assemblies…**. Choose the imported design as the source and click **Repair References…**.
4. Click **Match Suggested** and review each accepted solid on the left. Click a selected candidate to clear it, or choose another on the right. Look for nearly zero center and volume changes. The dashed outline and filled shape compare the XY bounds in source coordinates. Placement in the receiving assembly does not affect the match.
5. Choose **Preview Repair**. Check the part placement, affected features and clearance before applying. The occurrence should stay at X = 100 mm. **Undo** restores the old link.

![MacCad comparing replacement solids for Spindle Cartridge](screenshots/reference-repair.png)

MacCad ranks candidates by dimensions, volume, bounding-box center and name. **Match Suggested** takes only close, reciprocal first choices with a clear lead in both directions. It leaves ties for you. The batch suggestion pass is limited to 250,000 pairs of unmatched solids. You can still rank one solid at a time. Surviving source identities stay locked. Compare the machining details before applying, since the same bounding box and volume can describe different shapes.

### Repair several native references together

Try [02 Counterbored Mounting Plate](../Examples/02%20Counterbored%20Mounting%20Plate.maccad) on a copy. Select **Four Counterbored Holes** in History. Choose **Model → Dependency Inspector… → Repair References…**. Select the entry face for this feature and choose the blank’s **−Z** face at Z = **0 mm**. Click **Preview Repair** and compare the two sides. The four seats move to the underside. Apply, save and reopen. The original feature and the named diameter are still editable.

![Dependency Inspector listing two features with an unavailable support](screenshots/reference-batch.png)

When several enabled features share a reference, **Use for All Inputs** stages the same replacement on every identical body version, reference and topology kind. You can also choose different replacements one by one. For example, if you suppress a plate that supported two face sketches, choose a spare plate that precedes both sketches in the same component. Select its top face and stage it for both. Preview rebuilds all enabled features. If either sketch cannot use the new support, nothing is applied. Undo restores the whole batch.

Through `maccad_reference_repair`, include the document handle and current revision for each of these actions.

1. `audit` lists enabled feature inputs, their saved keys, the source bodies, shared counts and any feature issue. An issue flags the feature for review and can have causes other than that specific input. Filter with `featureID`.
2. `targets` with the consuming `featureID` and zero-based `input` lists earlier solids. Add `bodyID` to inspect their planar faces, edges or vertices, depending on the input. Both queries support `offset` and `limit` up to 100. If MacCad can recover the original shape from this evaluation or the previous one, check `suggestedOrdinal`, `confidence` and `reason`. Confirm the target before staging the batch.
3. `batch` takes `changes` entries with the same `featureID` and `input`, the replacement solid’s `bodyID` and `producerID`, and the chosen `ordinal`. Add `"shared": true` to use one choice for every identical input. List each affected input once, up to 256 in total. A batch cannot change a feature’s role or create missing source solids.
4. Use `maccad_plan_status` to check the preview, then `maccad_apply_plan` or `maccad_cancel_plan` with its plan ID. The [verification script](../Scripts/verify-reference-repair.py) includes the plate exercise.

### Repair a changed set of solids

Try a supplier upgrade on a copy. Make a 60 × 40 × 4 mm bracket in a new document. Save the design, insert it as a link into a blank assembly, and leave both documents open.

1. In a third document make the same bracket and add a separate 60 × 40 × 9 mm block starting at X = 80 mm. Save this two-body kit.
2. In the assembly, choose the kit under **Linked Assemblies → Repair References**. Click **Match Suggested**. The thin bracket keeps its local ID. Preview and apply. The second block gets its own ID.
3. Select the original single bracket as the replacement. Match the thin bracket again. Select the extra block, choose **Retire Solid**, and preview. Review the retirement count. Apply, save and reopen. Only the original bracket remains.
4. Try retiring a block after drilling it in the receiving assembly. The hole appears among the dependencies. Reassign or remove the dependent feature first. MacCad also rejects retirement if a saved drawing, suppressed operation or other saved reference still needs the solid.

For linked machining, open **Linked references** on a matched body. MacCad keeps surviving references and attempts a unique geometric match for lost direct inputs. Override any number of them before preview. Select a planar face by outward direction and center, an edge by curve type and bounding-box center, or a vertex by coordinates. Positions are in the source frame. The exact check uses planar trims, supported curves or vertex positions after importing the replacement. A change in a face boundary can require a manual choice. Review the resulting cut, sketch or edge treatment and clearance in the rebuilt assembly.

### Recover a support after resizing

Try [01 First Plate](../Examples/01%20First%20Plate.maccad) on a copy. Insert the plate as a linked assembly in a new document. Drill a Ø6 through-hole at the center of its top face in the receiving assembly. Back in the source, change `plate_thickness` from **8 mm** to **14 mm** and save.

1. In the receiving assembly open **Linked Assemblies → Repair References** with the revised source. Click **Match Suggested** and review **Linked references** on the matched plate. The new +Z plane at 14 mm should be the suggested seat, even if its original reference changed.
2. Preview the cut. Check the entry face and confirm the hole passes all the way through the plate. Apply, save and reopen. Try **10 mm** next.
3. For automated reviews, use `repairCandidates` and inspect each support’s `suggestedOrdinal`, `confidence` and `reason`. Add `"autoMatch": true` to `repair` to fill unassigned matches, keeping any explicit picks. Check the inferred supports in `proposedReferences` before applying. Retirement always requires explicit IDs.

A confidence of 1 indicates a saved reference. For a lost reference MacCad compares relative position and extent within the solid, including planar facing or line and arc type where relevant. Both shapes must select each other with a clear margin. The score measures geometric similarity. Always review the design intent, especially for repeated features. The shape comparison covers up to 2,048 references per kind on each body. Where no clear suggestion exists, keep the exact check or pick the replacement manually.

#### Automate the repair

[Run the linked exercises](../Scripts/verify-reference-repair.py) through `maccad_edit_assembly_link`. Include the receiving document handle, current revision, occurrence `featureID` and the open `source` with its document handle and revision.

- Use `action: "repairCandidates"` to read `addedCount`, `retireCount`, and one row per accepted solid. Check `dependencies` and `supports`. For preserved rows retain `priorSourceBodyID`. Otherwise review `suggestedSourceBodyID` if present. Add `bodyID` to rank one local solid's replacements. Page with `offset` and `limit` up to 100.
- Use `repairCandidates` with `sourceBodyID` and `topology` of `face`, `edge` or `vertex` to see numbered candidates. The default is planar faces.
- Stage `action: "repair"` with a `mapping` array of distinct `localBodyID` and `sourceBodyID` pairs for every retained solid. If the source shrank, provide exactly `retireCount` unused local IDs in `retire`. Additional source solids join automatically.
- Override references with `supports` entries containing the feature ID in `featureID`, zero-based `input` and exactly one ordinal field matching the reported `kind`. For example, use `"edge": 7` for an edge. Omit a support to try automatic recovery.
- Review `addedBodies`, `retiredBodies`, `checkedReferences`, affected features, sheets and clearance in the plan. Apply or cancel the entire operation. Reopen the review if either design changes.

## Run Regent

[![Regent on the Studio floor](../Examples/screenshots/247-regent.png)](../Examples/videos/247-regent.mp4)

Open [247 Regent Automatic](../Examples/247%20Regent%20Automatic.maccad) in MacCad 0.16.0 or later. The machine carries [Imperial](#link-all-six-imperial-cartridges) as a 399-body linked subassembly. It plays from the saved copy even when the source is closed. For an upstream edit, refresh the cartridge in Imperial, save Imperial, then refresh Imperial in Regent.

1. Recall **Regent** from Saved Views, then choose **Motion → Play Drive**. Four collet fingers open, the bar feeds 22 mm and the spindle accelerates. The forming slide advances and retreats before the turret turns 60°. The parting slide advances, the brass part drops 62 mm and the counter advances one division.
2. Choose **Edit Drive → Simulate**. Trace the six-slot star. Drag over the five graphs to scrub. Step buttons move one frame at 30 fps. Choose **0.25×** for slow motion. **Trail** draws a point’s path. **Ghosts** shows earlier poses. The colored strip shows which part of the cycle has a gap, drives a flank or lies outside the slot.
3. Open **Motor load and requirements**. Change the 3.4-second maximum index window to **3 seconds**. The actual 3.333 seconds exceeds the target. Click the failed check to jump to seating. Restore 3.4 seconds. Reduce **Available torque** from **1.5** to **0.4 N·m**. The 0.42 N·m load stalls the motor. Close without saving to discard the trial.
4. Use **Clearance** for a chosen pair, **Space** for swept envelopes and **Stages** to check positions or run a continuous sweep. A roller deliberately touching a slot can stop a clearance sweep. A clear set of samples only describes the sampled instants.

[![Regent at half time, with a ghost trail and synchronized drive instruments](../Examples/screenshots/247-simulation.png)](../Examples/screenshots/247-simulation.png)

### Read the instruments

The input starts from rest with constant available torque. Enter the total resisting torque and rotational inertia referred to the input shaft. Acceleration is the torque difference divided by inertia, followed by governed speed. A blocked input holds the synchronized cycle at its start. With no load model the input runs at constant speed. Motor rpm, torque and force refer to the crank unless a spring follower is selected. Crank tangent force is shaft torque divided by throw or pitch radius. It does not measure the local normal force at the slot.

In Regent the 6 rpm drive takes **10.047 seconds** including spin-up. At half time the star has moved **28.60° clockwise**. Compare Imperial’s constant-speed **29.43°**. The two share the same geometry but reach mid-travel at different times. [Read Regent’s graph](../Examples/screenshots/247-study.webp). Saved drive targets are reevaluated when the model changes. A warning beside Motion indicates a failed target or broken reference.

**Add another input.** On a rotation track enable **Independent motor** and enter a signed shaft speed. It shares the drive’s cycle and start. For a reversing input, use a single cycle of angle keys and enable **Backlash and pawl**. The forward flank starts engaged. Reversal takes up the specified angular play. A positive tooth count prevents return past the last tooth. Zero teeth leaves backlash alone.

**Drive a flat tappet.** Put a circular disk on a rotation track with its axis offset from the disk center. On a perpendicular slide choose **Flat tappet on eccentric** and select the disk. The lift follows the projection of its rotating offset, assuming the tappet stays against the rim. Regent’s 10 mm offsets give 20 mm strokes. The forming slide reaches −20 mm at 2.347 s and the parting slide +20 mm at 8.447 s. Use **Second travel on Z** for a keyed X or Y transfer such as the finished workpiece.

### Tune a spring follower

Open [Vesta](../Examples/collections/hardware.md#252-vesta-spring-bench). Choose **Motion → Edit Motor Drive → Stages**, then **Load carriage**. Its slide keys command an anchor. **Spring follower** integrates the resulting carriage movement with mass, stiffness, viscous damping, dry friction, signed gravity and two inelastic travel stops. Use a single cycle lasting at most 600 seconds. Gravity is a signed acceleration along the travel direction, for example −9.81 m/s² on an upward Z slide.

[![Vesta spring force and stop response](../Examples/screenshots/252-vesta-load.webp)](../Examples/screenshots/252-vesta-load.webp)

Raise stiffness from **2** to **3 N/mm**. Scrub to 3 seconds under **Simulate**. With 10 mm of deflection the force rises from 20 to 30 N at the same stop. The solver integrates in substeps, retains 121 positions for playback and reuses unchanged strokes. Velocity is estimated from neighboring graph samples. The disc pack illustrates the travel with synchronized rigid bodies. No stress or elastic solid deformation is calculated.

### Export the sequence

Recall **Regent**, then export a **Motor drive** animation. Recall **Section light** for a **Cinematic cutaway** with transparent covers. [The film](../Examples/videos/247-regent.mp4) combines two eight-second 24 fps native exports with a half-second crossfade. It shows transfer of a pre-modeled brass component. Cutting forces and material removal belong to a separate [stock study](solid-modeling.md#plan-machining-and-inspection). [Automate the motion through MCP](mcp.md#run-regent-through-mcp).

## Drive a five-axis machining center

Open [294 Galvani](../Examples/294%20Galvani%20Five-Axis%20Machining%20Center.maccad) and recall **Work zone**. Choose **Jog Axes** to open the controls at rest, or choose **Run Compound Motion** and pause. Choose **Cycle stops → 221°**. The spindle sits above the impeller with A tilted 16° and C indexed 85°. Step back to **193°** for the upright approach. A complete turn runs the Stradivari exchange and return, traverses to the fixture, tilts and indexes the work, retracts and parks.

![Galvani's inclined table under the face mill](../Examples/screenshots/294-work.webp)

Use the five jog sliders while paused. X, Y and Z move the tool in millimeters. A tilts the cradle about X and C turns the platter about its local Z. The tool-center readout uses the workpiece's untilted frame. At A = 0°, spinning C no longer changes the approach direction. The singularity notice explains why an inverse solve can retain the starting C angle. Jogging parks the auxiliary channels. **Play**, **Reset** or choosing another stop returns to the saved program. **Done** closes the preview without moving the design geometry.

While paused, open **Travel** to see the top and front projections of the saved five-axis program. Gold marks columns where moving bodies may occupy at least 60% of the depth. The map uses conservative boxes, so empty space inside a part can count toward its volume. Jogging changes the current pose only.

Choose **Check Clearance** for a separate geometry check. The Galvani axis program should report clear with the doors and tool changer parked. A blocked move identifies the touching pair. If the result is inconclusive, check a shorter interval or a smaller group of parts through MCP before drawing conclusions.

![Galvani travel seen from above and in front](../Examples/screenshots/294-travel.png)

### Set up a machine

The [MCP workflow](mcp.md#solve-and-check-five-axis-travel) binds a machine to a saved compound rig. Use two chains of zero-ratio joints. The head chain has three positive X → Y → Z slides and the table chain has a positive X rotation followed by a local Z rotation. Define the tool tip in assembly coordinates, axis limits including zero, and 2–256 stops. Each stop specifies all five absolute displacements. Begin at zero displacement at 0° and finish there at 360°. All axes ease together between stops. Attach the tool directly to Z or identify the payload on an independent exchange arm.

For interference checks the other channels stay at their zero inputs. A check of the XYZAC program does not cover the independent door or tool-change cycle. Tool reach and clearance are geometric checks, with no material removal, feed planning, machine controller or cutting loads.

## Check the Breguet gear train

Open [295 Breguet Astronomical Clock](../Examples/295%20Breguet%20Astronomical%20Clock.maccad), recall **Chapter** in Saved Views, and choose **Run Compound Motion**. Set **Speed** to 6 rpm and press **Play**. The tourbillon crosses the small seconds dial once in ten seconds of playback. Its balance oscillates inside the rotating carriage. In one carriage revolution the minute hand advances 6° and the hour hand advances 0.5°.

Pause and select **Check Gears**. Leave both menus at **Automatic** to see the seven nearby pairs. Choose **Fourth wheel** as Driver and **Reversing pinion** as Driven for a single check. The 36-tooth wheel drives the 12-tooth idler in the opposite direction at three times the rate. Their actual and expected spacing are both 30 mm and the faces overlap by 3.6 mm.

| Driver | Driven | Center distance | Driven turns per driver turn |
| --- | --- | ---: | ---: |
| Centre wheel | Third pinion | 45 mm | −5 |
| Third wheel | Fourth pinion | 50 mm | −4 |
| Fourth wheel | Reversing pinion | 30 mm | −3 |
| Reversing pinion | Carriage pinion | 15 mm | −1 |

The idler restores clockwise rotation. The four ratios multiply to +60, so the cage completes 60 turns per minute-hand revolution. The check compares joint pivots, shaft directions, pitch spacing, face overlap, modules, pressure angles, phase and each of the three saved input rates. The phase correction turns the second wheel about its local positive axis. If an input has the wrong sign or rate, the message gives the required physical turn measured about the first gear’s axis.

**Limits.** Automatic detection looks for overlapping faces within two modules of nominal center distance. Select both gears explicitly to investigate a separated pair. The calculation uses the authored dimensions of unshifted straight external spur gears on independent, continuously rotating joints at the saved assembly pose. Unsupported wheels and unpaired wheels are listed separately. Use a separate clearance check for actual solid interference. The dial train illustrates the gearing. The spring, balance and accelerated planetary and lunar displays are choreographed motion without torque or astronomical accuracy claims.

At **Drive** 0°, change **Steer** to 90° to hide the moon. Adjust **Pitch** to advance the orrery while the clock hands remain still. Choose **Done**, then compare **Versailles** with **Observatoire** in Product Configurations. The second design raises all six globes by 22 mm, changes six spoked wheels from five spokes to seven and gives the case a mahogany finish.

## Rotor clearance

[338 Falco](../Examples/338%20Falco.maccad) has four folding carbon arms, counter-rotating propellers and a pitch cradle. Rotor Clearance is available in MacCad 0.39.0 and later.

[![Falco in the Glacier configuration](../Examples/screenshots/338-falco.png)](../Examples/videos/338-falco.mp4)

[Watch the rotors park and the arms fold](../Examples/videos/338-falco.mp4)

1. Open a copy from **Help → Example Gallery**. Recall **Plan** and choose **Model → Compound Motion…**. Press **Play** to run the four shafts. Pause, then choose **Reset** so the blades start at the parked angle.
2. Open **Rotor Clearance**. Each number identifies a shaft. The dashed line connects the closest pair. At home, the closest full-turn envelopes have about 25 mm between them. With a 2 mm target you have about 11.5 mm of radial growth per rotor before reaching the threshold.
3. Set **Add to radius** to 12 mm. This changes only the calculation. The deployed envelopes now have about 1 mm between them. Return growth to zero.
4. Leave **Scan to** at 90°. Choose **Show** to visit the first spacing limit at about 23.5°. The scan starts at the current **Steer** angle. Choose **Home** to scan from zero again.
5. To see the carrier folded, close the popover, choose **Done**, recall **Transit** and reopen **Compound Motion**. Keep **Drive** at zero. In **Rotor Clearance** choose **End** to jump to the 90° scan endpoint. The rotor envelopes overlap. Choose **Check solids**. The parked blades clear. Now close the popover, change **Drive** to 20° and check again. A front blade crosses a rear tip on each side. If the kernel cannot verify every pair, the panel reports an incomplete check even if it finds an overlap.

![Rotor envelopes and steering travel](screenshots/338-rotor-clearance.png)

### Change all eight blades

Close motion. In **Model → Parameters…**, change `blade_radius` from 96 to 108 mm. Each main foil lengthens while its stripe and tip move together. Run the same check at zero steering. The gap is about 1.12 mm. The nominal radius measures along the blade spine. Rotor Clearance also sees the curved tip’s sideways offset. Undo the edit or switch configurations.

| Configuration | Nominal radius | Canopy |
| --- | ---: | --- |
| Glacier | 96 mm | Pearl white |
| Carbon | 100 mm | Carbon twill |
| Corsa | 90 mm | Metallic red |

### Follow the camera

Recall **Horizon**. In Compound Motion turn **Drive** from 0° to 90°. The orange mark moves 12° with the outer race. The inner race cancels that turn and keeps the cyan mark level. **Pitch** aims the lens independently. This models ideal counter-rotation about one axis. It does not simulate a flight controller.

### Use your own assembly

Assign all solids rotating together to a single continuous rotary joint with a nonzero drive ratio and no child joints. Choose 2–16 parallel shafts in the panel. Each shaft can be fixed in place or carried by one parallel rotary hinge controlled by steering or pitch. Opposite axis directions work. Keep specialized mechanisms and indexed or oscillating joints out of the selected train.

- **Envelopes** use the assembled display mesh, including hidden members. Each cylinder spans the entire axial height and maximum radius about its shaft. Gaps account for axial separation. Negative values indicate overlapping envelopes. Empty spaces between blades and cutouts are filled by the envelope.
- **Steering travel** holds pitch fixed. MacCad bounds the center paths between poses, subdividing uncertain intervals in travel order. An unresolved interval is a reason to shorten the scan. A limit flags a possible spacing problem at full rotation.
- **Check solids** uses the modeled solids at a single drive, steering and pitch setting. It checks the selected shafts against each other and the rest of the assembly, including hidden bodies. It skips pairs within the same rigid shaft. Touching is allowed. The result does not certify the entire folding motion, stationary part fits, flexible blades, aerodynamic performance or flightworthiness.

[Run the same checks through MCP](mcp.md#check-a-folding-rotor-assembly)
