# Drive a linkage under load

[MacCad](../README.md) · [Assembly constraints](assembly-motion.md#close-a-four-bar-linkage) · [MCP](mcp.md#solve-a-closed-mechanism)

Turn the crank on [Rivola](../Examples/collections/mechanisms.md#271-rivola-four-bar) and follow the left bridge pin. A 2 kg weight pulls against your hand as it rises, then helps turn the crank on the way down. The torque plot crosses zero at the top.

| Start · +0.72 N·m | Quarter turn · −0.96 N·m |
| --- | --- |
| [![Rivola’s red links leaning right before the crank turns](screenshots/rivola-start.png)](screenshots/rivola-start.png) | [![After 90 degrees both links lean left and the black bridge is still parallel to the base](screenshots/rivola-end.png)](screenshots/rivola-end.png) |

## Try the quarter turn

1. Open a copy of Rivola. Choose **Model → Linkage Study…**. Drive **#1 · Crank** at ratio **1** over **90°** in **18 steps** at **10 rpm**.
2. Set **Gravity** to **0, −10, 0** m/s² and **Input radius** to **30 mm**. This puts gravity in the drawing plane and makes the arithmetic easy to check.
3. Choose **Add trace point**, select **Crank** and enter **−30, 12, 19** mm. Choose **Add mass or force** and put **2 kg** on the same group with that same mass center. Leave the inertia and force components at zero.
4. Choose **Preview**. Open **Results** and scrub the slider. The pin follows a 60 mm radius arc from **−30, 12, 19** to **−114, 0, 19** mm. At the start gravity has a 36 mm lever arm, so the input must supply 20 N × 0.036 m = **0.72 N·m**. At the end the lever arm is −48 mm and the torque is **−0.96 N·m**. The input force advantage is **0.5×** throughout.
5. Choose **Done** and repeat with **180°**. The linkage straightens near 126.87°. With 18 steps the last complete sample is 120°. MacCad stops at the branch ambiguity. Shorten the sweep to 90°, choose **Save and run**, then save the document. **Run Linkage** replays it. **Edit Study… → Clear study** removes the drive settings while retaining the mechanism.

## Build your own drive

[Constrain the moving groups](assembly-motion.md#close-a-four-bar-linkage) and start away from any dead center. Drive one independent hinge per remaining freedom. Use **Add drive** to synchronize separate loops. For mirrored wings a ratio of **1** on one side and **−1** on the other can give opposing rotations. If a single rigid crank already couples both sides, drive that crank alone.

A positive ratio turns anchor B relative to A about A’s axis. Each drive starts in the assembly’s current pose. Change that pose to change the starting phase. The input sweep may be negative. Use positive RPM for its speed. MacCad solves the simultaneous spatial constraints between reported steps, reducing the internal angle increment as the motion becomes more sensitive. A stop reports the interval that could not be traversed on the current branch. A completed sweep checks linkage closure. Check clearances separately.

## Give a hinge a rise, return and dwell

In **Edit Study…**, enable **Cam** beside a hinge. The hinge follows a repeating angle profile. The ratio now sets cam turns per input turn. Negative ratios run the profile backwards. The small plot samples the same steps as the results.

Try [Leonardo](leonardo.md) in **Stroke**. Pause **Run Linkage** and compare **90°** with **270°** in **Results**. The crosshead is at the same height. Only the rising wings turn at their pitch journals.

| Setting | Leonardo | Effect |
| --- | --- | --- |
| Start | 180° | Start of the rise, from 0° to just below 360° |
| Duration | 180° | Rise and return combined, from 1° to 360° |
| Lift | −25° starboard, +25° port | Signed rotation about the hinge axis at mid-duration, from −180° to 180° |

For a comparison, change **Lift** on wing drives **#18** and **#19** to **0°** and preview again. Leave **Cam** checked. Unchecking it switches to continuous rotation. Choose **Done** to discard the preview.

MacCad prescribes the motion of an ideal follower. During the active interval its angle is lift × sin⁴(πu), where u goes from 0 to 1. Outside the interval the follower rests. MacCad subtracts the initial lift to keep the authored pose, including for intervals that cross 0°. The solver checks the reversal between frames. Use enough steps to capture short events in graphs and sampled peaks. The law does not generate a physical cam surface or check follower contact.

## Read the forces

- **Mass and force** entries add together. Unspecified parts are massless in this study. Mass centers, force positions and tracer points use the original assembly coordinates in mm. They move with the chosen group. Force vectors stay fixed in world axes. Choose **Offset force** to apply one away from the mass center.
- **Inertia** takes three principal moments in kg·mm² through the mass center, aligned with the original assembly X, Y and Z axes. Three zeros model a point mass. Each principal moment must be no greater than the sum of the other two.
- **Input torque** includes gravity, applied forces and inertia at constant shaft speed. It sums signed drive torques weighted by the instantaneous change in hinge angle per input radian. A cam can carry a load during dwell while contributing zero shaft torque. For a positive sweep, negative torque calls for braking. Kinetic energy includes translation and rotation. Potential energy uses the assembly origin as the gravity datum.
- **Mechanical advantage** divides input radius by the tracer’s travel per input radian. This is ideal tangential force gain. At a stationary tracer the ratio is undefined and the readout disappears.
- **Reactions** show joint loads on anchor B. The joint moment excludes the separate motor torque. With redundant supports the solver returns a minimum-norm distribution in scaled constraint coordinates. Actual sharing depends on stiffness and manufacturing tolerances.

Use these results to compare ideal rigid mechanisms under specified loads. Friction, compliance, contact impulses and aerodynamic loads are outside this calculation.

## Run the same study through MCP

Call `maccad_assembly_mechanism` with the document and revision. For Rivola, substitute the body ID in `mechanism.constraints[0].b.body` below. Pass this object as the `study` argument to `maccad_linkage` with the same document and revision.

```json
{
  "drivers": [{"constraint": 1, "ratio": 1}],
  "sweepDegrees": 90, "steps": 18, "rpm": 10, "inputRadiusMM": 30,
  "gravity": [0, -10, 0],
  "tracer": {"body": "CRANK_ID", "point": [-30, 12, 19]},
  "loads": [{"body": "CRANK_ID", "center": [-30, 12, 19], "massKG": 2}]
}
```

- Read `complete`, `stop` and `frames`. Each frame contains the input angle in `degrees`, optional `trace` and `dynamics`. Request `includePoses` for transforms in group order or `includeReactions` for all joint vectors. A load may include `inertiaKGMM2`, `forceN` and its application `point`.
- Add `previewStep: 9` for the 45° pose. Follow with `play: true` or `play: false` to play or pause the current preview. Send `previewStep: -1` to close it. These actions leave the model revision unchanged.
- Send the study with `saveStudy: true` to store inputs. Use the returned revision on subsequent calls. Omitting the study runs the saved inputs. Use `applyStep` to move the assembly permanently to a solved pose. Subsequent runs start there. Use `clearStudy: true` separately to remove the saved inputs.
- Drives use one-based constraint numbers. Steps are zero-based and include both endpoints, so the 18-step study has 19 frames. The study accepts 1–720 steps and up to four input turns, with up to eight revolutions per hinge.

Run `python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-linkage.py` after building Debug to exercise the workflow on a disposable copy.
