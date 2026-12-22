# Motion Designer · Draw the path first

[MacCad](../README.md) · [Open Foglia](../Examples/318%20Foglia%20Tracing%20Linkage.maccad) · [Cam Designer](cam-designer.md) · [Motion Sequence](#read-a-motion-sequence) · [MCP](mcp.md#design-and-time-a-mechanism)

Draw the path of a pen, a wingtip or a paw. See how closely a crank can reproduce it. **Foglia** traces a leaf with a six-bar mechanism.

![Motion Designer comparing the requested and achieved traces](screenshots/motion-designer.png)

## From drawing to mechanism

1. Start a **new, empty document**. Open **Model → Motion Designer…** or search for it with Command-K. The first search uses **Leaf** on XY.
2. Select different candidates. Follow the **amber** target and **mint** trace. Scrub one turn, then choose **Peak error** to see the largest miss. Select **Transmission** to find positions where the links approach a poor working angle.
3. Set **Max error** to 1.5 mm. With the default leaf at 72 samples, the six-bar fits within about 1.20 mm peak error. The four-bar misses by about 1.79 mm. The error limit blocks an out-of-tolerance build while leaving the comparison visible.
4. For a different design, choose **Presets → Straight stroke** and **Find mechanisms**. Compare the slider-crank. Or choose **Draw**, set the plane and width, drag a loop, release to close it and search again.
5. Choose a candidate and **Build mechanism**. The new parts, connections and study arrive together. Choose **Run Linkage** to replay the assembly. Undo removes the build in one step.

## Run Foglia twice as fast

[![The six bars and long tracing arm of Foglia](../Examples/screenshots/318-foglia.png)](../Examples/318%20Foglia%20Tracing%20Linkage.maccad)

Open **Help → Example Gallery → 318**. Run the linkage at 12 rpm. One cycle takes five seconds. Choose **Done**, open **Model → Linkage Study…**, change **rpm** to **24** and choose **Preview**. The same leaf takes 2.5 seconds. **Save and run** keeps the new study. For a manufacturing review, close playback, open [Print Studio](print-studio.md) and check individual parts before export.

## Fit a timed path or a drawing instrument

[Choose Galileo or Fibonacci](inverse-design.md) for a chain of synchronized rotors. Use **Match crank angles** to control when a point is reached, or try **Fabrication** to compare stock length and pin sizes alongside path error.

## Know what the search measures

- Two points define an out-and-back stroke. Longer paths close on themselves. By default the conventional linkage search compares shapes by distance along each path. Drawing slowly at the tip of a leaf does not add a dwell.
- **Closest path** favors the fit. Try **Compact**, **Fewer links** or **Transmission angle** for a different priority. Loosen the span limit or reduce the minimum angle if there are no candidates.
- **RMS** summarizes deviations across the sampled path. **Peak** is the largest sampled deviation. **Span** covers the sampled link centerlines. Allow extra room for the link widths, pin heads and supports.
- **Leverage** uses the ideal speed ratio at the trace point. It is undefined when the point stops. Increase the sample count to investigate tight corners. A finite search can miss a feasible design. Check collisions, loads and fits separately.

## Read a motion sequence

Use [Fantasia](fantasia.md) for an existing compound rig or [Doppio](cam-designer.md) for a generated cam. Open **Model → Motion Sequence…**. Drag anywhere on a row to select it and move the playhead. The chart covers one turn of the primary input.

![Timing lanes, playhead and sampled point speed in Motion Sequence](screenshots/motion-sequence.png)

- Choose a body on the selected row. **Point** lets you enter its tracked point in the original world coordinates, in millimetres. **Use center** restores the middle of the body’s bounding box.
- **Sweep** draws a box around the sampled positions of the body box. The point trace includes motion inherited from parent joints. The **Speed** and **Accel.** plots estimate rates from adjacent positions. Fast changes can fall between samples. Use a separate interference check for clearance.
- **Start**, **Rise**, **Hold** and **Return** divide the 360° input cycle. The remaining angle holds the starting position. Enter signed lift in mm or swing in degrees. **Replace drive** changes an eligible existing drive into a single smooth pulse. **Stage timing** edits a pulse.
- Stage several rows before choosing **Save sequence**. On a recognized Cam Designer set, saving a follower also recuts its profile and rechecks the limits. Keep the shaft continuous. Special-purpose machine, calendar and indexed drives have additional editing restrictions.
