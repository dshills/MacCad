# Inverse design · Trace a curve to a beat

[MacCad](../README.md) · [Motion Designer basics](motion-designer.md) · [MCP](mcp.md#design-and-time-a-mechanism)

Galileo draws a looping figure on a midnight-blue dial. Fibonacci follows a golden spiral out and back. Each arm turns relative to its neighbor. The gold marks on both dials show positions reached by the simulated pen.

## 319 · Galileo Harmonograph

[![Four linked rotors and a looping trail of gold dots on Galileo](../Examples/screenshots/319-galileo.png)](../Examples/319%20Galileo%20Harmonograph.maccad)

1. Open **Help → Example Gallery**, search for **319** and choose **Run Linkage**. Watch the red tracer cross the curve. One cycle takes five seconds.
2. Choose **Done**, open **Model → Linkage Study…** and set **rpm** to **24**. Choose **Preview**. The same path takes 2.5 seconds.
3. To see where those arm lengths came from, create an empty document. Open **Model → Motion Designer…**, choose **Presets → Galileo harmonograph** and select **Find mechanisms**. The four rotors reproduce the sampled target to within 0.001 mm.
4. Enable **Four-bar** and **Six-bar**, search again and enable **Compare**. The selected trace is mint, the target is amber and the alternative traces match the dots on the candidate buttons. Choose **Peak error** to jump to the nearest frame.
5. Select **Harmonic** and keep **Mark trace on dial** enabled. **Build mechanism** creates the arm chain, editable pins, dial and sampled marks. The example adds an engraved title and a custom finish.

![Motion Designer comparing four mechanisms for Galileo with target and simulated path](screenshots/galileo-designer.png)

## 320 · Fibonacci Spiral

[![The spiral instrument with gold marks on a dark green face](../Examples/screenshots/320-fibonacci.png)](../Examples/320%20Fibonacci%20Spiral.maccad)

Open **320**. Choose **Model → Linkage Study…**, change **Sweep** from **360°** to **−360°** and preview it. The arms start by turning the other way. The tracer still follows the spiral.

The target grows by the golden ratio each quarter turn. Its timing slows near the two ends so the tracer can change direction smoothly. Try **Presets → Fibonacci spiral** in a blank document. With eight rotors and 144 samples the measured peak miss is about **0.73 mm**. Limit the chain to six rotors and search again. The peak grows to about **5.29 mm**.

## Control arrival times

Choose **Draw** and drag a loop. Enable **Match crank angles**. Click any target point after the first or use the point stepper. Edit **Arrive at**, press Tab and search again. The first point stays at 0°. Angles must increase and remain below 360°. MacCad interpolates linearly between points and returns to the first point at 360°.

Without explicit timing, the three conventional families compare paths by distance. A harmonic chain uses evenly spaced travel along that same target. With timing enabled, all four families compare the tip and the target at matching input angles. Peak error checks the specified arrivals as well as the regular frames. The plot and RMS use regular frames. A short dwell can fall between plot samples.

## Choose a design to build

- **Min pin** rejects designs with smaller journals. Raise it on Fibonacci to see which short arms disappear.
- **Rank by → Fabrication** favors a smaller normalized RMS error, shorter centerline stock, fewer moving links and larger pins. The build penalty is a relative comparison. It excludes plate widths, dial stock, fasteners, motor size and production cost.
- **Harmonic** fits up to eight rotating vectors at signed frequencies of one to four turns per input cycle. Each hinge turns by the difference between its own frequency and its parent's. Ratios in the study refer to these relative turns. Independently driven hinges have no passive transmission angle.
- The example studies assume ideal synchronized drives. They omit a physical motor or gear train for each hinge. The marks are static features sampled at build time. Changing a ratio later changes the motion and leaves the original marks for comparison. Check the complete assembly for collisions and loads before physical construction.

## Reproduce a timed stroke over MCP

Use the `motion` group. Pick one of the built-in targets with `preset` (`leaf`, `stroke`, `ellipse`, `galileo` or `fibonacci`). Alternatively supply an explicit `path`. On an empty document send `maccad_motion_designer` the following request, substituting the current document and revision.

```json
{
  "document": "ID", "revision": 0,
  "path": [[0,0],[36,0],[36,0]],
  "phasesDegrees": [0,90,180],
  "families": ["crankSlider","fourBar","sixBar","harmonic"],
  "objective": "fabrication", "minPinMM": 0.5,
  "harmonicArms": 4, "markTrace": true, "samples": 72, "detailRank": 1
}
```

The repeated position requests a dwell from 90° to 180°. On this stroke, Fabrication ranks the harmonic chain first. The slider-crank has a smaller peak miss, about 5.40 mm versus 7.90 mm. Check the achieved path against the target. Inspect `hingeRatios`, `pinDiameterMM`, `stockLengthMM`, `fabricationPenalty` and `maxErrorMM`. Repeat with `buildRank`, a suitable `maxErrorMM` and `preview: true` before building. Verify the saved result with `maccad_linkage`.

The [MCP example generator](../Scripts/verify-inverse-design.py) builds both instruments, engraves the faces and compares the 145 solved poses against the fitted trace on disposable copies.
