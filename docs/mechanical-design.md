# Mechanical design

[MacCad](../README.md) · [MCP connection](mcp.md#connect-a-client) · [Fit a coupling](mcp.md#fit-a-coupling-to-two-shafts)

## Build with the Part Library

Give a workshop cabinet a set of casters or try a new frame length without drawing every slot. Choose **File → Part Library…**. **Standard Parts** is available offline, even before you open a document. **My Parts** keeps the designs, components and packs you save yourself.

1. Open a new model. In **Standard Parts**, search for `T40` and select the 40 × 40 extrusion. Drag the preview to inspect its four slots. Switch between **Lightweight** for the outside envelope and **Detailed** for the slotted profile.
2. Set **Length (mm)** to **725**, choose **Y**, and leave the center at zero. Choose **Preview in Model**. Inspect the placement, then choose **Apply Plan** or **Cancel**. The detailed rail runs from −362.5 to +362.5 mm along Y. Its cut length follows the model.
3. Return to the library and search for `CAST100`. Set **X** to **150** and leave the axis at **Z**. Its mounting face sits at the placement point and the wheel extends below it. Apply the plan. The purchasing list counts the whole caster as one unit.
4. Star the caster to keep it in **Favorites**. **Recently Used** remembers parts you previewed in a model, including canceled placements. Both lists store the stock code. Pick the dimensions and finish again for each placement.

Try `M6 socket` in a new document. Change the finish to **Turned brass** and the length to **18**. The head seats at the placement point and the shank extends in the negative axis direction. **Manufacturing**, where offered, adds a modeled helical thread with lead-in and runout to the nominal geometry. For routine layouts, choose **Detailed** to keep rebuilds quick.

Stock sizes are nominal design references. Some details, including drive recesses and internal mechanisms, are simplified. Check supplier drawings, fits, thread engagement and load ratings before ordering or machining. The source line identifies catalog data where available.

Through MCP, search with `maccad_standard_parts` and read the returned `code`, `details`, `finishes` and `fields`. Pass the document and its current revision to `maccad_insert_standard_part`. For the rail above, use `code: "T40"`, `detail: "detailed"`, `dimensions: {"lengthMM": 725}`, `axis: "y"` and `preview: true`. Wait for `maccad_plan_status` to return `ready` before calling `maccad_apply_plan` with the plan ID. Omitting `preview` returns configuration details without placing anything.

## Build a serviceable pivot

Open **Help → Example Gallery → 355 Falco Pro** and recall **Service**. Follow the [assembly drawing](../Examples/drawings/355-assembly.pdf) to locate the FP8 pin, FS8 spacer, OR8 O-ring and RC8 retaining ring. Use **Model → Mechanical Design** to insert editable versions in your own project. The ring is a simplified band and the seal shows its free shape.

Recall **Pivot** and [measure the assembled fit](digital-factory.md#measure-the-fit-before-changing-a-part). Compare the engagement and worst-case clearance before changing a bore. [Try the same study with MCP](mcp.md#review-a-falco-pro-design-change).

## Resize the Atlas servo

[Atlas Rotary Indexer](../Examples/collections/machine-tools.md#238-atlas-rotary-indexer) packages a single-start worm, 60-tooth wheel, hollow spindle and opposed bearings inside a split housing. The inspection window exposes the worm. The encoder is underneath the slotted table. The motor, adapter and coupling pull apart in the saved exploded view.

[![Servo side of the Atlas Rotary Indexer](../Examples/screenshots/238-atlas-servo.webp)](../Examples/drawings/238-atlas-exploded.pdf)

The drive models the kinematic ratio. The wheel is a helical gear and the worm is a trapezoidal screw. They illustrate a layout. Tooth contact, load capacity, backlash, bearing preload and brake performance require separate design work.

### Try the mechanism

Watch [one drive cycle](../Examples/videos/238-atlas-drive.mp4) or [pull Atlas apart](../Examples/videos/238-atlas-exploded.mp4). Both movies came directly from MacCad at 24 fps. To make your own, use **Motion → Export Animation…** or call `maccad_export_animation` with `mode:"motor"` or `mode:"exploded"`. The nine checked motor poses were clear. Collisions between samples remain possible.

1. Open a copy. Recall **Index table**, **Servo face** or **Inspection window** for the three Studio cameras.
2. Return to Model and choose **Motion → Play Drive**. The study turns the worm 12 times and the table 72° in the opposite direction. In **Model → Assembly Lens → Power flow**, follow the input group in gold and the output group in cyan. The display uses the saved motor relationships.
3. Choose **Motion → Edit Motor Drive**. The first stage is the X-axis **Bronze worm**. The second is a Z-axis **Worm wheel** driven by the first. Changing the screw start count or wheel tooth count updates the ratio. Swapping the hand changes the direction. Use **Reverse direction** to override it. Changing dimensions may invalidate the geometry, so recheck the assembled solids.
4. Open **Drawing → Assembly Drawing…**. Sheets 2 and 3 hold their cuts at Y = 0 and Y = −68.65 mm. A fixed cut stays on its station as the flange grows. Compare the [assembled drawing](../Examples/drawings/238-atlas-assembly.pdf) and [exploded presentation](../Examples/drawings/238-atlas-exploded.pdf).

The motor stage uses [KHK’s worm ratio](https://khkgears.net/product-category/worm-gear-pair/). Through MCP, use `maccad_motor` with a `motor` stage for the native lead screw and a `worm` stage with its `driver` set to that screw’s body ID. The driven body must be a native external gear. The axes must be perpendicular, offset and aligned with the respective solids. Inspect `stages[].ratio` after `action:"resolve"` before saving.

### Ask an MCP client to redesign the adapter

> On a copy of Atlas, change the servo flange from 54 to 60 mm, the mounting pitch from 42 to 48 mm and the shaft from 14 to 16 mm. Keep the spindle centerline. Show the proposed geometry, check the bores and pilot, and prove the motor can still come out. Wait for my approval before applying the change and exporting the assembly drawing.

| Driver in Model → Parameters… | Original | Proposed | Driven parts |
| --- | ---: | ---: | --- |
| `servo_flange` | 54 mm | 60 mm | Flange, change plate and insulating spacer |
| `servo_pitch` | 42 mm | 48 mm | Hole pattern, studs and socket caps |
| `servo_diameter` | 14 mm | 16 mm | Motor journal and coupling bore |

1. Read the manifest with `maccad_get_model`. Preserve the parameter list and update only the three formula texts. Send it as one `maccad_set_parameters` step to `maccad_preview_plan`. Wait for `maccad_plan_status` to report ready.
2. Keep the revision and plan ID on every inspection. Use `maccad_review_changes` for the geometric comparison, `maccad_verify_design` with `requirements:"saved"` for both coupling bores and the pilot, and `maccad_check_assembly` for the whole model. Both radial gaps remain 0.03 mm and the pilot stays at 0.20 mm. The 472 bodies have 111,156 pairs with no positive overlaps at the saved pose.
3. Read the saved **Servo** group from `maccad_exploded_view` with `action:"status"`. Add **Motor journal** to its body IDs and call `maccad_plan_removal` with `directions:["-x"]`. The 23 bodies withdraw 106.8 mm together. This checks a straight extraction in the modeled geometry. Cabling, thread engagement and tool access are outside the check.
4. After approval, call `maccad_apply_plan` with `requirements:"saved"` on the copy. Use `maccad_assembly_drawing` with `action:"export"` and the new revision. Compare [the updated 28 sheets](../Examples/drawings/238-atlas-servo-change.pdf). Both cut stations stay put. The source example keeps its smaller motor.

### Repeat the checks locally

The [Python walkthrough](../Scripts/atlas-servo.py) uses the app’s local MCP server. From the repository root, run the first command for a numerical report. The second repeats the checks, applies the change to a temporary copy and saves both files in a new directory. Use an unused directory name. Set `APP` to your MacCad executable if it lives elsewhere.

```sh
APP="/Applications/MacCad.app/Contents/MacOS/MacCad"
python3 Scripts/with-maccad-scratch.py python3 Scripts/atlas-servo.py "$APP"
python3 Scripts/with-maccad-scratch.py python3 Scripts/atlas-servo.py "$APP" --output "$HOME/Desktop/Atlas redesign"
```

## Build an enclosure around a motion

Open [Pyxis Motion Enclosure](../Examples/collections/products.md#239-pyxis-motion-enclosure) to see a wheel and stop inside an open-top guard. To generate it, start with a copy of [Pyxis Corner Gauge](../Examples/collections/inspection.md#91-pyxis-corner-gauge).

1. Call `maccad_list_motions` and read **Index wheel**’s `motionID`.
2. Call `maccad_design_motion_enclosure` with the document, revision, motion ID, `start:0`, `target:6.283185307179586`, `unit:"rad"`, `clearanceMM:3` and `wallMM:2`. Read `interiorMM` (164 × 164 × 44.8) and `exteriorMM` (168 × 168 × 46.8). The calculation includes the chosen branch’s swept bounds and all solids at the saved pose, including hidden parts.
3. Repeat with `preview:true`. When ready, inspect and apply the plan. Use **Model → Parameters…** to change `guard_wall` to 4 mm. The outside becomes 172 × 172 × 48.8 mm. The interior stays put.
4. The enclosure records the sizing result as editable dimensions. Run sizing again after changing the mechanism. The insertion checks the current pose. Check actual travel separately with [`maccad_check_travel`](mcp.md#check-assembly-travel). This is a layout model with no safety rating.

### Size a case around a motor drive

[Mintaka Travel Case](../Examples/collections/products.md#240-mintaka-travel-case) houses two racks, a drive pinion and its followers. A check of the seven moving bodies covers both ends of travel and the positions in between.

[![Mintaka in its ribbed travel case](../Examples/screenshots/240-mintaka.webp)](../Examples/240%20Mintaka%20Travel%20Case.maccad)

To inspect the finished case, use [Motion → Edit Motor Drive → Space](assembly-motion.md#check-how-much-space-the-drive-needs). You can change the gap and save the new check there.

#### Build the case in MacCad

1. Open a copy of [Mintaka Opposed Racks](../Examples/collections/gears.md#144-mintaka-opposed-racks). In **Motion → Edit Motor Drive → Space** select **Space needed only**, set **Gap** to **1 mm** and choose **Measure**.
2. Leave **Wall** at **4 mm**. The racks and pinion need 165.363 × 71 × 25 mm. The case also accommodates the stationary supports, including any hidden bodies. Its outside dimensions are **173.363 × 96 × 35 mm**. Changing the wall thickness grows both sides and the floor. The top stays open.
3. Leave **Keep fit check** on and click **Preview Case**. Inspect the new body. **Cancel** discards the plan. **Apply Plan** adds the cobalt shell, five editable dimensions and a check linked to the new body. Undo once to remove all three.
4. Choose **Model → Design Checks…**. Both ends and the top meet the 1 mm requirement exactly. Set `guard_width` in **Model → Parameters…** to **167 mm** to give each rack another 0.819 mm at its travel limit. The case keeps the dimensions you choose. Rerun its check when the mechanism changes.

[![Mintaka in the cobalt case built from the motor panel](../Examples/screenshots/144-mintaka-guard.webp)](../Examples/screenshots/144-mintaka-guard.webp)

[See the Space tab before preview](screenshots/mintaka-case-preview.png)

#### Build the case through MCP

Start with another uncased copy. Include the open document and revision in these MCP calls. This version uses a 2 mm gap.

1. Call `maccad_drive_envelope` with `clearanceMM: 2` and `includeMembers: true`. The moving parts alone need a **167.363 × 73 × 27 mm** space including clearance. Use `bodyIDs` to inspect selected moving bodies, or omit it to include every motor stage and its followers.
2. Call `maccad_design_motion_enclosure` with `motor: true`, `clearanceMM: 2` and `wallMM: 4`. Omit joint fields. Stationary rails and the base increase the interior to **167.363 × 90 × 33 mm**. Repeat with `preview: true` and review the ready plan before applying. To keep the sizing clearance as a full-drive check in the same edit, supply a unique `checkName` such as `Rack case`. MacCad verifies the finished cavity before offering the plan. Omit `checkName` for geometry only. The finished example adds feet, trim, heat sinks and a scale to this open-top shell.
3. Open a copy of the finished example and run `maccad_verify_design` with `requirements: "saved"`. The saved `driveEnvelope` rule reserves a 1 mm gap around the moving parts. Preview a `stroke` of 2 mm and check the plan again. Both X margins read −1 mm. Supplying the saved requirements on `maccad_apply_plan` rejects the proposal and keeps the original geometry.

Choose **Model → Design Checks…** to see the motor path in the native app. The solid line shows the allocated space. The dashed line includes the requested clearance. Red marks a face where a measured position falls short. Amber marks a face where the bound needs a closer check. A negative margin includes any reserved gap, so the parts may still be physically separate.

[![The proposed 2 mm offset leaves both rack ends 1 mm short of the requested space](../Examples/screenshots/240-mintaka-stroke.webp)](../Examples/screenshots/240-mintaka-stroke.webp)

Choose how to define `inside` in `maccad_drive_envelope` or `maccad_motion_envelope`. The same options work in saved `driveEnvelope` and `envelope` requirements.

- **Follow a case.** Supply `{"enclosureBodyID":"<stationary case body ID>"}`. MacCad measures the cavity again after edits, including in previews and at tolerance limits. Use a single rectangular solid aligned to the world axes with one rectangular cavity. The measurement excludes separate fittings and fasteners.
- **Reserve fixed space.** Supply `minimumMM` and `maximumMM` as XYZ corners in millimeters. Use a known clear region for cases with ribs, holes or rounded walls. These coordinates stay fixed when the case moves or changes size.

Try repairing a case on a fresh copy of Mintaka. Leave `stroke` at zero and change `guard_width` to **165 mm**. The saved check follows the shell. Each end falls 0.1814 mm short of the requested gap. Ask `maccad_repair_design` for `requirements: "saved"` with `drivers: [{"name":"guard_width","step":0.1,"decrease":0,"increase":6}]`. The first passing width is **165.4 mm**, leaving 0.0186 mm beyond the requested 1 mm at each end. Preview the returned candidate with `maccad_preview_study` and repeat the saved checks on the plan before applying. Inspect the separate trim and feet before keeping the change.

[![Mintaka's narrowed cavity with both limiting ends marked in red](../Examples/screenshots/240-mintaka-width.webp)](../Examples/screenshots/240-mintaka-width.webp)

A slide uses its full stroke, including intermediate keys. For a turned part that stays unchanged around a fixed motor axis, the original solid bounds cover the turn. For other rotating parts MacCad measures solid bounds at successive angles and adds a curvature allowance for the travel between them. Orbiting parts include both spin and carrier motion. Only `contained` passes. An `outside` result includes a measured excursion. For `unresolved`, try more intervals or a smaller selection. The default adapts to the number of rotating bodies, with a limit of 4,096 rotated bounds. Check internal collisions separately with [adaptive pair checks](mcp.md#check-clearance-between-motor-positions).

### Plot the path of a planet gear

Open [Hyperion](../Examples/collections/gears.md#229-hyperion-planetary-drive). Read the last planet stage with `maccad_motor` using `action: "status"`. Send the stage’s body ID and its three follower IDs as `bodyIDs` to `maccad_drive_envelope` with the document, revision, `clearanceMM: 1`, `projection: "xy"` and `includeImage: true`. The gear spins while its center follows the carrier. Blue silhouettes show intermediate positions. The last position in gold covers the starting position in this example.

[![One brass gear orbiting Hyperion’s sun, traced in blue](../Examples/screenshots/229-hyperion-travel.webp)](../Examples/screenshots/229-hyperion-travel.webp)

Choose `xy`, `xz` or `yz`, or omit the projection to include the limiting axis automatically. Read `fit.faceMarginsMM` for the conservative clearance on all six faces, including those outside the chosen projection, and `fit.sampledFaceMarginsMM` for the measurements. The image illustrates a selection of poses. For complex models, select fewer parts if the image exceeds the triangle budget. Use `includeFailureImage: true` on `maccad_verify_design` to illustrate a failed proposal without applying it.

## See inside an assembly

Open [Dione](../Examples/collections/fixtures.md#237-dione-linear-stage). Choose **Model → Assembly Lens → Dependencies**, then **lift**. Ten bodies turn cyan. The rails, belt and screw shafts stay in outline. Use the curved arrows to turn the view and **Copy Image** to share the projection. The view includes hidden bodies and leaves the document unchanged.

![The ten moving Dione bodies](screenshots/assembly-lens.png)

| View | Try it |
| --- | --- |
| X-ray | In [Atlas](../Examples/collections/hardware.md#236-atlas-bearing-cartridge), clear the selection and select the spindle and inner races to show them through the carriers. |
| Clearance | Select **Stepped coupling** in [Atlas Input](../Examples/collections/hardware.md#235-atlas-input-coupling). Enter 0.05 mm. Both journals have 0.03 mm radial gaps. The color represents each body's nearest gap to the reference. Red denotes positive overlap volume. |
| Power flow | Open [Alrescha](../Examples/collections/gears.md#228-alrescha-reduction-drive). Follow the animated pulses along the saved motor links. Followers share a color. Pulses indicate transmission order, independent of speed. Reduce Motion disables animation. |
| Dependencies | Choose a named dimension to highlight its downstream bodies. The list includes the last dependency in each path. |
| Shaft stress | Select a turned solid to [map its nominal bending and torsional stresses](#read-a-shaft-stress-map). |
| Assembly order | Select **Captive slide** in [Janus](../Examples/collections/mechanisms.md#230-janus-captive-slide). Right-click **Foot** and **Lapped bed** to keep them fixed. Follow the reverse of a verified removal path. Choose **Export Installation…** for an annotated movie when the sequence is clear. Steps assume other loose parts are set aside. The search may miss paths requiring rotation or more than three discovered blockers. |

Through MCP, call `maccad_assembly_lens` with `document`, `revision` and one of the following argument sets. The response includes body IDs, a caption, rows and a native PNG. Add `includeImage:false` for data alone or a ready `planId` to compare a proposal. For live travel use [motion checks](mcp.md#check-assembly-travel).

- `mode:"xray"` with `bodyIDs`.
- `mode:"clearance"` with one ID in `bodyIDs` and `thresholdMM`.
- `mode:"dependencies"` with `parameter:"lift"`.
- `mode:"power"` with optional `phase` from 0 to 1.
- `mode:"assembly"` with `bodyIDs` and optional `fixedBodyIDs`. Check for `status:"clear"` before using the step translations.

## Read a shaft stress map

![Proxima with a stress maximum at the stepped section](../Examples/screenshots/231-shaft-stress.webp)

Open [the Proxima STEP file](../Examples/exchange/231-proxima.step). Choose **Model → Assembly Lens → Shaft stress** and select the spindle. Enter **1,000 N** and **0 N·m**, with the load **40%** along the shaft. The 144 mm span places the load at 57.6 mm. The 38 mm outside diameter around the 20 mm bore makes the 65 mm shoulder the peak at **6.35 MPa**. Double the load for **12.71 MPa**. The scale resets to the peak for each case.

MacCad revolves and compares the section against the source, assumes simple supports at its ends and samples each cylindrical or tapered segment, both sides of steps and the point of loading. At each station it combines outer-fibre bending and steady torsional shear using the von Mises equation. Blue represents zero, red the highest sampled value around any section. The color applies to a whole section. Local stress concentration, transverse shear, bearing contact, fatigue and material strength require separate analysis.

Through MCP use `maccad_assembly_lens` with `mode:"stress"`, one body in `bodyIDs`, `loadN:1000`, `torqueNm:0` and `loadFraction:0.4`. Inspect `stress.peak` and `stress.stations` with `originMM` and `axis` in the assembled frame.

## Insert a component

Choose **Model → Mechanical Design…**. Search by code, name or bearing bore. For **Mechanisms**, enter dimensions. For layout parts and bearings choose **Envelope**, **Detailed** or a bearing **Housing**. Set the axis and center in millimeters, then choose **Preview in Model**. Inspect the checked preview before applying it. One undo removes a whole insertion.

![Mechanical Design component chooser](screenshots/mechanical-stock.png)

## Insert a mechanism

Create an eccentric cam and watch the roller travel change as you edit its lift. Open a blank document and choose **Model → Mechanical Design… → Components**. Search for **EC**. Set **Lift** to **14 mm** and **Disc Ø** to **48 mm**. The graph shows one stroke per turn. With a 6 mm roller radius, its center travels from **23 to 37 mm** along the local X axis. Select **Preview in Model**. Review the solids and choose **Apply Plan**.

Each insertion creates native features. **Model → Parameters…** edits the dimensions listed under **Linked parameters**. The other settings initialize sketches, patterns and features. Reinsert the mechanism to change the overall layout. The readouts and charts describe the requested inputs at insertion time. They do not install a motion study or update a saved drive.

| Search | What you can design | What to check |
| --- | --- | --- |
| BV, SBV | Straight and spiral bevel wheels for 90° shafts. Set outer module and both tooth counts to calculate pitch cone angle and mate speed. | Insert one wheel at a time. Opposite spiral angles for mates. Scaled square tooth sections along a cone approximate the layout. They are unsuitable as production tooth surfaces. |
| TBL, RCH | A toothed timing belt with equal pulleys, or a roller chain on two pitch circles. Set pitch and straight-run pitch count. | Both layouts use 16 teeth per end. The chain includes individual hollow rollers and two continuous side plates. No pins, sprockets or link articulation. |
| TEN | Slotted arm, sliding axle and idler. Change position from 20 to 50 mm along the arm. | The roller and axle share the position parameter. Check the belt path separately. |
| UJ, FX | Universal joint with two forks and a cross, or a flexible sleeve between collars. | The U-joint sits straight. **Calculate at** sets the angle for the speed plot. Neither model simulates deflection. |
| SC, SE, ST | Compression, extension and torsion springs. Set wire, mean diameter, pitch and turns. | Steel rate estimates use shear modulus 79.3 GPa for axial springs and elastic modulus 206 GPa for torsion. Ends are separate bodies. Estimates exclude end effects, initial tension, stress and fatigue. |
| RP, OC | An indexing ratchet with a parked pawl, or a one-way clutch with ramp pockets. | Read the step angle or ideal locked ratio. Check engagement and friction separately. |
| EC | Eccentric disc and 12 mm roller. Change lift or disc diameter. | Model starts at maximum lift. A radial follower moves along local X through the shaft center. |
| HY, PN | Hydraulic and pneumatic cylinders. Set bore, stroke, extension and pressure. | Center is the retracted piston center. The rod diameter is half the bore. Pressure affects ideal static forces only. Independent parameter edits must stay within the stroke. |
| RB | A cylindrical roller bearing with two races and twelve rollers. | The calculation assumes rolling contact, stationary outer ring and zero slip. Geometry includes clearance. No cage or load rating. |

### Try the three component benches

Use **On the bench** in each document's saved views to restore the Studio camera.

* [Solara Actuators](../Examples/248%20Solara%20Actuators.maccad) places the two cylinders above the three spring families. Change `hyd_extension` from 35 to 55 mm. The blue cylinder extends another 20 mm.
* [Argus Transmissions](../Examples/249%20Argus%20Transmissions.maccad) compares straight and spiral bevels, two couplings, belt and chain layouts. Set `takeup_position` to 42 mm to move the idler and its axle 10 mm together.
* [Celeste Indexers](../Examples/250%20Celeste%20Indexers.maccad) pairs the cam with the ratchet, clutch and roller bearing. Choose **Motion → Play Drive**. The saved motor turns the cam and slides the roller using a sampled track for the original 10 mm lift. Stop playback. Change `cam_lift` to 16 mm to move the roller 3 mm outward. Recalculate the track before replaying an edited design.

[![Argus transmission components](../Examples/screenshots/249-argus.webp)](../Examples/249%20Argus%20Transmissions.maccad)

### Through MCP

1. Call `maccad_mechanical_catalog` with `{"query":"eccentric"}`. Inspect the row's `fields` for limits and units. Each `mechanism` row includes the default `dimensions` object and body count.
2. Call `maccad_insert_mechanical_part` with the current `document` and `revision`, plus the fields below. Omitted dimensions take the catalog defaults. Choose a unique prefix if you want predictable parameter names.

```json
{
  "code": "EC",
  "axis": "z",
  "centerMM": [0, 0, 0],
  "prefix": "inlet",
  "dimensions": {"liftMM": 14, "discMM": 48}
}
```

3. Inspect `metrics`, `summary`, `parameters` and `limitations`. For EC and UJ, `trace` samples one revolution every 10°. The first call leaves the model unchanged.
4. Repeat with `preview:true`. Wait for `maccad_plan_status` to return `ready`, then use `maccad_apply_plan` with the returned `planId`. The preview checks the insertion pose against the assembly, including hidden bodies. Verify operating travel separately.
5. To change the stroke afterwards, call `maccad_edit_parameter` with `action:"set"`, `name:"inlet_lift"` and `formula:{"text":"10 mm","lengthUnit":"mm"}`. Apply the checked edit. The disc offset drops by 2 mm and the follower moves inward by 2 mm.

## Estimate a mechanism

Choose **Model → Mechanical Design…**. Search for **7208BW** and choose **Estimate bearing life** to carry that bearing into **Calculations**. At the illustrative 3,550 N equivalent dynamic load and 1,500 rpm the basic rating life is about 11,111 hours. Double the load. The estimate falls to one eighth. The calculation uses the [single-bearing rating](https://www.nsk.com/engineering/7208bw-apn.html) and [NSK basic life equation](https://www.nsk.com/content/dam/nsk/am/en_us/documents/bearings-americas/Super-Precision-Bearings.pdf#page=97). An opposed pair needs a separate load-sharing analysis.

![Mechanical Design bearing calculator](screenshots/mechanical-life.png)

For Dione, select **Pulley spacing**. A 300 mm pitch length and two 31.83098862 mm pitch diameters return approximately 100 mm between centers. Try 310 mm. The new spacing is 105 mm. The calculator leaves the model unchanged.

Call `maccad_engineering` without arguments to get each input name, unit and example. For a result, send the calculation and exactly its inputs. For example, send `{"calculation":"bearing","code":"7208BW","inputs":{"loadN":3550,"rpm":1500}}`. Read `equation`, `assumptions` and `results` together. These are preliminary estimates with idealized loading. Confirm actual material, environment, duty cycle and design limits before fabrication.

| Calculation | Scope |
| --- | --- |
| `transmission` | [Two-stage drive, backlash, output shaft bending, preload and operating margin](#inspect-a-loaded-transmission). |
| `gears` | [Speed and torque](https://make.cs.umass.edu/uc/gears.html) for a single ratio. Enter efficiency as a fraction. |
| `bearing` | Basic L10 life for a catalog ball bearing. Enter the equivalent dynamic load on that bearing. |
| `shaft` | [Simply supported beam](https://www.purdue.edu/freeform/me323/wp-content/uploads/sites/2/2026/03/practice-exam.pdf#page=13) under a central point load. Set bore to zero for solid stock. |
| `spring` | [Helical spring rate](https://www.eng.buffalo.edu/mceer-reports/17/17-0007.pdf#page=58) and force in the linear range. Use active turns. |
| `beltLength`, `beltCenters` | [Open belt](https://sitams.ac.in/wp-content/uploads/2026/02/23MEC242T-KOM-Notes-226.pdf#page=121) with straight tangent spans and circular wraps. The inverse solves numerically. |
| `fastener` | [Axial stress](https://ntrs.nasa.gov/api/citations/20210024657/downloads/TM-20210024657.pdf#page=13) and minimum stress area with equal bolt forces and a supplied allowable. Excludes joint stiffness and fatigue. |
| `expansion` | [Free linear expansion](https://sibor.physics.tamu.edu/wp-content/uploads/sites/15/2022/03/chapter14HASversion4.pdf#page=17). Negative temperature changes model cooling. |
| `runningFit` | **Operating fit** estimates the radial gap and probability of interference for independent normal diameters. In the sample, take the shaft temperature rise from 50 to 0 °C. The mean gap grows from 0.018 to 0.030 mm. |
| `rotor` | **Loaded rotor** reports bearing reactions, combined stress and the first critical speed of a point mass on a massless shaft. Move the 900 N load to midspan at 120 mm to balance both reactions at 450 N. |
| `toothContact` | **Gear contact** estimates pressure at the pitch point for an external spur pair. Supply the combined reduced elastic modulus. Double the face width and the modeled peak pressure falls by a factor of √2. |

For fit and stack-up calculations use `maccad_iso_fit`, `maccad_shaft_fit` and `maccad_tolerance_stack`. Follow up with a geometry check on the actual model.

## Lay out a belt drive

Open [Dione Linear Stage](../Examples/collections/fixtures.md#237-dione-linear-stage) and recall **Drive**. To rebuild the top transmission in a blank design, call `maccad_insert_mechanical_part` three times with the document, current revision, `part:"detailed"` and `preview:true`. Apply each ready plan before requesting the next.

| Code | centerMM | Result |
| --- | --- | --- |
| P20 | [-50, 0, 76] | First 20-tooth pulley |
| P20 | [50, 0, 76] | Matching pulley 100 mm away |
| B60 | [0, 0, 76] | 60-pitch loop around both |

The default axis is Z. The loop spans local X. For a chain layout use S16 at ±64 mm and C48 at the midpoint. Check the complete pose with `maccad_check_assembly`. Contact and dynamics need separate analysis.

### Search the stock library

Call `maccad_mechanical_catalog` with an optional `query` or `boreMM`. For stock entries, use the code, `centerMM` and `axis`. Supply `lengthMM` only when listed. Choose `detailed` to see rail holes, spring turns, clip eyelets, pulley teeth and flanged nut holes. Edit the resulting sketches, moves or features directly.

| Parts | MacCad codes |
| --- | --- |
| Socket screw, washer, nut blank | SH6, W6, N6. For other thread sizes see `maccad_hardware_catalog`. |
| Retaining clip, rotary lip seal, O-ring | CL20, SE40, OR40 |
| Parallel key and matching hub, coupling sleeve | K6, KH20, SC14 |
| Spring, rail, ball screw with flange | SP20, LR15, BS16 |
| Belt and pulley, chain and sprocket | B60, P20, C48, S16 |

These are MacCad layout parts. Nut bores are smooth. The rail runs along local Y, with holes along local Z. The screw represents travel space and omits recirculating tracks. Loops represent swept paths. Their tooth forms, link shapes and masses are illustrative. Confirm vendor interfaces before ordering.

## Build a bearing cartridge

[Atlas Bearing Cartridge](../Examples/collections/hardware.md#236-atlas-bearing-cartridge) carries a hollow spindle on two opposed bearings. Open a copy, recall **Front bearing** and change `front_wall` from 7 to 8 mm. The larger carrier cuts into its neighbors. Run the assembly interference check to locate six intersections. Undo to restore the original fit.

[![Native Atlas cartridge](../Examples/screenshots/236-atlas-cartridge.webp)](../Examples/236%20Atlas%20Bearing%20Cartridge.maccad)

### Fit a bearing through MCP

1. Use the full or `motion` tool catalog. Call `maccad_mechanical_catalog` with `{"boreMM":40,"query":"angular"}`. Inspect mounting limits, single-bearing ratings and the manufacturer link.
2. Start with a 40 mm cylindrical journal at least 27 mm long. From `maccad_get_topology` copy the selector for the full circular outside edge at one end. Pass it as `shaftEnd` to `maccad_insert_mechanical_part` with `document`, `revision`, `code:"7208BW"`, `insetMM:9` and `part:"detailed"`. The center is 18 mm in from that end. Alternatively, supply `centerMM` and `axis` (x, y or z) directly. Placement captures the current position.
3. Inspect the report. Repeat with `preview:true`, wait for `maccad_plan_status` to become ready, then call `maccad_apply_plan`. Each insert checks for intersections with existing bodies, including hidden ones.
4. Use the new revision and same placement with `part:"housing"`, `wallMM:7`, `radialClearanceMM:0.02` and `prefix:"front"`. Inspect the 80.04 mm seat. The shoulder faces the negative axis. Set `reverse:true` to swap ends. Preview and apply again. The carrier wall, gap, bearing OD and depth are editable in **Model → Parameters…**.

Use `envelope` (default) for a single solid or tilted shaft. Use `detailed` on a principal axis to see separate rings and rolling elements. The angled shoulders indicate orientation. Ball size, count, internal profiles and mass are illustrative. Use the envelope for obstruction checks where the missing cage would matter. Check fits, lubrication, preload and load sharing separately.

### Bearing sources

NSK nominal bore × outside diameter × width in mm. Each record also returns minimum shaft abutment diameter, maximum housing abutment diameter and maximum fillet radius. Check the linked drawing for additional restrictions, including maximum shaft abutment where specified.

| NSK designations | Dimensions |
| --- | --- |
| [6200](https://www.nsk.com/engineering/6200-apn.html) | 10 × 30 × 9 |
| [6202](https://www.nsk.com/engineering/6202-apn.html) | 15 × 35 × 11 |
| [6203](https://www.nsk.com/engineering/6203-apn.html) | 17 × 40 × 12 |
| [6204](https://www.nsk.com/engineering/6204-apn.html) | 20 × 47 × 14 |
| [6205](https://www.nsk.com/engineering/6205-apn.html) | 25 × 52 × 15 |
| [6207](https://www.nsk.com/engineering/6207-apn.html) | 35 × 72 × 17 |
| [6208](https://www.nsk.com/engineering/6208-apn.html) | 40 × 80 × 18 |
| [7208BW](https://www.nsk.com/engineering/7208bw-apn.html) | 40 × 80 × 18 |

## Simulate a motor start

Open [Porrima](../Examples/collections/hardware.md#226-porrima-inertia-wheel). In **Model → Mechanical Design… → Calculations → Motor spin-up**, click **X** to measure the visible wheel’s inertia about its center of mass. Show only the rigid load and assign a physical density to every visible component before measuring. The input is a snapshot. Measure again after edits.

![Porrima motor speed rising in the native spin-up calculator](screenshots/porrima-spin-up.png)

With the sample 3∶1 drive and 0.6 N·m opposing load, the output reaches about **543 rpm in 0.5 s**. Increase **Output load** to **4 N·m**. The start margin goes negative and the wheel stalls. Reset and double the load inertia instead. The wheel approaches the same steady speed more slowly.

Via MCP, use `maccad_measure` with `kind:"mass"`, `visible:true` and `useBodyDensities:true`. Take X, Y or Z from `inertiaDiagonalKgM2`. Call `maccad_engineering` with `calculation:"spinUp"` to discover the inputs. Copy the sample values by key into `inputs`, replace `loadInertiaKgM2` with the measurement and repeat the call. Inspect `stalled`, `results` and the 101-point `trace` for speed, torque, acceleration, power and stored energy.

This analytical model starts from rest with a linear motor torque–speed curve. It applies forward transmission loss after rotor acceleration, with sliding friction and viscous drag at the output. The load opposes forward motion. A stalled load stays at rest. Electrical limits, compliance, reverse driving, heat and contact forces require separate analysis. Playback follows the saved kinematics independently.

## Inspect a loaded transmission

See how a gear load bends a shaft and uses up clearance inside a warm sleeve. Open a copy of [Achernar Spindle](../Examples/collections/machine-tools.md#225-achernar-spindle) and choose **Model → Mechanical Design… → Calculations → Loaded transmission**. The example supplies a journal and a liner. The two spur meshes, support span, load and temperatures below are illustrative inputs for a proposed drive.

[![Native shaft diagram with bearing reactions, torque, deflection and remaining radial clearance](../Examples/screenshots/225-achernar-transmission.webp)](../Examples/screenshots/225-achernar-transmission.webp)

1. Start with **Reset inputs**. The two stages reduce 1,800 rpm to **150 rpm**. At 95% efficiency per mesh, 4 N·m becomes 11.4 N·m on the countershaft and **43.32 N·m** at the output.
2. Choose **Cycle load**. The diagram ramps input torque up and down while speed, thrust and temperatures stay fixed. The displayed bending is exaggerated. Color shows local equivalent stress relative to the peak at full load. Pause and drag the slider to compare a lighter load with **Full load**.
3. Under full load, raise **Shaft temperature change** from 55 to **150 °C**. The 40 mm journal expands more than the liner. A negative radial margin flags contact with the assumed sleeve envelope. Return to 55 °C.
4. Increase **External thrust** from 160 to **500 N**. With 240 N initial preload per bearing, the left bearing unloads axially. Try −500 N to reverse the response. Reset before comparing designs.

The output angle lost on reversal equals the second mesh take-up plus the first mesh take-up divided by the second reduction. Enter tangential backlash at each pitch circle. At the default wheel diameters, **0.06 mm** and **0.05 mm** of lash give about **0.086°** at the output.

The second wheel loads a uniform shaft between two simple supports. The solver resolves tangential and separating loads from delivered torque and pressure angle. It evaluates bending and twist stress at the wheel and finds the maximum deflection analytically, which can occur away from the wheel. Axial reactions assume opposed bearings with equal linear stiffness until one unloads. The peak reaction is the resultant force on one bearing. Use a separate bearing model to estimate rating life.

The margin subtracts peak deflection from the freely expanded radial gap along a coaxial sleeve envelope. A negative result measures the predicted interference before contact redistributes the load. The model omits tooth flexibility, axial stress, local features, fatigue, transient effects, bearing compliance in bending and contact deformation. Use it to compare alternatives within those assumptions.

## Rank designs across operating conditions

1. In **Loaded transmission**, expand **Compare shaft diameters in the model**. Set **Shaft Ø** to `journal` and **Sleeve Ø** to `bore`. These bindings replace the two calculator diameters at each trial. Other inputs stay as entered.
2. Choose **Compare five sizes** with a **0.01 mm** step, **0.01 mm** minimum radial margin, **120 MPa** stress limit and a material rate of **10 per kg**. MacCad rebuilds five journals from **39.98** to **40.02 mm**. It checks cold and operating temperatures at full torque, along with the saved spindle rotation requirement.
3. Compare cost, remaining micrometers and stress. The **40.02 mm** journal leaves **8.54 µm** under hot load and misses the 10 µm minimum. The **39.98 mm** option leaves **28.53 µm**. **Preview** the least expensive feasible size, **39.98 mm**. Check the workspace preview and apply it or cancel. One **Undo** restores the original dimensions.

Cost uses the modeled mass of visible bodies and a common material rate. It excludes raw stock waste, tooling and machine time. Use the [batch estimator](solid-modeling.md#estimate-the-cost-of-a-batch) to examine those assumptions separately.

### Repeat the comparison through MCP

From the project root run the following with a fresh output directory. [The script](../Scripts/compare-transmission.py) opens a disposable copy, compares two conditions, previews the best feasible journal, applies it, verifies the result and checks one-step undo. The output includes the revised package, JSON measurements, full-load diagram of the baseline and an interactive Studio comparison. Omit `--output` for a temporary exercise.

```sh
MACCAD_BACKGROUND_TESTS=1 python3 Scripts/with-maccad-scratch.py \
  python3 Scripts/compare-transmission.py \
  /Applications/MacCad.app/Contents/MacOS/MacCad --output /tmp/AchernarReview
```

Call `maccad_engineering` with `calculation:"transmission"` for field names and sample inputs. Supply the complete numeric `inputs` object for results and a station-by-station `trace`. Optional `diagramFraction` between 0 and 1 adds the native PNG at that fraction of input torque. Numeric results always use the full input.

Use `operatingCases` with [maccad_design_study](mcp.md#run-a-design-study) or `maccad_check_design`. Each case supplies all fields except those in `bindings`. Bindings map engineering inputs to parameter names, with lengths in mm and angles in degrees. For example, construct the following object from the returned sample values.

```python
operating = {field["key"]: field["sample"] for field in calculation["fields"]}
del operating["shaftMM"], operating["boreMM"]
operatingCases = {
    "bindings": {"shaftMM": "journal", "boreMM": "bore"},
    "costPerKg": 10,
    "cases": [
        {"name": "Operating", "inputs": operating},
        {"name": "Cold", "inputs": dict(operating, shaftDeltaC=0, boreDeltaC=0)}
    ]
}
```

All 1–8 cases must meet each specified interval. Inspect the per-case readings in `metrics.operatingCases`. For ranking, `outputTorqueNm`, `retainedPreloadN` and `runningMarginMM` use the minimum across conditions. `peakBearingN`, `lostMotionDegrees`, `equivalentMPa` and `peakDeflectionMM` use the maximum. `materialCost` needs `costPerKg` and saved body densities. Vary up to three dimensions, rank by cost with peak deflection as the tradeoff and inspect the feasible frontier before selecting a preview. MacCad rechecks the engineering limits at tolerance corners and again in preview.
