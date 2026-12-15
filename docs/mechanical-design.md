# Mechanical design

[MacCad](../README.md) · [MCP connection](mcp.md#connect-a-client) · [Fit a coupling](mcp.md#fit-a-coupling-to-two-shafts)

## See inside an assembly

Open [Dione](../Examples/README.md#237-dione-linear-stage) in the development build. Choose **Model → Assembly Lens → Dependencies**, then **lift**. Ten bodies turn cyan. The rails, belt and screw shafts stay in outline. Use the curved arrows to turn the view and **Copy Image** to share the projection. The view includes hidden bodies and leaves the document unchanged.

![The ten moving Dione bodies](screenshots/assembly-lens.png)

| View | Try it |
| --- | --- |
| X-ray | In [Atlas](../Examples/README.md#236-atlas-bearing-cartridge), clear the selection and select the spindle and inner races to show them through the carriers. |
| Clearance | Select **Stepped coupling** in [Atlas Input](../Examples/README.md#235-atlas-input-coupling). Enter 0.05 mm. Both journals have 0.03 mm radial gaps. The color represents each body's nearest gap to the reference. Red denotes positive overlap volume. |
| Power flow | Open [Alrescha](../Examples/README.md#228-alrescha-reduction-drive). Follow the animated pulses along the saved motor links. Followers share a color. Pulses indicate transmission order, independent of speed. Reduce Motion disables animation. |
| Dependencies | Choose a named dimension to highlight its downstream bodies. The list includes the last dependency in each path. |
| Assembly order | Select **Captive slide** in [Janus](../Examples/README.md#230-janus-captive-slide). Right-click **Foot** and **Lapped bed** to keep them fixed. Follow the reverse of a verified removal path. Steps assume other loose parts are set aside. The search may miss paths requiring rotation or more than three discovered blockers. |

Through MCP, call `maccad_assembly_lens` with `document`, `revision` and one of the following argument sets. The response includes body IDs, a caption, rows and a native PNG. Add `includeImage:false` for data alone or a ready `planId` to compare a proposal. For live travel use [motion checks](mcp.md#check-assembly-travel).

- `mode:"xray"` with `bodyIDs`.
- `mode:"clearance"` with one ID in `bodyIDs` and `thresholdMM`.
- `mode:"dependencies"` with `parameter:"lift"`.
- `mode:"power"` with optional `phase` from 0 to 1.
- `mode:"assembly"` with `bodyIDs` and optional `fixedBodyIDs`. Check for `status:"clear"` before using the step translations.

## Insert a component

Choose **Model → Mechanical Design…** in the development build. Search by code, name or bearing bore. Choose **Envelope**, **Detailed** or a bearing **Housing**. Set the axis and center in millimeters, then choose **Preview in Model**. Inspect the checked preview before applying it. One undo removes a whole insertion.

![Mechanical Design component chooser](screenshots/mechanical-stock.png)

## Estimate a mechanism

Choose **Model → Mechanical Design…**. Search for **7208BW** and choose **Estimate bearing life** to carry that bearing into **Calculations**. At the illustrative 3,550 N equivalent dynamic load and 1,500 rpm the basic rating life is about 11,111 hours. Double the load. The estimate falls to one eighth. The calculation uses the [single-bearing rating](https://www.nsk.com/engineering/7208bw-apn.html) and [NSK basic life equation](https://www.nsk.com/content/dam/nsk/am/en_us/documents/bearings-americas/Super-Precision-Bearings.pdf#page=97). An opposed pair needs a separate load-sharing analysis.

![Mechanical Design bearing calculator](screenshots/mechanical-life.png)

For Dione, select **Pulley spacing**. A 300 mm pitch length and two 31.83098862 mm pitch diameters return approximately 100 mm between centers. Try 310 mm. The new spacing is 105 mm. The calculator leaves the model unchanged.

Call `maccad_engineering` without arguments to get each input name, unit and example. For a result, send the calculation and exactly its inputs. For example, send `{"calculation":"bearing","code":"7208BW","inputs":{"loadN":3550,"rpm":1500}}`. Read `equation`, `assumptions` and `results` together. These are preliminary estimates with idealized loading. Confirm actual material, environment, duty cycle and design limits before fabrication.

| Calculation | Scope |
| --- | --- |
| `gears` | [Speed and torque](https://make.cs.umass.edu/uc/gears.html) for a single ratio. Enter efficiency as a fraction. |
| `bearing` | Basic L10 life for a catalog ball bearing. Enter the equivalent dynamic load on that bearing. |
| `shaft` | [Simply supported beam](https://www.purdue.edu/freeform/me323/wp-content/uploads/sites/2/2026/03/practice-exam.pdf#page=13) under a central point load. Set bore to zero for solid stock. |
| `spring` | [Helical spring rate](https://www.eng.buffalo.edu/mceer-reports/17/17-0007.pdf#page=58) and force in the linear range. Use active turns. |
| `beltLength`, `beltCenters` | [Open belt](https://sitams.ac.in/wp-content/uploads/2026/02/23MEC242T-KOM-Notes-226.pdf#page=121) with straight tangent spans and circular wraps. The inverse solves numerically. |
| `fastener` | [Axial stress](https://ntrs.nasa.gov/api/citations/20210024657/downloads/TM-20210024657.pdf#page=13) and minimum stress area with equal bolt forces and a supplied allowable. Excludes joint stiffness and fatigue. |
| `expansion` | [Free linear expansion](https://sibor.physics.tamu.edu/wp-content/uploads/sites/15/2022/03/chapter14HASversion4.pdf#page=17). Negative temperature changes model cooling. |

For fit and stack-up calculations use `maccad_iso_fit`, `maccad_shaft_fit` and `maccad_tolerance_stack`. Follow up with a geometry check on the actual model.

## Lay out a belt drive

Open [Dione Linear Stage](../Examples/README.md#237-dione-linear-stage) and recall **Drive**. To rebuild the top transmission in a blank design, call `maccad_insert_mechanical_part` three times with the document, current revision, `part:"detailed"` and `preview:true`. Apply each ready plan before requesting the next.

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

[Atlas Bearing Cartridge](../Examples/README.md#236-atlas-bearing-cartridge) carries a hollow spindle on two opposed bearings. Open a copy in the development build, recall **Front bearing** and change `front_wall` from 7 to 8 mm. The larger carrier cuts into its neighbors. Run the assembly interference check to locate six intersections. Undo to restore the original fit.

[![Native Atlas cartridge](../Examples/screenshots/236-atlas-cartridge.png)](../Examples/236%20Atlas%20Bearing%20Cartridge.maccad)

### Fit a bearing through MCP

1. In the development build, use the full or `motion` tool catalog. Call `maccad_mechanical_catalog` with `{"boreMM":40,"query":"angular"}`. Inspect mounting limits, single-bearing ratings and the manufacturer link.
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
