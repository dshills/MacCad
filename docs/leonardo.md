# Leonardo · Build a working ornithopter

[MacCad](../README.md) · [Open Leonardo](../Examples/276%20Leonardo%20Ornithopter.maccad) · [Assembly constraints](assembly-motion.md#close-a-four-bar-linkage) · [MCP](mcp.md#drive-leonardo-through-mcp)

![One complete four-second stroke recorded in Photo Studio](assets/leonardo-stroke.gif)

Leonardo is a tabletop mechanism inspired by Renaissance flying machines. Follow the treadles through a pair of 20-tooth miter gears to the countershaft. A 20-tooth pinion turns the 60-tooth flywheel gear. The crank behind the wheel lifts a crosshead along two rails. The pushrods rotate both shoulders, and the lower ties change the wrist angles as the wings move. At **45 rpm** the pedals turn **three times** per wingbeat. One flywheel revolution at **15 rpm** takes four seconds.

[Watch the 40-second film with sound](assets/leonardo-film.mp4). The flight sequence combines MacCad poses with a landscape. To see the underlying motion, choose **Help → Example Gallery**, search for **Leonardo** and open a copy. The study solves the mechanism without simulating lift.

## Compare it with the drawing

See [Leonardo’s Manuscript B, folio 74v](https://www.leonardodigitale.com/en/browse/manuscript-b-in-the-Institut-de-France/0074-v/) and the [Museo Leonardiano reconstruction](https://museoleonardiano.it/en/opera/flying-machine/). The historical design puts the pilot on a platform, driving the wings through pedals, ropes and pulleys. MacCad’s interpretation keeps the paired wings and exposed rigging. The museum reconstruction also turns the wings slightly edge-on as they rise. MacCad’s wings fold at the wrists and turn partway edge-on during the upstroke. The **25°** pitch change is a design choice for this model. The geared crank, sliding crosshead, compact undercarriage and fan tail are choices for this working model.

## Sit at the controls

[![Leather pilot cradle, foot controls and steering bar](../Examples/screenshots/276-pilot.png)](../Examples/screenshots/276-pilot.png)

1. Recall **Pilot** for the seat, straps and hand controls. Switch to **Pedals** and choose **Run Linkage**. Pause and scrub from **0°** to **120°**. The treadles trade places at **60°** and finish one turn at **120°**. The foot platforms stay level.
2. Choose **Done**. Recall **Miter gears** and run again. The transverse crank drives a longitudinal countershaft through the right-angle gear pair. The solved study prescribes the ratios, including the counter-rotation that keeps each platform level.
3. From **Planform**, compare **0°** and **180°**. The tiller turns **8°** and the rudder follows. A fixed distance between the tips of the two steering bars models one taut line. The opposite cable follows the same path length. In **Edit Study…**, set **Lift** on **#23** to **0°** to hold the rudder straight during preview.

The original-span interference check compared MacCad’s exported solid meshes at **721 solved poses** spaced **0.5°** apart on the flywheel. It found no crossings or containment between rigid groups or against the stationary frame. The check excludes fixed joints within a group, flexible elements and the pilot. It cannot certify clearance between samples or under manufacturing tolerances.

## Follow one revolution

1. In the example gallery, open **276 Leonardo Ornithopter**. For a guided copy choose **Leonardo · Spread the wings** in Guided Tours.
2. Recall **Stroke**, then choose **Run Linkage**. Pause and drag to **180°**. The crosshead drops **52 mm**. The return springs extend and the wings fold at the wrists. Continue to **360°** to check closure.
3. Open **Results**. The orange line plots input torque. Select a joint to see its reaction. At the original span the starboard tracer moves from **Z 198 mm** down to about **−137.55 mm**. At 15 rpm the largest absolute input torque across the saved samples is approximately **0.701 N·m**.
4. Choose **Done**, then **Edit Study…**. Compare the drive ratios and the assigned masses. Double the speed, choose **Preview** and compare kinetic energy at the same crank angle. Choose **Done** to discard the preview. See [how loads and reactions are calculated](linkage-studies.md).

[![Crosshead, guides, return springs and gear pair](../Examples/screenshots/276-clockwork.png)](../Examples/screenshots/276-clockwork.png)

## See the wings turn

Recall **Leonardo**. Choose **Run Linkage**, pause and open **Results**. Scrub between these two angles. The crosshead and shoulders are at the same height in both views. Watch the change in how much linen you can see on the outer wings.

| 90° · Downstroke | 270° · Upstroke |
| --- | --- |
| [![The outer panels hold their full face on the downstroke](../Examples/screenshots/276-drive.png)](../Examples/screenshots/276-drive.png) | [![The outer panels rotate toward edge-on above the two pitch bearings](../Examples/screenshots/276-return.png)](../Examples/screenshots/276-return.png) |

At **180°**, [two cam drives](linkage-studies.md#give-a-hinge-a-rise-return-and-dwell) begin turning the outer wings. They reach **−25°** and **+25°** at **270°** and settle at **0°** by **360°**. The hinge axes point outward, so opposite signs raise both leading edges. Three spars fan out from each rotating journal. The linen bridges the moving seam.

For a comparison choose **Done → Edit Study…**. Leave **Cam** checked and set **Lift** to **0°** on wing drives **#18** and **#19** only. Preview at **270°**. The tip now follows the downstroke path, about **66.9 mm** from its previous position. Choose **Done** to discard the change. The study prescribes the timing of the pitch hinges. It does not model a physical cam and follower.

## Stretch the wings

In **Model → Parameters…** change `wing_span` from **1360** to **1440 mm**. Preview and apply on a copy. Recall **Planform**. Each tip moves **40 mm** outward. The two 52-station master sketches drive **164 frame members** and the linen follows the same parameter. The total blank length increases from about **10,544 to 10,704 mm**. Inspect the members in **Model → Frame Designer…** and [export the cut list](skeleton-frames.md).

[![Leonardo from above showing tapered ribs and a fan tail](../Examples/screenshots/276-planform.png)](../Examples/screenshots/276-planform.png)

Return to the original span. Recall **Feathers**. In **Model → Flexible Components…**, change the camber of **Starboard linen 9.0** from **4 to 8 mm**. Compare the measured panel area and [try the combined span and camber edit](flexible-components.md). For the original lighting, recall **Leonardo**. The saved warm gallery lights bring out the **Workshop** swatches for Walnut, Oak, Aged Brass, Leather and Woven Linen.

The tracer and assigned loads are authored in millimeters. When changing the span, move the trace point to the new tip and revise the mass assumptions if needed. The study assumes ideal joints at constant speed. Cables and springs report their own geometric and elastic values separately. The flexible surfaces do not feed loads back into the rigid linkage or appear as manufactured solids. This example demonstrates kinematics. It does not predict aerodynamic lift or establish that the machine could fly.

## Design a linkage from its stroke

[![The top-ranked 65° rocker at 105° input](../Examples/screenshots/277-vinci.png)](../Examples/277%20Vinci%20Rocker.maccad)

Open [277 Vinci Rocker](../Examples/277%20Vinci%20Rocker.maccad) to inspect a completed design. To generate your own, start in an empty document and choose **Model → Synthesize Linkage…**. Try **65°** of rocker travel between the two limiting poses. Set the distance between fixed pivots to **150 mm**, the maximum crank length to **100 mm**, the minimum transmission angle to **28°**, the resisting torque to **4 N·m** and pin clearance to **2 mm**.

1. Select **Peak torque** and choose **Find designs**. Drag the crank slider to compare the candidates. Try **Link length** or **Transmission angle** to change the ranking.
2. For minimum peak torque, the first result has a **20.04 mm** crank, **143.43 mm** coupler and **37.5 mm** rocker. Choose **Build**. MacCad creates editable solids, hinge constraints and a saved motion study together.
3. Choose **Run Linkage**. The red crank turns continuously while the blue rocker swings. The saved study is unloaded. Add masses and forces in **Edit Study…** to explore a specific application.

The search considers planar four-bar crank-rockers. It varies rocker length and mid-angle, solves the two extreme positions and rejects candidates that cannot turn continuously or satisfy the transmission angle. Pin clearance is a conservative spacing screen using a diameter of one tenth the base length. Peak input torque uses virtual work at 2° intervals against the specified constant output resistance. Check the solid geometry, supports and actual loads before fabrication. The three ranked alternatives represent this search range, with no guarantee of a global optimum.
