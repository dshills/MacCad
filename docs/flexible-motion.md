# Flexible Motion · Follow the belt

[MacCad](../README.md) · [Example Gallery](../Examples/README.md) · [Assembly motion](assembly-motion.md) · [MCP](mcp.md)

[![Ruggiero’s belt drive with an adjustable spring return](../Examples/screenshots/333-ruggiero.png)](../Examples/333%20Ruggiero%20Belt%20Drive.maccad)

## Keep the belt length constant

1. In **Help → Example Gallery** open **333 Ruggiero Belt Drive**. Recall **Plan** in Saved Views. The crank drives the left drum. The right drum rides on a horizontal slide. The small drum above them is the idler, held by a folded spring.
2. Open **Model → Flexible Motion…**. Scrub the preview from 0° to 90°. The slide moves 6 mm to the right. The idler drops from 62 mm to **52.54 mm** above the axle line. The belt stays **460.63 mm** long. At −90° the idler rises to **69.97 mm**.
3. Set **Stroke amplitude** to **3 mm**. Choose **Check solids**, then **Update**. Recall **Tensioner** and scrub **Model → Compound Motion…** to 90°. The idler center is now **57.50 mm** above the axle line, with **17.12 N** of estimated tension. Choose **Done** to see the home position. Undo once to restore the 6 mm stroke.
4. Try **Rate** of 1.6 N/mm in Flexible Motion. At 0° the tension estimate doubles from 13.04 to 26.08 N. Geometry stays fixed because the moving axle and belt length determine the idler position.

![Ruggiero’s idler, folded spring and graduated slide](screenshots/333-tensioner.png)

Use **Flexible Motion** for editing and checking the design. Use **Compound Motion** for playback in the viewport or Photo Studio. Export **Compound motion** for a movie. The saved solids and ordinary model exports show the home position. The extra case and trim in Ruggiero fit its original shaft locations and radii. Start a new document to explore a different layout.

## Make a mechanism

![Flexible Motion editor showing the solved idler and belt length](screenshots/333-flex.png)

In a new blank part choose **Model → Flexible Motion…**. Pick a mechanism, set dimensions, scrub the preview, check the solids and choose **Build**. The editor reopens with the installed settings. **Update** regenerates the original profiles and keeps body IDs. Preserve a copy of any manual edits to those profiles.

| Mechanism | Try this | Expected result |
| --- | --- | --- |
| Belt | Increase stroke amplitude until the idler runs out of travel | A warning prevents a build that cannot keep the belt taut. |
| Chain | Use 20 teeth, 16 links in each span and 8 mm pitch | 52 links carry 416 mm of chain. Set pitch to 9 mm and update for 468 mm. Start a fresh design for a different link count. |
| Spring | Set 10 mm amplitude and 0.8 N/mm | At 90° the spring measures 60 mm. With a 30 mm free length it pulls with 24 N. |
| Tine | Set 85 mm length and 6 mm amplitude | At 90° the tip moves 6 mm transverse to the root. As the blade bends, its end retreats along the length axis. |

### Reading the results

The belt solver joins three pitch circles with their common external tangents. For each input angle it finds the idler height that restores the home path length. The spring extends toward its fixed upper anchor. The displayed tension balances the spring against the two free spans, assuming equal tension, no slip and no inertia. Use [Connected Drive](connected-drive.md) separately to study shaft loads on a conventional drive.

The chain uses the chord between successive pins on equal pitch circles. The two sprockets have illustrative tooth profiles and the plates alternate between two levels. Pins change tangent runs as each wheel passes half a tooth. The spring opens fixed-length folds. The tine uses a constant-length segmented approximation to the shape of an end-loaded cantilever. Its displacement is prescribed. These studies do not predict buckling, stress, vibration or impact. Small gaps and clearances in display segments are separate from the analytical centerline.

## Drive it through MCP

Use the `motion` tool group. Send `maccad_flexible_motion` the current handle and revision. For the gallery exercise on a disposable copy of Ruggiero, start with the following request.

```json
{
  "document": "ID", "revision": 1, "action": "preview",
  "travelMM": 3, "degrees": 90, "detail": true
}
```

- `inspect` reads the installed design. `analyze` solves without building. Supply `degrees` in either direction. `detail` adds ordered `pose.stations` with XY centers in mm and orientations in radians. The corresponding `bodyIDs` identify the generated solids when available.
- `preview` checks the native solid build without changing the document. For a new part use `build`. For a saved mechanism repeat the preview with `update`. Omitted dimensions come from the installed design. Use the returned revision for the next edit.
- `degrees` selects a measurement angle. To move the assembled bodies, use `maccad_compound_motion` with `action` of `show` and `angleDegrees` of 90. Use `play` to turn continuously, then `close` to restore home.
- For a fresh belt use `kind` of `belt`. The fields `driverMM`, `drivenMM` and `idlerMM` are **radii**. Set the axle separation with `spacingMM`, idler height with `liftMM` and the slide amplitude with `travelMM`. For `chain` use `teeth`, `spanLinks` and `pitchMM`. For `spring` use `springRate` in N/mm and `travelMM`. For `tine` use `lengthMM` and `travelMM`.

[Run the four mechanism checks on temporary copies](../Scripts/verify-ruggiero.py). Each check includes a stationary interference test. The motion checks compare joint transforms with the solver at selected angles. They do not certify collision-free motion between samples.
