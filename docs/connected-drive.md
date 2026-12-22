# Connected Drive · Follow the torque

[MacCad](../README.md) · [Assembly motion](assembly-motion.md) · [Drive Playground](drive-playground.md) · [MCP](mcp.md)

[![Torino’s enamel scale, reduction train and winding handle](../Examples/screenshots/330-torino.png)](../Examples/330%20Torino%20Reduction%20Bench.maccad)

**One full turn of the handle moves the needle five marks.** Open **Help → Example Gallery** and search for **330 Torino**. Recall **Ratios** in Saved Views to look straight down on the six gears. Each mark on the outer scale spans 6°.

## Measure the reduction

1. Choose **Model → Connected Drive…**. Check for **Spur mesh** above the shafts. Each card shows the shaft’s name, speed, torque, angle and ratio to the previous shaft.
2. Open **Setup**. Set **Input speed** to 120 rpm, **Resistance per output** to 3 Nm, **Shaft drag** to 0 and **Efficiency per stage** to 1. Enable **Override free play** and enter 0°. Choose **Apply and reset**.
3. Drag the slider all the way right to 360°. The needle points 30° clockwise from its start. The input and output powers match at about 3.14 W. This ideal run isolates the effect of gearing.
4. Choose **Done**, then **Model → Parameters…**. Increase `handle_diameter` from 14 to 16 mm and apply. The blue grip grows wider while the reduction stays at 12:1.
5. Reopen **Connected Drive** with the original study defaults. Try **Play**, **Slow** and **Reverse**. Slow motion reduces playback speed eightfold without changing the operating rpm. Drag the slider to pause and turn the crank directly.

| Shaft | Teeth driving this stage | Speed at 120 rpm input | Required torque in the ideal run |
| --- | --- | ---: | ---: |
| Crank | Input | 120 rpm | 0.25 Nm |
| Countershaft | 24 → 48 | −60 rpm | 0.50 Nm |
| Transfer | 20 → 40 | 30 rpm | 1.00 Nm |
| Dial | 18 → 54 | −10 rpm | 3.00 Nm |

![Torino’s pointer over the engraved scale](screenshots/330-escutcheon.png)

![Connected Drive at a 220° crank position](screenshots/connected.png)

## Find the lost motion

Restore defaults by choosing **Done** and opening a new study. Leave **Override free play** off. Each tooth is thinned by 0.14 mm at the pitch circle. A pair has 0.28 mm of tangential clearance there. MacCad converts this to angular play at the driven wheel. The teeth start centered in their gaps.

Turn the crank to 360° and back off slightly. The pointer holds while the teeth take up the clearance on the opposite flanks. The last shaft begins moving again after approximately 5.84° of input reversal. **Rewind** centers the teeth again without changing the setup.

Lower **Input limit** to 0.1 Nm, apply and turn the handle again. Torino travels about 2.92° before the last stage engages and the crank stops. Look at the indicated shaft to identify the overloaded limit. Expand **Setup** and select a shaft to change its resistance, drag, efficiency, backlash or torque limit. Uncheck a local override to inherit the shared value.

## Connect another assembly

Use a saved Compound Motion rig. The first continuously rotating joint with a drive ratio supplies the input. With at least two supported external spur gears, MacCad follows nominal meshes out from that shaft. The gear check requires parallel bore-centered pivots, overlapping face widths, pitch spacing, compatible teeth, centered phase and matching joint rates. Each driven shaft needs one upstream mesh. Branches share the same input torque budget. Closed gear loops and multiple load paths are unsupported.

**Declared ratios** uses the order of continuous rotary joints and their relative drive ratios. It is automatic for rose engines and rigs with fewer than two supported spur gears. Free play defaults to 0.5° per driven shaft. On Fiorentina the spindle and rosette stay registered, so adjust free play at the spindle. The carriage and hinged rocker both follow the reached spindle angle.

Torque travels upstream. Each stage adds its shaft drag and any resisting load to the downstream demand reflected through its absolute speed ratio and efficiency. The common resistance applies at every terminal shaft. Input and output power are calculated from torque and angular speed. At a torque stop the shaft cards show attempted torque with zero speed. The engaged estimate includes all branches even when the moving handle is still taking up free play.

This is a constant-speed, quasi-static model with fixed drag and resistance. It omits acceleration, elastic deformation, impact, heating, tooth stress and reverse power flow. Use **Check assembly** to inspect solid interference separately. Setup changes are temporary.

## Run the study through MCP

Use the `motion` tool group and call `maccad_connected_drive` with the current handle and revision. On Torino, try the stock gear clearances.

```json
{
  "document":"ID", "revision":1, "action":"show",
  "handleDegrees":[360,357,353,351], "detail":true
}
```

Check `frames` to see the dial stay at about −29.757° for the first two frames, then reverse. `pose.shafts` describes the final position. `shafts[].parent` is a zero-based upstream row. `overrides[].joint` is a zero-based Compound Motion joint number. `loadNM`, `dragNM`, `efficiency`, `backlashDegrees` and `torqueLimitNM` can be set separately on a driven shaft.

```json
{
  "document":"ID", "revision":1, "action":"analyze",
  "handleDegrees":[120], "overrides":[{"joint":2,"torqueLimitNM":0.01}]
}
```

The fresh analysis should report **Transfer** in `pose.stop` without changing the displayed pose. Use `advance` with more absolute handle positions to continue a displayed study. Send `{"document":"ID","revision":1,"action":"play","reverse":true,"slow":true}` for live reverse playback, then `pause` to freeze it. These commands also work headlessly. Use `inspect` with `detail:true` to inspect world transforms. `close` restores the assembly. The [Torino verification script](../Scripts/verify-torino.py) exercises all three meshes, overloads and the grip edit on a disposable copy.
