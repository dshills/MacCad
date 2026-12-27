# Fabrica · A family of precision lathes

![Fabrica with its gearbox window, three-jaw chuck and digital readout](../Examples/screenshots/384-fabrica.png)

The chuck face is the one place on this machine that never moves when you change the bed length. Follow the shaft to the right and watch how the same number positions the tool, the coolant nozzle, the tailstock and even the drawers below the bed.

Open **Help → Example Gallery**, search for **384 Fabrica** and open a copy. You can also start with the [editable model](../Examples/384%20Fabrica.maccad) or the [Python source](../Examples/scripts/384-fabrica.py).

## Give the shaft another 190 mm

1. Recall **Operator** in Saved Views. Locate the bronze collar near the tailstock and the tool on the carriage.
2. Open **Model → Script Studio…** and choose **Preview**. Leave **Size** at **Toolroom**. Change **Between centers (mm)** from **710** to **900** and press Return. If **Live** is off, choose **Preview** again.
3. Choose **Split** and drag the divider. The collar and tailstock move 190 mm to the right. The carriage follows by 58.9 mm. The headstock stays put.
4. Try **Pacific** under **Finish** for cobalt panels and cyan trim. Preview the change and choose **Apply**. Save under a new name to keep both machines.
5. Recall **Fabrica** for the complete machine, **Fine feed** for the cutting end, **Controls** for the instruments or **Service** for the exploded layout.

![The 900 mm Toolroom variant in Pacific blue, exported from MacCad through headless MCP](screenshots/fabrica-pacific.png)

## Change the rule behind the tool

In the [script](../Examples/scripts/384-fabrica.py), find the line that places the carriage.

```python
car = 36 + L*0.31
```

With the 900 mm Toolroom bed, the carriage sits 315 mm from the chuck face. Replace `0.31` with `0.40` and preview. The new position is 396 mm. Look for the same 81 mm shift in the saddle, the shaft shoulders, the upper display and the blue coolant hose. The bed length stays 900 mm. Return to the original rule before exploring other variants.

## Explore the controls

All lengths in Parameters use Toolroom millimeters. **Watchmaker** scales the whole design by 0.52 and **Industrial** by 1.6. With a nominal 710 mm bed, the three actual spans are 369.2, 710 and 1,136 mm. Check **Log** for the resulting span, swing and bore.

| Change | Where to look |
| --- | --- |
| Swing over bed | The ways move vertically relative to the shaft. |
| Spindle bore and chuck diameter | The spindle passage, scroll housing and stepped jaws resize. |
| Ways | Compare the full front way with the narrow rail and two wear strips. |
| Gearbox | Look through the lower inspection window. Direct shows one wheel, Back gear shows three and Compound shows four. |
| Motor envelope | The stator and rear fan housing resize. The upper instrument shows a different bar count. |
| Toolpost | Switch between a quick-change wedge and a four-sided turret. |
| Enclosure | Open removes the rear shield. Splash back adds a fixed panel. Canopy adds the visor, coolant hose and digital display. |

## Follow one turn

On the default Toolroom model, recall **Fine feed** and open **Model → Compound Motion…**. Advance the drive by 360°. The spindle turns once, the screw turns halfway and the saddle advances 2.5 mm. Close motion, change **Leadscrew pitch (mm)** from 5 to 4 in Script Studio, preview and apply. The same turn now feeds 2 mm. The pitch rings show the spacing on the screw. A linear joint drives the saddle.

For an agent, use [Script Studio over MCP](script-studio.md) to preview the longer blue machine with `centers` set to `900` and `finish` set to `2`. After applying the reviewed preview, call `maccad_check_assembly` at the updated revision. Look for a complete check and zero overlaps at rest. Use `maccad_compound_motion` with `action` set to `show`, `angleDegrees` set to `360` and `detail` enabled to inspect the saddle translation. Close motion before further edits.

Fabrica demonstrates design relationships and motion. The gearbox and readouts illustrate the selected options. The feed ratio stays at one half in every gearbox setting. The shaft is pre-shaped and playback leaves its geometry intact. Check clearance again after changing the source. A clear resting pose covers only that pose.
