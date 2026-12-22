# Cam Designer · A pair of dancing followers

[MacCad](../README.md) · [Doppio Camshaft](../Examples/317%20Doppio%20Camshaft.maccad) · [Compound Motion](assembly-motion.md#synchronize-independent-tracks) · [MCP](mcp.md)

[![Doppio, a brass disk cam and a blue face cam on a shared arbor](../Examples/screenshots/317-doppio.png)](../Examples/317%20Doppio%20Camshaft.maccad)

Make a pair of figures take turns. The brass disk lifts one red roller while the second waits in a blue groove. One turn of the shaft returns both lifters to rest.

## Bring the second lift forward

1. Open a copy of **317 Doppio Camshaft**. Choose **Model → Compound Motion…** and set **Drive** to 60°. The first follower rises while the second stays down. Close the panel.
2. Search for **Cam Designer** with Command-K. Choose track **2**. Change **Delay** from **60°** to **20°**, then press Tab. Scrub the shaft to 60° and compare the lift curves. The second roller now rises **4.224 mm**.
3. Choose **Update cams**. Open Compound Motion again and try the same angle. Watch the second roller follow the new channel. Undo restores both the channel and its timing.

![Doppio in Cam Designer with two lift curves](screenshots/cam-designer.png)

You can also use [Motion Sequence](motion-designer.md#read-a-motion-sequence) to change the timing on a recognized set. Select the follower and stage the new timing. **Save sequence** regenerates its cam. For pressure and curvature diagnostics, use Cam Designer.

## Make a new cam set

Start with a blank document. Open **Cam Designer** and choose **Disk** for a roller following the outside edge or **Face groove** for a roller running between two walls. Add up to four tracks. Each has a separate roller and lifter. The colored curves share the same shaft clock. Select a track to emphasize its curve.

- **Pitch radius** measures the distance from the shaft center to the roller center at rest. **Roller radius** controls the profile offset. **Lift** is total travel along Y.
- **Delay**, **Rise**, **High dwell** and **Return** are durations in shaft degrees. Any remaining angle holds the roller at its low point. Set a dwell to zero to omit it.
- Compare **Velocity**, **Acceleration** and **Pressure**. Double the shaft rpm and peak velocity doubles while peak acceleration quadruples. Increase pitch radius or lengthen the rise to reduce the pressure angle.
- **Build cams** creates native sketches, extrusions, channel cuts and a Compound Motion rig in one edit. A generated set supports timing and size changes with the same track count and types. Start another document to change its structure. Direct sketch or history edits can prevent Cam Designer from recognizing a set. Shaft rpm and limits are study settings.

## What the curves mean

The dashed line shows the roller center in the cam frame. The profile follows the normal to this line, offset by the roller radius plus 0.04 mm for a disk or 0.18 mm per groove wall. Each lift uses cubic displacement `3u² − 2u³` over its interval. Acceleration can jump where intervals meet. The study includes both one-sided values. It checks pressure and signed curvature at intervals up to 0.5° and samples the deviation of each fitted cubic at seven interior points. Build is blocked for an offset factor at or below 0.02, sampled profile error above 0.015 mm, or a peak above the selected limits.

These checks screen geometry. The playback prescribes follower displacement. It omits roller spin, friction, contact forces and backlash. For a physical mechanism, design the shaft connection, bearings, lifter retention and mounting. An outside follower needs a return force. Check the actual running fit and full assembly separately. Doppio is a digital motion study.

## Drive it through MCP

Use `maccad_design_cam` in the full catalog or the `motion` group. In a blank document, replace the handle and revision in this request.

```json
{
  "document": "ID",
  "revision": 0,
  "action": "analyze",
  "rpm": 40,
  "pressureLimit": 35,
  "accelerationLimit": 3000,
  "tracks": [
    {"kind": "disk"},
    {"kind": "groove", "pitchRadiusMM": 26, "rollerRadiusMM": 4, "liftMM": 12,
     "delay": 60, "rise": 100, "dwell": 60, "fall": 120}
  ],
  "detailTrack": 2
}
```

Read `reports`, `withinLimits`, `motionKeys` and the optional one-based track’s `samples`. Repeat with `action: "preview"` for a native rebuild without changing the document. Use `"build"` to commit. To edit, call `"analyze"` at the new revision without tracks. If `generatedSet` is true, copy the returned tracks, set the second delay to 20 and send the complete array with `"update"`. Omitted fields inside track objects use defaults. Verify with `maccad_compound_motion` at 60°. [Run the full stdio exercise](../Scripts/verify-cam-designer.py).
