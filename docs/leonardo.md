# Leonardo · Build a working ornithopter

[MacCad](../README.md) · [Open Leonardo](../Examples/276%20Leonardo%20Ornithopter.maccad) · [Assembly constraints](assembly-motion.md#close-a-four-bar-linkage) · [MCP](mcp.md#drive-leonardo-through-mcp)

![One complete four-second stroke recorded in Photo Studio](assets/leonardo-stroke.gif)

Leonardo is a tabletop mechanism inspired by Renaissance flying machines. Start with the exposed crank. It lifts a crosshead along two rails. The pushrods rotate both shoulders, and the lower ties change the wrist angles as the wings move. A **60-tooth wheel** and **20-tooth pinion** turn in opposite directions. The two hinge drives use ratios **1** and **−3**. One revolution at **15 rpm** takes four seconds.

## Compare it with the drawing

See [Leonardo’s Manuscript B, folio 74v](https://www.leonardodigitale.com/en/browse/manuscript-b-in-the-Institut-de-France/0074-v/) and the [Museo Leonardiano reconstruction](https://museoleonardiano.it/en/opera/flying-machine/). The historical design puts the pilot on a platform, driving the wings through pedals, ropes and pulleys. MacCad’s interpretation keeps the paired wings and exposed rigging. The museum reconstruction also turns the wings slightly edge-on as they rise. The MacCad wings fold at the wrists and keep a fixed pitch. The geared crank, sliding crosshead, compact undercarriage and fan tail are choices for this working model.

## Follow one revolution

1. In the example gallery, open **276 Leonardo Ornithopter**. For a guided copy choose **Leonardo · Spread the wings** in Guided Tours.
2. Recall **Stroke**, then choose **Run Linkage**. Pause and drag to **180°**. The crosshead drops **52 mm**. The return springs extend and the wings fold at the wrists. Continue to **360°** to check closure.
3. Open **Results**. The orange line plots input torque. Select a joint to see its reaction. At the original span the starboard tracer moves from **Z 198 mm** down to about **−137.55 mm**. At 15 rpm the largest absolute input torque across the saved samples is approximately **0.584 N·m**.
4. Choose **Done**, then **Edit Study…**. Compare the drive ratios and the assigned masses. Double the speed, choose **Preview** and compare kinetic energy at the same crank angle. Choose **Done** to discard the preview. See [how loads and reactions are calculated](linkage-studies.md).

[![Crosshead, guides, return springs and gear pair](../Examples/screenshots/276-clockwork.png)](../Examples/screenshots/276-clockwork.png)

## Stretch the wings

In **Model → Parameters…** change `wing_span` from **1360** to **1440 mm**. Preview and apply on a copy. Recall **Planform**. Each tip moves **40 mm** outward. The two 51-station master sketches drive **164 frame members** and the linen follows the same parameter. The total blank length increases from about **10,320 to 10,542 mm**. Inspect the members in **Model → Frame Designer…** and [export the cut list](skeleton-frames.md).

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
