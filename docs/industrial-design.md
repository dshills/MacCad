# Shape a case and engrave a dial

[MacCad](../README.md) · [Sestante Tuning Dial](../Examples/297%20Sestante%20Tuning%20Dial.maccad) · [Sculpt](sculpt.md) · [MCP](mcp.md)

![Sestante in Photo Studio with a cobalt cover and graduated control](../Examples/screenshots/297-sestante.png)

Open a copy of **297 Sestante Tuning Dial**. Recall **Scale** to see the highlights on the raised brass diamonds and the cuts across the silver drum. Recall **Pocket** to look under the instrument.

## Change the scale

1. Select the last **Wrap** in History. Choose **Model → Wrap on Cylinder or Cone…**.
2. Under **Detail**, change **Major every** from **5** to **10**. Leave the length at **4 mm** and the minor fraction at **0.52**.
3. Choose **Preview** and **Apply**. The same sixty tick positions now give six long marks instead of twelve. Each short mark is 2.08 mm. The grip below stays the same.

For a new instrument, select an uninterrupted outside cylinder or cone and choose the same command. Pick **Detail → Graduated scale** and **Set up pattern**. Adjust **Copies** for the total number of ticks. Tick one starts the sequence in each row. Omitting a mark leaves the other graduations in place. Change **Rotation** by 180° to put the common baseline along the opposite rim.

Try **Diamond knurl** instead. **Set up pattern** starts a new staggered arrangement of raised diamonds. The Sestante grip has 30 per row, two rows, a 1.85 mm row step and 2.8 × 2.8 mm diamonds. The depth is 0.26 mm. Width follows the circumference at the row's anchor. Make room between adjacent outlines before committing. The material change is real and affects volume. **Flute**, **Chevron** and **Star** use the same pattern controls. Use **Text** for [raised or recessed lettering](solid-modeling.md#wrap-on-a-cylinder).

## Sculpt around a mechanism

1. On a fresh design with a few solids, choose **Model → Sculpt… → Fit a cover**. Check the bodies to enclose. The Sestante recipe uses the first three inserts.
2. Enter a **0.75 mm** gap and **3.5 mm** stock. Click **Fit**. The mint outline marks a rectangular pocket around the current combined bounds, padded by the gap. It opens through the bottom along negative Z. Fitting again replaces the current draft.
3. Choose **Face**, then **Push or pull along normal**. Select a gold handle on the roof. Enter **1.2 mm**, set **Falloff** to **6 mm** and click **Move**. Positive moves follow the oriented normal. Negative moves push inward. Drag up or down for a quick adjustment.
4. Hide **Control cage** and rotate the shape. **Zebra** shows reflection direction on the refined polygons. **Bend** colors each face by the largest turn to an adjoining face divided by the distance between their centers. Amber marks the highest value on this shape. Use these as visual checks. They cannot certify surface continuity.
5. Choose **Form → Check solid** to see the actual cut. The pocket stays fixed through outside edits, including [bend, twist and taper](sculpt.md). A deformation that cuts into the protected volume fails. Check the side walls and the opening in Section before manufacturing.

The cover captures a snapshot in model coordinates. Moving or resizing the underlying mechanism later does not resize its pocket. Stock is a starting allowance. Rounding and cage edits can reduce the final thickness. For smooth panel transitions use [curvature matching and zebra inspection](solid-modeling.md#sculpt-a-panel-from-boundary-curves).

## Catch the light along an edge

Start a **Symmetric Chamfer** on a box with no edges selected. Use **Break Sharp Edges → All sharp edges** for a 0.1 mm edge break. **Straight edges** or **Round edges** narrow the selection. Seams and tangent edges are excluded. Inspect the list and preview before applying. The feature remembers the selected references. New edges added upstream later are left alone.

For a [variable-radius fillet](solid-modeling.md#fillet-with-two-endpoint-radii), drag a dot vertically on the profile to adjust the radius. Drag an interior dot horizontally to move its station between its neighbors. The graph connects the input values. Inspect the actual blend in the model preview.

## Drive these changes from MCP

Use the active document and current revision with each tool. Start with a [disposable copy](mcp.md). Send the following fields to **maccad_wrap** with the last Wrap feature ID. Remove `preview` to commit.

```json
{
  "featureID": "<wrap-id>",
  "detail": {"kind":"scale","width":0.35,"length":4,"majorEvery":10,"minorRatio":0.52},
  "preview": true
}
```

For new stock supply a cylindrical or conical face as `support`. Detail kinds are `scale`, `diamond`, `flute`, `chevron` and `lozenge` (Star). Only scales use `majorEvery` and `minorRatio`.

Use **maccad_sculpt** to fit a new cover. Replace the example IDs with distinct active body IDs.

```json
{
  "fit": {"bodies":["<drive-id>","<wing-id>","<filter-id>"],"gapMM":0.75,"stockMM":3.5},
  "inspectBends": true,
  "preview": true
}
```

On an existing Sculpt, read `controls.faces` with `featureID`. Send one face's zero-based vertex indices in `move.vertices` with `normalMM: 1.2` and `radius: 6`. Provide either `normalMM` or `deltaMM`. The optional `bendRadiansPerMM` array follows refined face order. To inspect a different viewpoint use [Live Preview](mcp.md#live-preview).

Use **maccad_chamfer** with `target`, `distance: 0.1` and `automaticEdges` set to `allSharp`, `straight` or `circular`. Leave out explicit edges. Use **maccad_fillet** with `edges`, `radius`, `endRadius` and `stations` containing increasing `percent` values and the corresponding `radius`. Both return modeling plans to inspect before applying.

[Recreate and check Sestante](../Scripts/verify-sestante.py) with the native MCP host.
