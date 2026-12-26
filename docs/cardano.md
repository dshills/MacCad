# Cardano · Hold the horizon

[MacCad](../README.md) · [Build the five benches](cardano-builds.md) · [Camera rig](../Examples/376%20Cardano.maccad) · [MCP](#run-it-through-mcp)

Put an Argento camera on a moving base. Watch three motor axes compensate as the operator's handles tilt. Then turn control off at the same instant. The horizon in the viewfinder is a physical target in the model, so it follows the camera's actual orientation.

[![Cardano in Experience with the controller and reference traces](screenshots/cardano-experience.png)](screenshots/cardano-experience.png)

[Watch the eight-second comparison](assets/cardano-comparison.mp4). The rigid mount rotates by 12.08° RMS and the stabilized camera by 1.33° RMS over the full simulation, including startup. The native preview and movie use 481 samples. Other sampling rates can give slightly different summaries.

## Take the comparison shot

1. Open **Help → Example Gallery → 376 Cardano**. Recall **Cardano** in Saved Views. Open **Model → Experience…** and press **Run**.
2. Pause near **3.2 s**. Choose **Lens**. Set **Control** to **Off**, then **On**. The time stays fixed. Off locks the three controlled joints to their starting angles on the moving platform. On restores feedback. **Compare** overlays the traces independently of which run you are viewing.
3. Plot **Mount angle**. The angle measures the camera's complete rotation from its rest orientation, including roll. **Mount RMS** summarizes the whole run, including recovery from the initial tilt. A nonzero angle can be intentional when following a moving subject.
4. Choose a motor. Click a reading or change the plotted channel, then drag along the graph. Watch the current and the direction of the applied torque as the platform moves.
5. Choose **Done**, then **File → Export Animation… → Experience · compare control**. Automatic duration gives an eight-second Full HD comparison. **Experience · on board** exports just the controlled view through the saved **Lens** camera. **Experience · bench** shows the rig from the current view.

[![Synchronized view through both camera mounts](screenshots/cardano-comparison.png)](screenshots/cardano-comparison.png)

## Give a motor a new job

Open **372 Passo Linear Carriage** and select its motor. **Setup → Control** edits the initial position or velocity target, gains and voltage ceiling. Try 30 mm instead of 54 mm. The commanded move from −54 mm becomes 84 mm. During playback, **Target…** inserts a step at the current time and replaces later targets on that axis. Rewind before editing if the cutoff has latched. **Setup → Program** exposes the complete timed sequence.

**Setup → Loads** adds a sinusoidal support motion, a load pulse or additional payload. Try **374 Bilancia** with 0.18 N·m rather than 0.14 N·m and inspect the current between 1 and 3.5 s. Position uses mm for slides or degrees for rotary axes. Velocity and acceleration use the corresponding units per second and per second squared. The encoder reads motion relative to the bearing. Feedback position, speed and acceleration include the base. Proximity uses the nearest travel stop. A cutoff latches the drive off. Saturation means the command has reached the voltage ceiling.

**Save** applies the draft to the document as an undoable edit. Save the document separately to write it to disk. **Done** discards the draft. A comparison never replaces the controlled program.

## Choose a drive

In Passo, choose **Tune**, allow **4 A** peak current and **110 mm** peak tracking error, and try a custom pitch diameter of **14 mm**. Select **Auto-tune**. Compare the original row with the suggested controller before choosing **Preview best**.

- The study compares PID gains with estimates based on reflected inertia and drag. It ranks feasible rows by sampled root mean square error, then total supplied energy. Peak error includes the initial 108 mm offset. Overshoot is reported for a single target with a defined approach direction.
- Peak current is the highest individual motor current over the simulation. The limit applies across all axes. Negative cable slack also rejects a trial. If no trial passes, no replacement is offered.
- **Vary drive** explores shorter and longer travel per revolution and a hypothetical motor with increased torque constant and winding resistance. Supply actual motor data before using a result to select hardware.
- Transmission changes affect the motion study. For Passo, match the chosen pitch diameter in the [drum geometry and cord length](cardano-builds.md#372-passo). Check the idler, tension and travel before building. The study does not automatically resize the solid.

## Fit a measured run

In **375 Quiete Isolation Bench**, open **Setup → Measurements**, enable **Fit viscous damping** and import the [synthetic bench recording](../Examples/exchange/375-quiete-synthetic.csv). The saved model uses 5 N·s/m. The recording comes from an independent continuous spring and damper calculation at 8 N·s/m. Check whether the fitted curve follows the measured peaks and inspect the RMS residual before choosing **Preview fit**.

For a real recording, use UTF-8 CSV with exactly the following header and one reading per row.

```csv
time,position
0,1.5
0.010,1.493
0.022,1.454
```

Record absolute output position including base motion, in mm or degrees, at 3–3,601 strictly increasing timestamps within the program. Time is in seconds from the same trigger as the simulation. Limit the file to 256 KiB. Samples may be unevenly spaced. Align the initial conditions, load, sign, origin and trigger before fitting. The fit changes one viscous damping coefficient. A smaller residual alone cannot identify a real damper or distinguish sensor delay from model error. Save the source CSV separately.

## Run it through MCP

Use the motion tools in a local MCP session. Work on a disposable gallery copy. Include the document identifier and its current revision on each request below. Axis numbers index the program's axes array from zero. Joint numbers refer to the compound rig.

| Operation | Request |
| --- | --- |
| Read a saved program | `maccad_experience` with `{"action":"inspect"}` |
| Compare without opening a window | `maccad_experience_control` with `{"action":"compare","samples":481}`. Inspect `study.controlled` and `study.uncontrolled`, each with frames and, for camera rigs, `mountRMS`. |
| Compare at a fixed instant | `maccad_experience` with `{"action":"show","fraction":0.4,"mounted":true}`, then `{"action":"compare","uncontrolled":true}`. Set it back to false before retargeting. |
| Insert a step | `maccad_experience` with `{"action":"target","axis":0,"target":5}`. It resumes playback. Use `pause`, then `close` to discard or `save` to apply. |
| Tune Passo | `maccad_experience_control` with `{"action":"tune","axis":0,"maxAmps":4,"maxError":110,"varyDrive":true,"choices":[{"name":"14 mm drum","pitchDiameterMM":14},{"name":"18 mm drum","pitchDiameterMM":18}]}` |
| Fit Quiete | `maccad_experience_control` with `{"action":"correlate","axis":0,"fit":true,"path":"/absolute/path/375-quiete-synthetic.csv"}`. Inline `csv` can replace `path`. |
| Export Cardano | `maccad_export_animation` with `{"mode":"comparison","fps":24,"path":"/absolute/path/Cardano.mp4"}`. For one PNG use a new PNG path and `proofFrame: 84`. |

The three study operations read the saved program unless you pass a complete `program`. Preview `study.best` or `study.fitted` as the `program` for **show**. An absent result means no passing candidate or no improvement. Close any preview before **configure**, which replaces the entire saved program. Use **save_document** after applying an edit.

To author feedback, take a powered axis from [Experience](carrello.md#run-it-through-mcp), remove its voltage cues and add these fields. Use a free ancestor joint in the same direction as `baseJoint` when the platform has its own solids. Without it, the base motion is combined with the actuator on the same joint.

```json
{
  "control": {
    "mode": "position", "target": 0, "kp": 1.45, "ki": 0.18, "kd": 0.06,
    "limitV": 12, "targets": [{"time": 2, "target": 3}]
  },
  "disturbance": {
    "amplitude": 9, "frequencyHz": 0.55, "phaseDegrees": 90,
    "force": 0.04, "payload": 0.001, "startTime": 1, "endTime": 2
  },
  "proximity": 3
}
```

Use `velocity` for speed control. The derivative follows the measurement and the integrator is bounded. Force (N or N·m) and extra mass or inertia (kg or kg·m²) apply during the specified interval. The base oscillation runs continuously. Set `locked` to hold a joint at its start. Off locks controlled axes with a moving base and applies zero volts to other controlled drives. Passive axes continue moving.

### What the experiment covers

This is a scalar model along each joint axis. It composes actual nested poses for the mounted view but does not solve cross-axis inertial coupling, infer mass from geometry, simulate motor commutation or model a noisy six-axis IMU. Sensors report ideal simulated quantities. Drive candidates are bounded alternatives, without a guarantee of global optimality. The bench recording is synthetic and the projects have not been physically validated.
