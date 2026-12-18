# Rig a moving assembly

[MacCad](../README.md) · [Examples](../Examples/README.md) · [Drive a linkage](linkage-studies.md) · [Skeletons and frames](skeleton-frames.md) · [MCP](mcp.md)

Make a line go slack as the crank turns, run a belt around an idler, or stretch a linen panel between two moving ribs. **Model → Flexible Components…** shows the shape and measurements at the saved pose. The preview in the sheet updates while you edit. Choose **Apply** to update the assembly, then play the drive to see all the supports move.

## Change Leonardo’s wing

1. Open a copy of [Leonardo](../Examples/276%20Leonardo%20Ornithopter.maccad). Recall **Feathers** for a close view of the starboard wing.
2. Choose **Model → Flexible Components…**, select **Starboard linen 9.0** and note its panel area of **3,672 mm²**. Change **Camber** from **4** to **8 mm**. The center rises another 4 mm along the panel normal. The area increases to **3,841 mm²** while the perimeter stays on its four supports.
3. Expand **Driven coordinates** at one corner. The X formula uses `wing_span`. Choose **Apply**, then use **Model → Parameters…** to change `wing_span` from **1360** to **1400 mm**. The cloth and spars move together. The panel now covers **3,941 mm²**.
4. Run the saved linkage and watch the inner and outer sections articulate. Pause at the top of the stroke. In Studio the translucent fabric lets you follow the rib positions underneath.

[![The starboard wing at 1400 mm span with extra camber in the ninth bay](screenshots/leonardo-linen.png)](screenshots/leonardo-linen.png)

## Attach supports

Choose **Add Component**, then name it. Use **Ground** to fix a point in space or choose a body to make the support follow its assembly placement. Enter XYZ in mm in the original assembly coordinates, before joints or playback. The target button copies the center of the body's bounding box. This is a starting point you can edit.

Expand **Drive from parameters** to replace any coordinate with a length expression, such as `span / 2`. A body attachment follows rigid motion. Use a formula as well when changing the body's dimensions should move the attachment. Clear an expression to keep the last accepted coordinate as a number.

| Component | What to enter | What to check |
| --- | --- | --- |
| Cable | Two endpoints. **Add idler** inserts a support before the last point. Set **P** to zero for a guide or use a signed pulley radius. | Taut route length includes tangent spans and contact arcs. Excess line bows downward between supports. |
| Belt | Two or more pulleys in routing order. Set width and half thickness. The loop closes automatically. | Pitch radius must exceed half thickness. Give a backside idler a negative radius. Slack bows out along free spans. |
| Spring | Two points on the spring axis, coil radius measured to the wire center, wire radius and 1–60 turns. | End spacing must accommodate the stacked wire. Compression gives a negative extension and force. |
| Membrane | Four corners in perimeter order. Enter the signed camber at the center. | The cloth follows the corners. Reverse camber to bow the opposite way. Divide a wing into panels at the ribs. |

Use up to 16 supports per route and 128 components per assembly. For pulley routes, keep centers in a common plane perpendicular to **Pulley axis**. Use the pitch radius of the cable or belt centerline. Keep adjacent circles apart. Changing the axis direction reverses which side the route follows. Check other bodies and nonadjacent spans for crossings separately.

### Read a load

Turn on **Elastic load**, enter the free length in mm and a linear rate in N/mm. A 100 mm cable stretched to 105 mm at 2 N/mm carries 10 N and stores 0.025 J. At 95 mm it has 5 mm of slack and carries zero load. The same spring at 95 mm reports −10 N. The sign describes tension or compression.

The cable and belt solver distributes slack among straight spans in proportion to their lengths, using a parabolic approximation. The panel uses a bilinear grid with a smooth camber term and reports triangulated area. These are geometric previews with linear elastic estimates. They do not model friction, material failure, cloth stress, aerodynamic forces or contact. Loads are reported separately from the rigid linkage solver.

The flexible surfaces appear in Model, Studio, full viewport PNGs and movie frames. They add no solid mass, STEP or STL geometry, drawing bodies or interference volumes. Hiding a support hides its connected surfaces. If a moving pose makes a route impossible, that surface disappears for the pose. Inspect the saved geometry in **Flexible Components…** or read the live diagnostic through MCP.

## Automate with MCP

Call `maccad_flexible_components` with the current `document` and `revision`. Read `components` before editing. To add or change a surface, send the full revised list with `preview: true`. Inspect `reports`, then omit `preview` to commit and read the returned revision. Sending `components: []` clears the list.

This example uses a disposable document with a length parameter called `span` set to **200 mm**. Add its fields to the document and revision arguments.

```json
{
  "preview": true,
  "components": [
    {
      "name": "Lift cable", "kind": "cable",
      "anchors": [{"point": [0,0,0]}, {"point": [100,0,0], "xFormula": "span / 2"}],
      "radiusMM": 1, "restMM": 95, "rateNPerMM": 2
    },
    {
      "name": "Flat belt", "kind": "belt",
      "anchors": [{"point": [0,0,25], "pulleyMM": 10}, {"point": [100,0,25], "pulleyMM": 20}],
      "axis": [0,0,1], "widthMM": 6, "radiusMM": 1
    }
  ]
}
```

Expect **10 N** on the cable and a belt path of about **295.249 mm**. Each anchor accepts an optional `body` ID and `xFormula`, `yFormula` or `zFormula`. For a spring use `kind: "spring"`, `coilMM`, `radiusMM` and integer `turns`. A membrane uses `kind: "membrane"`, four anchors and `camberMM`.

To sample a moving assembly, call `maccad_linkage` with a solved `previewStep`, then read `maccad_flexible_components` with `displayed: true` and no edits. Inspect transformed points, signed wrap angles, load or area as applicable. An invalid route returns its definitions and a `problem` message for repair. Close playback with `previewStep: -1` before applying changes.
