# Assembly motion

[MacCad README](../README.md) · [Joint setup](solid-modeling.md#connect-bodies-and-check-motion) · [Travel checks](solid-modeling.md#interpret-a-travel-check) · [MCP](mcp.md#check-assembly-travel)

To drive gears, pulleys or a feed together, [set up a motor](#run-a-motor-drive). You can also [export an MP4](#export-a-movie) from Model or Studio. These tools require MacCad 0.7.0 or later.

For joints, open **Model → Assembly Motion…**. Each joint moves a body and the parts attached to it. Choose the relationship by how the mechanism moves.

| Relationship | Motion | Example |
| --- | --- | --- |
| Fixed | Keep two faces aligned as their parent moves | [Lyra Transfer Arm](../Examples/README.md#23-lyra-transfer-arm) |
| Hinge | Rotate around the fixed face normal | [Circinus Rotary Dial](../Examples/README.md#66-circinus-rotary-dial) |
| Slider | Translate along the fixed face normal | [Acrux Incline Gauge](../Examples/README.md#128-acrux-incline-gauge) |
| Helical | Rotate and advance the same body together | [Carina Helical Dial](../Examples/132%20Carina%20Helical%20Dial.maccad) |
| Screw Drive | Rotate a modeled lead screw while its matching nut translates | [Meridian Screw Lift](../Examples/README.md#try-the-meridian-screw-lift) |

## Choose between a joint and a parameter

Use **Assembly Motion** when you want to move existing parts through a range and check the space they sweep. Use **Model → Parameters…** when changing the mechanism also changes its geometry.

- **Turn and lift one part.** In [Carina](#turn-and-lift-the-carina-dial), a helical joint turns the rotor and lifts it along the same axis. Change **Lead** to change the distance traveled per revolution.
- **Turn one part to move another.** In [Meridian](../Examples/README.md#try-the-meridian-screw-lift), preview **Screw Angle** from −360° to 0°. The screw rotates while the nut and carriage drop 10 mm. See [how to connect a screw drive](solid-modeling.md#drive-a-lead-screw-and-nut).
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

Open a copy of [Monarch Open Drive](../Examples/README.md#209-monarch-open-drive) and click **Play Drive**. At **30 RPM** the spindle makes three turns in six seconds and the carriage advances **24 mm**. In 0.7.0, use the slider and **Close** in the Motor Drive panel. In the [adaptive workspace](getting-started.md#navigate-the-adaptive-workspace), the model fills the window.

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

### Build a transmission

1. Choose **Motion → Set Up Motor Drive** or **Model → Motor Drive…**. Choose the first **Body**, its world **Axis**, **RPM** and **Turns**. Positive rotation follows the right-hand rule. Negative RPM reverses the input. Set **Custom center (mm)** if the automatic center misses the shaft. Enter a point on the axis in world coordinates.
2. Expand **Move together** and filter by name to include a chuck, its jaws or a timing mark. A moving body can belong to only one stage.
3. Use **+** to add a stage. Pick the driven **Body**, an earlier rotating stage under **Driven by**, and a **Link**. The minus button removes the last stage. Branches can share a driver.
4. Check the signed RPM or mm/min below the stage settings. Use **Reverse direction** to flip one branch. A native gear supplies its pitch diameter. For other wheels, enable **Manual pulley diameter** and enter the pitch diameter in millimeters. Update manual values when you resize a pulley.

| Link | Result for one turn of its driver |
| --- | --- |
| [Gear mate](../Examples/README.md#205-monarch-change-gear-train) | Driving pitch diameter divided by driven pitch diameter, in turns. Two external gears turn in opposite directions. A pinion and an internal ring turn together. |
| [Open belt or Crossed belt](../Examples/README.md#174-algedi-belt-drive) | The same diameter ratio. An open belt preserves direction and a crossed belt reverses it. |
| [Rack and pinion](../Examples/README.md#144-mintaka-opposed-racks) | Travel equals π times the pinion pitch diameter along a perpendicular axis. Reverse one rack on an opposed pair. |
| [Linear feed](../Examples/README.md#204-monarch-toolroom-lathe) | The distance entered in **mm / turn** along the chosen travel axis. |

Use parallel axes for wheels and matching modules for meshing teeth. MacCad applies motion to the starting arrangement. Place the parts, phase the teeth and model the belt path before playing. The study preserves the modeled geometry and does not calculate forces, slip or belt deformation.

### Check for collisions

Choose **2–61 sample positions** and press **Check for Collisions**. The check includes both endpoints, tests solid overlaps and pauses at the first overlap or incomplete check. Close the preview to return to the assembled pose. A clear result applies only at the sampled positions. Closely spaced samples can help find brief contacts. An incomplete check leaves some pairs unresolved.

## Export a movie

With a saved drive, use **Export Animation…** in the motor editor. To use a specific camera, close the editor, choose Model or recall a Photo Studio view, then choose **Motion → Export Animation…** or **File → Export Animation…**. Select a mode in the save panel and save the MP4. MacCad renders 1920 × 1080 H.264 at 24 fps with an opaque background.

- **Motor drive** uses the saved turns and RPM. Keep the duration between 0.25 and 60 seconds. For the [Monarch movie](../Examples/videos/monarch-power-feed.mp4), recall **Power feed** first.
- **Turntable** orbits the subject once and keeps the Studio separation. [Watch Spica rotate](../Examples/videos/spica-turntable.mp4).
- **Explode and assemble** follows the [saved layout](inspection-and-exchange.md#exploded-views) out and back. [Watch Spica come apart](../Examples/videos/spica-exploded.mp4).

The two camera and assembly exports default to six seconds. [MCP](mcp.md#run-a-motor-and-export-a-movie) can override timing and frame rate. The Spica movies use five and four seconds respectively.
