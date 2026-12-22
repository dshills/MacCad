# Scrivano · Draw with a turning shaft

[MacCad](../README.md) · [Watch the movie](../Examples/videos/324-scrivano.mp4) · [MCP recipe](mcp.md#invent-a-writing-machine) · [Design a linkage](inverse-design.md)

[![Scrivano at the end of a turn](../Examples/screenshots/324-scrivano.png)](../Examples/videos/324-scrivano.mp4)

## Make the butterfly

1. Choose **Help → Example Gallery**, search for **324 Scrivano** and open a copy. Recall **Signature** from Saved Views. Choose **Run Compound Motion** and turn the primary input slowly from 0° to 360°. The pen draws eight strokes. During each transfer it lifts clear of the sheet.
2. Close playback and recall **Cartridge**. Three shaped discs share the same shaft. Their edges set horizontal travel, vertical travel across the page and pen lift. Use **Nibs** to see the hinged fingers curl with the lift follower. **Layers** separates the drive from the slides.
3. Choose **Model → Writing Machine…**. With **Installed ink** on, scrub **Crank** to follow the nib. **Export ink…** writes a complete turn to an SVG, even if you stopped halfway.

![The measured path on the paper in Photo Studio](screenshots/324-signature.png)

## Change what the machine draws

Turn off **Installed ink**, select **Text**, type **CAD** and set **Longest side** to **40 mm**. Press Tab. Pick a design within the limits, then choose **Replace cartridge**. Replay the turn. The same desk, hand and pen now write three letters. **Edit → Undo** puts the butterfly back.

![Comparing the three lever and cam combinations](screenshots/cartridge.png)

Try two other instruments from the gallery.

- [322 Stella](../Examples/322%20Stella%20Constellation%20Plotter.maccad) connects stars with one line. To make a mountain range, choose **SVG** and paste `M0 16 L16 0 L32 16 L48 0 L64 16`.
- [323 Calligrafia](../Examples/323%20Calligrafia.maccad) writes **LUNA**. Replace this sample with a short name. Use A–Z, digits, spaces, periods, apostrophes, hyphens and exclamation marks. Letters are drawn as centerlines.

![Calligrafia writing LUNA](screenshots/323-signature.png)

## Start with a blank document

Choose **Model → Writing Machine…** and select **Draw**. Drag across the page and lift between strokes. Use **Undo stroke** to correct a line. You can also paste plain SVG paths with M, L, H, V, C, Q and Z, including lowercase relative commands. Convert shapes and lettering to paths first and flatten transforms. The importer reads path coordinates only. It ignores styles and inverts the SVG Y axis.

The design fits inside the requested span, with a maximum height of 54 mm. Use up to 36 strokes and 8,192 points. Increase **Samples** for short strokes and tight turns. More samples add more edges to each rebuilt cam. **Build machine** creates a 15-body study. The gallery models add the decorated cases and instrument details.

Choose **Compact base** before building to include a 176 × 214 mm desk with four Ø3.4 mm through holes for M3 mounting. Hole centers are 158 × 196 mm apart. A 220 mm square bed leaves 3 mm at each end. Without this option, the bed check covers only the individual cams. The larger decorative cases in the gallery exceed 220 mm. Use [Print Studio](print-studio.md) for orientation, full part checks and plate planning.

## Read the limits

Each candidate combines a cam radius and a lever gain. Among designs passing all limits, the smallest peak pressure angle comes first. A smaller disc can require a steeper ramp. Ideal input torque uses the specified resisting force on each output. **Bed width** includes 3 mm margins. If every choice fails, try a smaller drawing, fewer bends or a larger bed.

![The finger joints and quill](screenshots/324-nibs.png)

The machine intersects follower rays with the rebuilt polygon edges at each crank position. A point on the rising or falling ramp produces no ink while the nib is above the paper. The transferred motion assumes ideal knife-edge contact and lever ratios. The hand and desk are illustrative. Decorative parts can intersect. The model does not size physical linkages or establish clearance, friction, tolerances or service life. Use [Drive Playground](drive-playground.md) on disk and groove roller cams for a separate loaded study.

Keep the original sheet in place for Studio ink. A custom Studio decal takes precedence. To change a cam by hand, keep each vertex on its original radial line, keep the bore and maintain the closed chain of edges. Replacing the cartridge overwrites edits to the three profiles and their feelers.
