# Carrello · Film a moving subject

[MacCad](../README.md) · [Carrello model](../Examples/370%20Carrello.maccad) · [Impact bench](../Examples/369%20Corsa%20Impact%20Bench.maccad) · [MCP](#run-it-through-mcp)

Carrello carries an editable Argento camera along a 600 mm rail. Slide the camera across the scene, pan to follow the wheel, tilt and turn the focus ring. The wheel coasts on a separate axis.

[![Carrello running in the native Experience workspace](screenshots/carrello-experience.png)](screenshots/carrello-experience.png)

For feedback control, [try Cardano](cardano.md). Its **Tune** study can compare motors and transmission ratios without resizing the parts.

## Take the shot

1. In **Help → Example Gallery**, open a copy of **370 Carrello**. Recall **Carrello** under Saved Views. Choose **Experience…** above the viewport or in the **Model** menu.
2. Press **Run**. On **Travel**, the number in mm is the sled coordinate relative to the rail center. It starts at −296 mm. The scope shows winding current and an orange time marker. Pause or drag the time slider to inspect the move.
3. Switch to **Lens**. Watch the orange pointer rotate while the illuminated markers shift in perspective. Switch to **Bench** to see the pan and tilt motors follow the shot. Try **Focus** to watch the roller turn opposite the ring. The helicoid translates with the ring.
4. At about 11.39 s the travel switch cuts drive voltage. The sled coasts just past +292 mm. Pan cuts out separately at about 11.48 s. Select a different axis to inspect its speed, voltage and current.
5. Rewind. Try **Brake**, **Reverse** or **Forward** on the rail. Each command replaces later voltage cues on that axis. Brake sets zero terminal voltage, so the motor provides electrical braking. A tripped switch stays latched for that run. Rewind to a point before the switch before changing the move.
6. **Done** discards the preview and restores the original view. **Save** commits the preview to the document in one undoable change. Save the document normally to write it to disk.

| Camera head | View from the mount |
| --- | --- |
| [![Argento, tilt bearings and focus roller](../Examples/screenshots/370-head.png)](../Examples/screenshots/370-head.png) | [![Rotating index wheel from Argento](../Examples/screenshots/370-mounted.png)](../Examples/screenshots/370-mounted.png) |

Close playback, recall **Carrello** and choose **File → Export Animation…**. Choose **Experience · bench**, then repeat with **Experience · on board**. Automatic duration gives two synchronized 12-second, 24 fps Full HD movies. An explicit duration retimes the same simulation. The saved **Lens** camera defines the starting viewpoint on the selected joint. Without that named view the current camera is attached to the joint. The mount follows position and viewing direction. Focus motion drives the mechanism, without optical ray tracing through Argento’s lens elements.

## Compare reductions

Select **Travel → Setup → Drive**. Set **Minimum travel** to 580 mm and **Peak A** to 2. Choose **Compare five reductions**. Each row varies the output travel per motor turn, keeping the other axes and cues in the study. **Try** previews a passing row. With the original settings, 0.65 mm/turn meets both targets. Try a different row and compare the distance at cutoff with the final position to see how much of the move happens while coasting.

For an obvious miss, enter **0.40 mm/turn**, choose **Apply to preview**, close the sheet and run. The sled moves too slowly to reach the switch in 12 seconds. Pan still finishes its original move and the wheel drifts off center. Reopen the original for the electrical exercise.

## Exchange a motor with ELab

The [sample schematic](../Examples/exchange/370-motor.elab) is an ELab v4 project. The MacCad example works independently of ELab.

1. Open **Travel → Setup → Drive → Read ELab…** and select the sample. Check the positive 12 V source and 0.65 mm/turn reduction. MacCad imports an unlocked brushed DC motor connected directly to a grounded DC source. Other drive circuits require separate analysis.
2. Choose **Export load…**, select the original schematic as the template and save a **new** file. MacCad adds the reflected payload inertia and viscous damping to the motor model, preserves the wiring and clears obsolete recordings. Use the original schematic each time to avoid adding the load twice.
3. In ELab, run the exported circuit for 200 ms from rest. Expect about **4,773 rpm** and **0.2505 A**. The handoff represents the constant-voltage segment. Stops, voltage cues, contact, gravity, external forces and dry friction remain in MacCad.

The **Cable** value subtracts the sampled straight-line distance between two declared endpoints from the available lead length. A negative number flags insufficient reach. Check routing, bend radius and strain relief separately.

## Calibrate from a measurement

Measure steady speed under the same constant voltage, payload, load and orientation on a spring-free axis, away from limits. Enter the signed speed in mm/s or °/s and label the observation. **Calibrate** estimates viscous damping and retains the previous prediction with the observation. A result requiring negative drag is rejected. Choose **Save** in Experience to keep the calibration.

For practice on a copy, enter **40 mm/s** on the original Travel axis and label it **Illustrative**. Run again and compare the new steady speed to the original 51.71 mm/s. This exercise uses a hypothetical reading. No physical slider measurements are included.

## Try the impact bench

[![Corsa impact bench](../Examples/screenshots/369-corsa.png)](../Examples/369%20Corsa%20Impact%20Bench.maccad)

Open **369 Corsa Impact Bench**. Run Experience and pause at 1 second. The two 0.5 kg carriages start with a 64 mm bumper gap. At 0.712 s, the orange carriage transfers its speed to the blue one. In **Setup → Program**, change the contact’s `bounce` from 1 to 0 and press **Preview program**. Both now move at **45 mm/s**. Change the initial sled speed in **Setup → Drive** with **Start mm/s** to test a slower approach.

## Run it through MCP

Use the [local MCP host](mcp.md) with the motion tools or the full catalog. Send the document identifier and current revision with each request. Use the revision returned by each edit. Joint indices address the compound rig. Axis indices address the program’s ordered `axes` array. Both start at zero.

| Tool | Exercise |
| --- | --- |
| `maccad_experience` | `inspect` returns the rig and saved program. `simulate` accepts an optional replacement program and 2–601 output samples. Inspect `run.events`, `frames`, `peakAmps`, `suppliedJ` and `minimumSlackMM`. |
| `maccad_experience` | `show` at `fraction: 0.4` with `mounted: true`. Use `play`, `pause`, then `command` with `axis: 0` and `volts: -5`. Inspect `activeProgram`. Use `close` to discard or `save` to accept. |
| `maccad_experience` | `configure` replaces the full saved program. `clear` removes the program and leaves the compound rig. Close preview first. |
| `maccad_experience_trials` | Compare up to 32 replacements on a saved powered axis. Passing zero-based indices are ranked by total supplied joules across the rig. |
| `maccad_experience_bench` | Use `importMotor` with a local `path`, `exportLoad` with `templatePath` and a new `path`, or `calibrate` with `label` and `speed`. Supply `axis` for all three. |
| `maccad_export_animation` | Use mode `experience` or `mounted` and a new MP4 path. For a single PNG, use a PNG path and `proofFrame` from 0 to 287 at default timing on Carrello. |

Add the current document and revision to this trial request. The first option misses travel, the second passes and the last exceeds the illustrative price ceiling.

```json
{
  "axis": 0,
  "minimumTravel": 580,
  "maxAmps": 2,
  "budgetUSD": 40,
  "trials": [
    {"travel": 0.4, "costUSD": 25},
    {"travel": 0.65, "costUSD": 31},
    {"travel": 0.9, "costUSD": 51}
  ]
}
```

For a new model, save a parent-first rig with `maccad_compound_motion`. Open **Experience → Setup → Program** to edit the advanced program or use `configure`. Specify seconds, up to 12 independent axes, limits, inertia and initial conditions. Slides use mm and kg, rotations use degrees and kg·m². Motor and load parameters use SI units. Use `travel` for output per motor revolution, `sensor` for cutoff position and time-ordered `cues` to change voltage. A follower applies a fixed gain to a driven coordinate. Use `cameraJoint` for a mounted view.

The solver advances at up to 1 ms per step and splits steps at voltage changes. It models declared parallel slide contacts in disjoint pairs, independent axis loads and rigid parent transforms. It does not infer arbitrary solid contact, transmitted multibody forces, motor thermal limits or electrical protection. The examples are motion studies. Hardware fit and load capacity need separate checks.
