# Nautilus · steer a marine thruster

[MacCad](../README.md) · [Open Nautilus](../Examples/275%20Nautilus%20Azimuth%20Thruster.maccad) · [Gallery](../Examples/collections/transport.md#275-nautilus-azimuth-thruster) · [Connect MCP](mcp.md#connect-a-client)

![A 360° drive cycle with steering and synchronized blade pitch, captured in MacCad](assets/nautilus-motion.gif)

In MacCad 0.21.0, open a copy of **275 Nautilus Azimuth Thruster** from the Example Gallery. Start with the controls above the viewport. You can turn the propeller while the entire lower pod steers around its vertical shaft.

## Take the controls

1. Choose **Run Compound Motion**. Set **Speed** to **6 rpm**. The speed is the output animation speed. Negative values reverse the drive.
2. Move **Steer** from **0°** to **90°**. The upper head stays put. The lower housing, skeg and propeller turn as one. Pause and steer again to see how the bevel mesh rolls as the pod turns.
3. With the propeller facing you, compare **Pitch** at **0°**, **−24°** and **−45°**. Watch the five blade roots turn in unison. The pitch linkage moves the pushrod along the shaft. These settings illustrate ahead, near-neutral and reverse blade angles. Actual zero thrust depends on flow and speed.
4. Pause and drag **Drive** to inspect one position. **Reset** restores the starting controls. **Done** or **Escape** returns to the assembled model. Reopen with **Model → Compound Motion…**.

The controls apply rigid transforms to the original bodies. They leave dimensions and the saved assembly untouched. The moving study is kinematic. The cutaway housing, oil routing and linkage are illustrative. It does not calculate hydrodynamics, seal performance or safe operating loads.

## Follow the power

Recall **Spiral pair** in Photo Studio. The input pinion drives the vertical quill. Recall **Sun gear** to lift the upper deck and reveal four planet gears and a stationary ring. The carrier turns the second pinion. **Tailshaft** follows the lower crown through the bearings. Finish with **Cavitation** for a close view of the blades, **Trident** for a view down the shaft, or **Drydock** for the exploded layout. **Nautilus** restores the assembled view.

![The exposed planetary stage with four pinions and a lifted sun](../Examples/screenshots/275-planetary.png)

| Stage | Geometry | Input rpm | Output rpm |
| --- | --- | ---: | ---: |
| Upper spiral bevel | 24 to 32 teeth | 1,200 | 900 |
| Fixed ring | 20 sun, 20 planet, 60 ring | 900 | 225 |
| Lower spiral bevel | 20 to 36 teeth | 225 | 125 |

Speeds are magnitudes with the pod held still. Total reduction is 9.6 to 1. The animation uses authored ratios and pivots. If you change tooth counts, update the motion ratios and the independent engineering study too.

- [Build a second gear pair](advanced-gears.md) in a blank document and compare a worm drive with the bevel pair.
- [Analyze power and bearing preload](drive-engineering.md). Set a 100 N retained preload limit and rank the feasible shafts by mass. The lighter bearing loses contact in the starting study. Increase preload to 1,000 N to see it regain about 262 N.
- [Inspect the hub and plan cutter access](precision-inspection.md). Compare the same simulated measurement with and without a material condition. Then test how much of a swept blade the cutter reaches under a tilt limit.

## Repeat through MCP

Use the full catalog. Open a disposable copy with `maccad_open_document`. Use its `id` as `document` and pass the returned revision in the calls below. First recall **Nautilus** with `maccad_saved_view`. Then send this to `maccad_compound_motion`.

```json
{"document":"HANDLE","revision":1,"action":"show","angleDegrees":24,"steeringDegrees":26,"pitchDegrees":-45,"detail":true}
```

Inspect the returned transforms. Call `maccad_export_image` with `subject:"studio"`, an absolute PNG path and `resolution:"hd"` to capture the pose. Send `play` with `rpm:12`, then `pause` and `close` to restore the model before inspection.

Use `inspect` to retrieve the complete joint list. Each joint has a name, an axis, a pivot in mm, a three-value ratio, a linear flag and body IDs. A child refers to its parent by an earlier zero-based index. Joint axes and pivots use the original assembly coordinates. Each body can belong to one joint. Multiply the three ratios by the drive, steering and pitch angles respectively and add the results for the local angle in degrees or travel in mm. Parent transforms carry the child with them.

For example, a blade has ratios `[0,0,1]` and inherits the output rotation from its parent. The pushrod uses `[0,0,0.37]` and `linear:true`. To edit a study, pass the complete joint list to `save` with `preview:true`, then repeat with `preview:false` to apply it. Use the new revision for subsequent calls. Save the document to persist it. The `clear` action removes the rig and also supports preview.

The local verification script exercises all five new MCP tools on a temporary copy, checks expected results and exports native images when requested. From a built checkout run

```sh
MACCAD_BACKGROUND_TESTS=1 python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-nautilus.py --images .build/nautilus-check
```
