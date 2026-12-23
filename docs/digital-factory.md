# Digital Factory

[MacCad](../README.md) · [Falco Pro pivot](#check-the-falco-pro-pivot) · [Eight factory examples](../Examples/collections/factory.md) · [Control through MCP](mcp.md#run-a-machining-cycle)

Turn a Ø60 × Ø46 mm tube into a close-focus shade for Argento. Follow the gripper into Vettore, watch the bore open, then slow down the exchange between spindles. Rewind to see exactly which pass removed the material. Digital Factory debuted in 0.43.0. The Falco Pro study requires 0.44.0 or later.

[![Vettore twin-spindle machining cell with its guards open](../Examples/screenshots/353-vettore-twin-spindle-turn-mill.png)](../Examples/353%20Vettore%20Twin%20Spindle%20Turn%20Mill.maccad)

## Run Vettore

1. Choose **Help → Example Gallery**, search for **Vettore** and open a copy of 353. Recall **Tooling** for a close view of the insert, or **Spindles** for the transfer.
2. Click **Digital Factory** above the model or choose **Model → Digital Factory…**. Click **Run**. Use the speed menu to switch to **0.25×**.
3. The operation menu jumps to the **end** of a step. Pick **Bore**, rewind to **Face** and drag forward through **Thread**. The name changes as the next operation starts.
4. At **Sub clamp**, the counterspindle captures the barrel. Scrub through **Main release** and **Withdraw sub**. The part changes carrier without jumping. **Finish** turns the last strip that the main jaws held.
5. Choose **Check → Export stock STL…** to save just the simulated workpiece at the current instant. The binary mesh uses millimetres in the blank’s local frame. **Done** or Escape restores the original model. To change cameras for another run, exit the preview first.

![The insert at the end of Thread on Vettore, in the Tooling view](screenshots/vettore-thread.png)

![Digital Factory controls on the pocket mill](screenshots/factory-controls.png)

For a closer look at the finished barrel, open **352 Argento Lens Barrel**, recall **Counterspindle** and seek to the end. The shorter rig cuts the same part without the loader.

![Bored and grooved barrel held in the counterspindle](../Examples/screenshots/352-argento-lens-barrel.png)

## Make the Argento shade

[![Argento with its new shade](../Examples/screenshots/354-argento-close-focus-shade.png)](../Examples/collections/factory.md#354-argento-close-focus-shade)

**Follow the metal.** Example 352 has the same turning program as 353 without the loader. The cycle starts with a 50 mm tube. The bar enters the Ø46 pilot and enlarges it to Ø48. Facing leaves 48 mm of length. Vettore removes 33,386.51 mm³. The displayed spindle turns and seconds compress the sequence for playback. This job uses turning tools only.

1. In 353, choose **Setup → Study** and compare. Check all 49 required connections. In **Stock**, turn off **Tube inside diameter**. Run the comparison again. **Bore** now needs an existing opening. Restore 46 mm.
2. In **Operations**, select **Sub clamp** and expand **Required connections**. The Ø54.8 land between groove and thread runs from 37 to 43 mm. The relieved pads engage 5.5 mm on that land. Requiring 6 mm on a pad fails the check. **Main release** follows the handoff in the animated program.
3. At **Release barrel** the two bronze shoes support the smaller diameter. In **Inspect**, select the measuring face to attach the ray to a sensor. Its home direction is in world axes. The reading follows the body's leading face when the hardware moves. The saved 4.60 ±0.05 mm measures stand-off at one location. Use separate instruments to verify the bore and runout.
4. At **Discharge**, export the finished stock. Compare the [helical STL](../Examples/drawings/354-argento-shade.stl) and [section and setup sheets](../Examples/drawings/354-argento-shade.pdf) with [354 Argento Close Focus Shade](../Examples/collections/factory.md#354-argento-close-focus-shade). The camera uses a revolved axial section derived from the same operations, with annular thread detail. Regenerate the variant with `Scripts/argento_shade.py` after changing the supported profile. Changes to one open document do not update another.
5. In 354 recall **Axial fit**. Set **shade_lift** to 1 mm to clear the shoulder. Measure **Shade barrel** against **Shade pilot** in **Measure → Interference**. Changing **pilot_diameter** from 47.90 to 47.80 mm takes the radial gap from 0.05 to 0.10 mm. At 48.10 mm the parts overlap. Restore 47.90 and zero lift before running **Compound Motion**. The camera's replacement front ring supports a proposed bonded joint. Check adhesion, finish and image coverage on a physical sample before use.

[Inspect the separated parts](../Examples/screenshots/354-axial-fit.png) · [Inspect the two supports](screenshots/vettore-nest.png) · [Inspect the pickup](screenshots/vettore-pickup.png)

### Check a connection on your own machine

Under **Setup → Operations**, select a step, expand **Required connections** and filter the body list. **Support** and **Drive** check two posed solids for a gap within tolerance and no volumetric interference. **Grip** and **Seat** take a flat pad, an outward world direction from the spindle to the pad and a minimum continuous axial length. Use turned round stock for these checks. Add the connection and choose **Study** to compare. To change an existing requirement, remove the row and add the replacement.

These are declared checks at step ends. They can reveal a missing bearing contact or a floating part even when a collision sweep passes. Unlisted joints, load capacity, controller interlocks and intermediate engagement remain outside the check. A study flags failures for review and allows the animation to be inspected.

## Change a setup

**Setup…** pauses playback and opens a draft. **Check draft** validates the program structure and motion. **Apply & Preview** changes the setup and starts a fresh preview. Use **Cancel** to discard a draft, **Undo** to reverse an applied change and **Save** to keep it in the document.

| Example | Try this | Look for |
| --- | --- | --- |
| 347 Three Jaw Centering Chuck | Change **Stock → Diameter** from 60 to 56 mm. | **Workholding** shows 12 mm per jaw. At **Clamp**, the billet stays centered. A 90 mm blank exceeds the opening. |
| 348 Adaptive Milling Vise | Change depth from 80 to 72 mm. | Both jaws travel 16 mm. Raise the minimum grip above the engagement to see a warning in **Study**. |
| 349 Progressive Pocket Milling | Recall **Pocket**, seek to **Rough 3**, then advance through the fourth drill. | The mill leaves one pocket with a flat floor. Four holes break through the plate. |
| 350 Twin Spindle Transfer | Drag backward through **Sub clamp**. | The original carrier takes over at the same position. |
| 351 Automatic Inspection Gauge | Open **Setup → Study**. Change stock diameter from 60 to 59 mm and return to **Study**. | The two top readings stay on target. All four side readings move 0.5 mm outside their nominal position. |

![The milled and drilled plate in its fixture](../Examples/screenshots/349-progressive-pocket-milling.png)

## Program your own part

Start in Model with the blank selected. Digital Factory also works on a single stationary body. For moving equipment, set up links, slides, grippers, loads and handoffs in [Robot Cell](robot-cell.md) first.

1. **Stock** uses **Fit** to estimate a cylinder or block from the body's bounds. Confirm the dimensions, base center, spindle axis and radial direction. Local X and Y are centered on the base, with Z increasing along the spindle. Changing the simulated blank leaves the source solid untouched.
2. **Workholding** drives three balanced inward slides on a round blank or two opposing slides along X or Y on a block. Align the fixture with the stock datum and enter the open gap, jaw engagement and minimum grip. Choose **Clamp** and **Release** on the appropriate operations.
3. **Operations** associates each timed step with a station and an optional Robot Cell motion. A motion uses the axes that change from the preceding source step and any handoff at its end. Check these references after rearranging Robot Cell steps. The cutter path is specified separately in the stock frame.
4. For **Turn**, **Bore** and **Groove**, enter points as radius, zero, axial position. Change the start and end radii to cut a taper. **Face** travels inward at constant Z. **Thread** needs a cylindrical land, pitch and radial depth. Separate threads onto distinct lands.
5. For **Drill**, plunge down Z. For **Mill**, plunge or move in a straight line at constant depth. Specify a flat cutter radius and matching tool diameter. Enter usable reach, available access width and inside corner radius as applicable. **Study** flags a sweep that misses the original blank, including one entirely inside a tube opening. Scrub the cycle to check whether earlier passes have already removed the material.
6. For **Probe**, enter a local ray origin, direction, nominal distance and tolerance. The first forward intersection with the simulated mesh supplies the reading. A miss fails the check.

![Digital Factory operation editor](screenshots/factory-editor.png)

## Find the first conflict

Choose **Check → Sweep all moving solids**. The sweep follows rigid bodies including hidden parts, payloads and independently moving mechanisms. It compares different carriers, skipping fixed pairs and bodies on the same carrier. **Show contact** seeks to a reported hit. **Check current pose** checks one instant.

Use **Setup → Contacts** to search by body name, specify a minimum gap, list contacts at a time or sweep a pair. Review intentional interfaces such as guide slides and roller beds. **Allow** excludes that pair for the entire cycle. Remove the allowance to check it again.

- **Clear** covers the requested scope at the stated clearance and search tolerance.
- **Contact** identifies a confirmed pair. An intended cutter touching the raw billet is a real contact. On 349 the first touch is at 0.55 s. On Vettore, expect the insert nose to reach the raw stock at about 6.41 s in the parallel program.
- **Unresolved** means the search could not certify the entire interval. Check the reason and the time reached. Narrow the scope or use a higher probe budget through MCP.

For a repeatable second pass on Vettore, see the [extended verification](../Tests/Acceptance/Digital-Factory.md#extended-sweep). It checks the rest of the machine past the first touch without changing the saved allowances.

The sweep uses the authored, uncut solids, even if the simulated blank was resized. It excludes flexible lines and assumes external signals arrive. It cannot establish clearance against evolving stock. Keep intended material contact visible until you have reviewed the exact pair.

When a grip or seat check ends partway through a parallel turning pass, MacCad measures the remaining land at that instant. Try reversing the cut direction and compare the engagement at the same station stop.

## Compare process choices

Open **Setup → Study** to compare the draft with the same operations in series and the saved program. Rank by cycle time, removed volume or tool changes. Check the proposed programs make equivalent parts before choosing the one with less waste. Run the solid sweep separately.

Vettore overlaps infeed, turret indexing, loader positioning and counterspindle return with independent moves. The four overlaps reduce programmed time from **41.69 s to 38.49 s**. Turn off **Start alongside the preceding station** on **Index face**, then compare again. Concurrent stations must use different axes. The next group starts once all current operations have finished. Use the signal fields to gate a group. Playback stops at a missing input and offers a **Send** button.

For a tooling check, change **Rough 3** in 349 to a 1 mm reach and a 3 mm inside radius. **Study** points back to the operation. Restore 24 mm reach and 8 mm radius, then compare again. The checks use declared tool, jaw and stock dimensions. They do not infer every obstruction from an arbitrary part.

Round profiles and threads use analytic volumes. Milling and drilling subtract clipped polygonal cutter sweeps. Resolution affects the display, probe readings and polygonal estimates. The native preview uses 96 sectors. Timings are programmed durations and exclude external waits. The simulation does not generate controller code, predict cutting loads or certify machine safety.

## Check the Falco Pro pivot

In **Help → Example Gallery**, open [355 Falco Pro](../Examples/collections/transport.md#355-falco-pro). Recall **Pivot** for the working joint and **Service** for the exploded assembly. Use **Motor service**, **Stabilizer** and **Flight deck** to inspect the removable motors, three-axis camera and battery latches.

[![FP8 pivot and carbon tube on Falco Pro](../Examples/screenshots/355-pivot.png)](../Examples/drawings/355-assembly.pdf)

### Measure the fit before changing a part

1. Choose **Model → Manufacturing Checks → CNC Machining**. Expand **Pin and sleeve fit**. A single shaft and hole inspection pair can preselect the bodies. Confirm **Port fore FP8 pin** and **Port fore sleeve**.
2. Set the pin and bore diameter deviations to ±0.01 mm each. Enter 0.01 mm radial position, 11 mm minimum engagement and 0.06 mm maximum radial play. Choose **Measure assembled fit**. The Ø8.00 pin and Ø8.06 bore overlap by 11.9 mm axially.
3. Half the diameter difference gives 0.03 mm nominal radial clearance. Half the combined diameter deviations consumes 0.01 mm. Position consumes another 0.01 mm. The resulting range is **0.01 to 0.05 mm**.
4. Close the checks and change `sleeve_bore` to 8.02 mm. Reopen the panel and measure again. Worst-case clearance falls to **−0.01 mm**. Restore 8.06 mm and recheck.

The check selects the longest overlapping pair of parallel cylindrical lands with complete circular rims. Inspect shoulders and other lands separately. The position budget is an additional radial error beyond any measured eccentricity. The size limits are symmetric. A suggested bore centers the radial range inside the play budget. It cannot correct insufficient engagement.

### Catch an outdated operation

Open **Digital Factory → Study**. The saved program replaces the port fore pin with its stock envelope at the assembled location. Scrub from 0 to 4 seconds and use **Check → Check remaining stock here** at both times. The raw blank initially occupies the sleeve wall. Once the journal is turned, the pin clears the sleeve. Deliberate seating contacts can still appear. This is a virtual fit exercise. Machine the pin separately.

Change `pin_diameter` to 8.01 mm and rerun **Study**. The saved finishing pass still targets Ø8.00. **Match end diameter to design rim** checks the final station, axis, center and diameter against the selected design body. A mismatch is a prompt to review the workholding, program, drawing and gauges. No toolpath is silently rewritten. Restore 8.00 mm.

In **Setup → Stock**, **Minimum turned wall** checks the thinnest radial section on a hollow turned profile, including thread roots. A solid blank with no bore or an additional milling pass leaves this screen unverified. Use the operation's tool reach, access width and inside radius to check the declared approach.

### Follow the service sequence

[![Exploded Falco Pro](../Examples/screenshots/355-service.png)](../Examples/drawings/355-assembly.pdf)

Follow the [assembly sheets](../Examples/drawings/355-assembly.pdf) and open the four part drawings from the [lesson](../Examples/collections/transport.md#355-falco-pro).

1. Locate the brass sleeve in the carrier. Put one FS8 spacer on each side between the carrier and the anchor lugs.
2. Align the bores, insert the FP8 pin from the marked head side and locate the open RC8 band in the lower groove. Compare the 0.90 mm groove with the 0.80 mm band.
3. Inspect the tube pocket and motor plate holes before fitting the pod. In **Compound Motion**, park the rotors at 0° before folding. A 2 mm spinning-disc margin runs out near 22.88° of steering. The parked-blade exercise samples seven positions from 0° through 90°.

**Model → Mechanical Design** includes the FP8 pin, FS8 spacer, OR8 seal and RC8 retaining band alongside bearings, fasteners and springs. The [external ring dimensions](https://www.advancedfluidsolutions.co.uk/8mm-External-Circlip-DIN-471-Spring-Steel) inform a simplified installed band without plier lugs. The [8 × 1.5 mm seal](https://tameson.com/products/s22kg-x100-nbr-o-ring-8-x-1p5mm-od-11mm-70-shore-a-100-pieces) represents the free shape. Check the actual supplier drawing, retention, gland and compression separately.

### Reproduce the shop studies

Run [verify-falco-pro.py](../Scripts/verify-falco-pro.py) from the repository with the installed release using `python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-falco-pro.py --app /Applications/MacCad.app`. It checks the aircraft in place and repeats the material operations on disposable machine copies. Specify `--output` to save native views, PDFs and local-frame stock meshes.

| Machine | Study | Remaining work |
| --- | --- | --- |
| Vettore | Turn the Ø8 journal, groove and gauge the pin | Machine the hex socket separately |
| Torricelli | Turn and bore the FS8 spacer from tube | Verify parting and thin-part holding |
| Galvani | Check the Ø12 sleeve seat and indexed Ø10.1 tube pocket | Two local stock envelopes. Profile the outside and verify the indexed fixture separately |

These studies exercise stock removal and measurement. The original machine programs belong to different jobs. The verifier leaves their axes stationary and does not qualify machine travel, clamping, cutting conditions or flight. A 4 N to 5.2 N carrier comparison uses a fixed-end aluminum approximation for relative stiffness only.
