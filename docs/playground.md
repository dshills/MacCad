# Physics Playground

[MacCad](../README.md) · [Assembly motion](assembly-motion.md) · [Connect an AI client](mcp.md#connect-a-client)

Spin a flywheel and let go. Follow the speed trace as the wheel coasts. Change the material, add resistance and see how much energy the same wheel stores.

[![Officina’s red flywheel coasting at 25.2 rpm, with speed and energy in the Playground inspector](screenshots/physics-playground.png)](../Examples/367%20Officina%20Flywheel.maccad)

## Spin the Officina flywheel

1. In **Help → Example Gallery**, search for **367 Officina Flywheel**. Open a copy.
2. Choose **Model → Physics Playground…**. Use **View → Face the shaft** to look straight down the axis.
3. Under **Test conditions**, set **Gravity** to **0** and select **Free spin past limits**. Choose **Restart test**.
4. Flick the ring in the viewport. Drag the background to orbit. To repeat the same release, choose **Reset**, type **120** in the rpm field and choose **Flick**.
5. Try **Pause**, then **Release** to continue. The mint trace shows signed speed. The amber number shows kinetic energy. Expand **Measurements** to see mass, inertia, total travel and peak kinetic energy.
6. Compare **Aluminum** and **Steel**. Restart each test and flick at 120 rpm. At the same speed the steel wheel stores about 2.9 times as much energy. Give both runs the same explicit damping to compare coast times.

**Restart test** remeasures mass and returns to the saved pose. **Reset** keeps the test conditions. **Done** restores the document. To save a joint position, choose **Move Joint**, set the angle or distance and choose **Apply**.

## Turn the lathe

Open **368 Officina**, choose **Model → Physics Playground…** and select **Lathe spindle**. Choose **View → Drive train**. Leave **Linked rotors** enabled, select **Free spin past limits** and restart. Flick the spindle at 120 rpm. The inspector tracks the spindle and each change gear. At 120 rpm input, look for speed magnitudes of 120, 160 and about 213 rpm in the gear train. Successive gears reverse direction. Gravity and resistance can quickly change the speed, so set both gravity and damping to 0 to inspect those ratios at constant speed.

## Try gravity, return and contact

- **Slide down an incline.** Open **128 Acrux Incline Gauge**. Drag the arrow uphill, hold it still and release. Compare gravity of −9.80665 and 0 along Z. Use a negative launch speed to flick toward the lower limit.
- **Add a return spring.** Set gravity to 0, spring to 10 N/m and neutral to 24 mm. Restart, move the slider to 34 mm and choose **Release**. The initial 0.1 N return force pulls toward 24 mm. Increase damping to slow the return.
- **Find an obstruction.** Open **220 Saros Contact Stop**. Set gravity and rebound to 0, turn on **Stop at contact**, then restart. Flick toward the trip pin. The handle should stop near 46.6°. MacCad checks both paths from the saved pose, including hidden bodies. It holds at the last verified point if it cannot resolve an interval.

### What the controls mean

| Control | Slide | Rotation |
| --- | --- | --- |
| Launch in the inspector | mm/s | rpm |
| Signed load | N | N·m |
| Dry friction | N | N·m |
| Damping | N·s/m | N·m·s/rad |
| Spring | N/m | N·m/rad |
| Spring neutral | mm | rad |
| Rebound | 0 holds at a stop, 1 returns the impact speed | Same |

Saved densities apply per body. Bodies without a density use 2,700 kg/m³. A material preset or custom density overrides the whole moving group for this test. The setting leaves finishes and the saved materials alone.

The solver measures the moving solids, projects gravity onto the selected axis and integrates one coordinate. A screw includes the translating load. Saved slider springs supply the initial rate and neutral point. Default damping equals 0.65 times effective mass or inertia per second. Friction opposes motion and can hold a stationary joint against a smaller applied load.

**Linked rotors** includes fixed-axis rotary groups from Compound Motion when the hinge body, pivot line and drive channel match. Speed follows the signed ratio. Each rotor contributes its inertia times the square of its ratio. Disable linking before checking contact. **Free spin past limits** allows a full-turn hinge to rotate indefinitely with no spring or contact guard.

Other degrees of freedom stay fixed. Joint limits alone do not prevent parts from passing through one another. Contact checking bounds travel along a single branch. It does not compute impact stress, slipping, deformation or the motion of a struck part. Treat results as design estimates.

## Run through MCP

Use `maccad_list_motions` to get the motion ID and current revision. Supply the open document handle and replace the sample revision and ID below. `maccad_test_design` runs offscreen with the saved assembly. For the flywheel, this test requests one second at 12 rad/s with no drag or gravity.

```json
{
  "document": "<document>",
  "revision": 1,
  "motionID": "<flywheel hinge>",
  "continuous": true,
  "velocity": 12,
  "gravity": 0,
  "damping": 0,
  "seconds": 1,
  "samples": 11,
  "minimumTravel": 10,
  "maximumSpeed": 13,
  "maximumImpacts": 0
}
```

Expect 12 radians of travel and no impacts. Set `minimumTravel` to 13 to see the failing measurement. Optionally bound kinetic energy with `maximumEnergyJ`. Without checks the status is `measured`. Unresolved contact paths cannot pass. The report includes the trace, signed loads, peak speed, peak kinetic energy, travel, impacts, density fallback count and any limiting body IDs.

Use radians for angular positions and rad/s for angular velocity in MCP. Slides use mm and mm/s. The optional `axis` selects a secondary motion coordinate. Set `gravityAxis` to `x`, `y` or `z`. The signed acceleration is `gravity`. Other settings are `densityKgM3`, `load`, `friction`, `damping`, `stiffness`, `neutral`, `restitution`, `stopAtContact`, `linkedRotors` and `continuous`.

For a live preview call `maccad_physics_playground` with `action: "open"`, the same document, revision, motion ID and test conditions. Omit duration, sample count and checks. Use its returned `sessionID` with the document and revision on subsequent calls.

| Action | Result |
| --- | --- |
| `show` | Pause and set an absolute `start` position and optional `velocity`. |
| `play` | Release from the current pose. Optionally set `velocity` and a playback `speed` of 0.25, 0.5, 1 or 2. |
| `pause` | Hold the current pose and preserve speed. |
| `status` | Inspect the current sample. |
| `close` | Restore the saved assembly. |
