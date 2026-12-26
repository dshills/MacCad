# Braccio · Balance a cinema crane

[MacCad](../README.md) · [Editable crane](../Examples/382%20Braccio.maccad) · [Bench projects](#bench-projects) · [MCP](#run-the-study-through-mcp)

[![Braccio with the Argento camera and Cardano head](../Examples/screenshots/382-braccio.png)](../Examples/382%20Braccio.maccad)

Change the camera load and watch the elevation drive struggle. Keep the shot and bring the torque down by moving the ballast on its rails. The camera, wrist and three gimbal axes move with the boom. The counterweight stays on the opposite side of the elevation pivot.

## Carry another 6 kg

1. Open **Help → Example Gallery → 382 Braccio** in the development build. Recall **Braccio** in Saved Views. Use **Cardano head**, **Drives** or **Ballast** for close inspection.
2. Open **Model → Machine Loads…**. During playback, choose **Photo Studio** to light the crane. In Studio, **Studio Controls** shows or hides the inspector so you can adjust the lighting or give the moving boom more room. The first run measures 2,111 active bodies. Press Play or drag the timeline through the 5.5-second move. **Elevation** peaks near 29.47 N·m with a 50 N·m drive limit.
3. In **Setup → Motion & loads**, select **Tilt**. Change **Added payload** from 0 to 6 kg. Keep the point at (2, 0, 32) mm. This adds mass at the camera. Its modeled parts already contribute their own mass.
4. Choose **Calculate**, then **First issue**. The timeline moves to the first sampled overload. Peak elevation demand reaches 100.79 N·m. The support margin still passes. A machine can stay upright and overload a motor.
5. Choose **Balance**. Compare 25 carriage positions, three ballast options and three pivot offsets. With the existing weight moved 225 mm back and the study pivot moved 10 mm toward the tip, the simulated peak falls to 21.68 N·m. Compare bearing forces too. The motor benefits far more than the bearing.
6. Choose **Compare** to switch between drafts at the same instant. To keep the bearing where it is, open **Setup → Support & balance → Keep original pivot**, calculate and run Balance again. Moving the carriage 250 mm back gives 23.24 N·m without moving the pivot.
7. **Save study** applies the active settings to the document. Save the file to keep them. Closing the panel discards unsaved changes. Study offsets move the simulated joint. They do not redrill a bracket, add a physical weight, or verify a new mechanical fit.

| Loaded at full extension | Balanced with the existing weight |
| --- | --- |
| [![Elevation over its limit](screenshots/braccio-overload.png)](screenshots/braccio-overload.png) | [![Braccio within the configured limits](screenshots/braccio-balanced.png)](screenshots/braccio-balanced.png) |

## Read the instruments

Select a joint to see its effort through the move. The horizontal dashed lines mark any positive and negative effort limits. The cursor follows the pose. On smaller windows scroll horizontally for the remaining values. Peak values are absolute over the sampled move. A negative power reading means the drive absorbs energy.

| Reading | How to use it |
| --- | --- |
| Drive and power | Rotary effort is N·m. Slide effort is N. Power uses relative joint speed. A spring can reduce motor effort without removing bearing load. |
| Bearing | Reaction at the moving joint, including all child links. Axial force is signed and radial force is a magnitude. A pair of bearings needs a separate load-sharing calculation. |
| Support | Top view of the rectangular stance. The large dot is the projected mass center. The colored dot is the center of pressure, which can move under acceleration. The shaded inset preserves the requested margin. A nonpositive normal reaction has no supported pressure point. |
| Flex | Weak-axis cantilever estimate from the joint bending moment, span and equivalent end load. Combined axial and bending stress is compared with the entered allowable. Zero wall thickness denotes solid stock. |
| Link mass | Evaluated link solids alone. The total includes the fixed group and any additional payloads. Every active solid counts, including hidden solids. Overlapping volumes are counted separately. |

**Setup → Materials & flex** edits physical properties independently of the finish. Normally each solid contributes its stored density. Missing values use the study fallback, and the footer counts those bodies. A joint material overrides density for all its direct solids. A section uses that joint material or the fallback modulus and allowable. Replace illustrative presets with the stock data for your design.

**Setup → Support & balance** edits the ground rectangle, gravity and the search range. Enter the limits you need before using Balance. Without a rating the corresponding channel is measured but unconstrained. Passing means all configured checks passed at the sampled times. The search ranks solutions by least added mass, then by peak torque or bearing force as selected. No passing candidate leaves the draft unchanged.

## Bench projects

Open a copy in the gallery and recall its first saved view. Use **Elevation** to lay out the links, **Support** for the plan, and **Assembly** to separate the parts. Dimensions below are in millimeters. For each plate select its solid in the model and create a shop drawing. Check the section, hole centers and clearances against the actual hardware.

| Model | First article | Try in Machine Loads |
| --- | --- | --- |
| [377 Lampo Desk Lamp](../Examples/377%20Lampo%20Desk%20Lamp.maccad) | Start with a 150 × 128 × 10 plate and a pivot 200 above the underside. Drill the sliding Ø48 weight with two Ø8.4 bores on 20 centers for the Ø8 rails. | Balance the arm. Compare the peak holding demand with the weight farther from the pivot. |
| [378 Corto Desktop Jib](../Examples/378%20Corto%20Desktop%20Jib.maccad) | Lay out the pivot 175 above a 210 × 156 base. Space the Ø14 tubes 30 apart. Bore the carrier Ø14.4 and add the three removable plates individually. | Balance the short jib and compare the carriage and pivot offsets. Repeat with the original pivot locked. |
| [379 Vela Monitor Arm](../Examples/379%20Vela%20Monitor%20Arm.maccad) | Use a 280 × 186 plate, two forward skids, a Ø44 column and 287 between shoulder and wrist. Check the 100 × 100 mounting pattern against a dummy plate. | Select Shoulder. Set the spring rate to zero. The peak motor torque rises, while the bearing reaction stays the same. |
| [380 Albero Balance Crank](../Examples/380%20Albero%20Balance%20Crank.maccad) | Align both Ø40 bearing seats at height 78. Check the Ø20 journal, Ø14 crankpin and 14.3-wide trim slots. Check the sliding weight by hand at both ends. | Run four turns, then Balance with bearing force as the objective. Compare the peak reaction with the original. |
| [381 Terna Robot Arm](../Examples/381%20Terna%20Robot%20Arm.maccad) | Start with a 260 × 246 × 14 base. Transfer shoulder, elbow and wrist centers from the side view. Make a flat linkage template before fitting drives. | Jump to the first issue. Reduce the Elbow payload from 1 to 0.5 kg and repeat. Check the 7 N·m limit. |

These are editable prototype layouts. Motors, internal attachments and instrumentation include simplified envelopes. Detail retainers, stops, fasteners, spring fittings and cable travel to suit the selected hardware. None of the models has been physically qualified.

## Run the study through MCP

Start with a copy. Include its `document` and current `revision` with each `maccad_machine_loads` call. The same tool works headlessly. The local [six-project exercise](../Scripts/verify-braccio.py) runs the complete workflow.

| Action | Inputs and result |
| --- | --- |
| `inspect` | Read the zero-based joint tree, material library, active or saved plan and preview state. |
| `simulate` | Supply a complete `plan` or use the current settings. Read `report.inertias`, `frames`, `firstIssue`, `peakEfforts`, `peakBearingN`, `peakPowerW` and `worstMarginMM`. Choose 3–601 samples, default 121. |
| `balance` | Search up to 256 combinations. Read `balance.trials` and check that `balance.bestIndex` exists. The report describes the winner or the original plan if no trial passes. |
| `show`, `play`, `scrub`, `pause`, `close` | Supply `balance.best` as the plan for Show. Scrub uses a fraction from 0 to 1. Inspect the returned frame, then close to discard. |
| `save`, `clear` | Save a plan or active draft, or remove the study. Use the returned revision. Call `maccad_save_document` to persist the document. Clear the study before replacing its joint tree. |

For Braccio, copy the inspected plan and set `axes[6].payloadKg` to 6. Simulate, then balance that same draft. For a fixed bearing, set `search.pivotOffsetsMM` to `[0]`. A custom study starts with a saved compound assembly. Use one axis row per joint in parent-first order. Points and directions are expressed in the assembled rest frame. Angles use degrees, travel uses mm and durations use seconds. Spring rates use N·m/rad or N/m. Material density uses kg/m³. Modulus and allowable stress use MPa.

## Limits of the calculation

The solver follows synchronized minimum-jerk moves between specified endpoints for up to 32 ordinary hinges and slides. It computes required reactions using gravity, angular inertia, centrifugal and Coriolis terms. Changing the mass changes required effort. It cannot stall the prescribed motion. Use [Experience](cardano.md) for controller tracking and motor response.

The stance assumes rigid contact on a horizontal rectangle. The study does not resolve slip, individual foot loads, flexible joints, nonlinear composite behavior, collisions, closed kinematic loops or impacts. The section check is a simple estimate. Refine the samples around fast motions and verify candidate geometry, structural capacity and hardware independently.
