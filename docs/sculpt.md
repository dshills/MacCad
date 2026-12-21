# Sculpt a propeller

[MacCad](../README.md) · [Levante Propeller](../Examples/280%20Levante%20Propeller.maccad) · [Freeform surfaces](solid-modeling.md) · [MCP setup](mcp.md#connect-a-client)

![Levante in Photo Studio](../Examples/screenshots/280-levante.png)

Open a copy of **280 Levante Propeller** in the Example Gallery. The bronze blades each start as a closed control cage. The hub, keeper bolts and sleeve are separate solids.

1. Edit **Starboard blade** in History. Orbit until you can see the tip. The gold dots mark controls on the original cage. Hide **Control cage** to see the subdivided shape.
2. Scroll down to **Twist**. Change **34°** to **12°**. Choose **Check solid** to build the actual patches, then **Apply**. Recall **Pitch** to compare the two blades. Only the starboard tip flattens. This exercise changes the blade geometry without calculating thrust or balance.
3. Undo once to restore the original pitch. Reopen the feature, choose **Edge** and select a longitudinal edge. **Insert loop** adds a complete ring of points. Select a rim edge and choose **Crease** to retain a sharper line. Use **Cancel** to discard the experiment.

## Make a shape from a cage

To build around existing parts, try [the fitted cover on Sestante](industrial-design.md#sculpt-around-a-mechanism). You can push or pull along a normal while keeping a fixed rectangular pocket clear of the outer wall.

Choose **Model → Sculpt…**. Start with a cube, sphere, cylinder or plane. Plane is a thin closed slab. Set the overall XYZ dimensions and center before editing. Larger **Sharpness** values keep a more angular shape.

- Pick **Vertex**, **Edge** or **Face**. Choose the movement axis, then drag a gold handle up or down to move along it. For precise shifts, enter a signed distance and click **Move**. To reach a hidden handle, orbit or step through the selection numbers.
- **Falloff** is a distance in mm. Zero moves just the selected points. Positive values taper the displacement smoothly to zero. On a symmetric cage, **Mirror** moves the matching points across the selected center plane, reversing the normal component.
- **Insert loop** bisects opposite edges around a continuous ring of quads. **Subdivide cage** adds editable points everywhere, reducing the remaining subdivision count by one when possible. Editing a primitive converts it to a custom cage in component coordinates.
- **Check solid** runs the kernel without changing the document. **Apply** commits the entire feature in one undo step. Use **Cancel** to leave the document unchanged.

The cage preview shows the refined polygon net. MacCad uses Catmull–Clark refinement followed by interpolating bicubic Bézier patches sharing boundary curves. The solid approximates the smooth limit shape. Seams do not enforce curvature continuity. Up to 512 final patches are supported. Non-quad faces need at least one subdivision. If the result folds, reduce the displacement and inspect a section before export.

## Add deformations

Choose a type under **Deformations**, then **Add**. MacCad applies the stack from top to bottom using the bounds after each change. For axis X, a station of 0 is the minimum X and 1 the maximum. **From** and **To** protect points outside the active interval, with a smooth transition inside each protected boundary. This operates on cage or mesh vertices. Add a control loop at a mounting boundary and measure the rebuilt part if a face must stay fixed.

| Modifier | Try it |
| --- | --- |
| Bend | Enter 45° to wrap the centerline into an arc. X bends toward Y, Y toward Z, Z toward X. |
| Twist | Enter 30° for a progressive rotation around the axis. |
| Taper | Enter −0.2 to reduce the far end's cross-section dimensions by 20%. |
| Bulge | Enter 0.15 to swell the center by 15% with both ends unchanged. |
| Stretch | Enter 0.25 to add one quarter of the active length. |
| Lattice | Open the 27 XYZ offsets and raise the top center, point 23. The 3 × 3 × 3 quadratic field interpolates corner offsets and blends interior influences. |
| Path | Edit the XYZ centerline stations in order. Sections follow the path by cumulative length and rotate with each segment. Use closely spaced stations on gentle bends. |

To reshape an existing part, choose **Existing body** and select a source in the active component. MacCad keeps the original and creates a separate linked solid. Hide the original in the browser to inspect the result. This conversion deforms a triangulation, so curved faces become facets. Each subdivision quadruples the number of triangles. The limit is 4,096 final triangles. Use the control cage workflow when you want smooth editable surfaces.

## Repeat through MCP

Use the full or spatial tool catalog. Include the open document handle and current revision with every `maccad_sculpt` request. To preview a seat cushion in millimeters, supply these fields.

```json
{"preview":true,"design":{"seed":"cube","size":[140,90,22],"center":[0,0,0],"divisions":2,"sharpness":0.6,"operations":[{"kind":"bulge","axis":"z","amount":0.12}]}}
```

Remove `preview` and repeat to commit. Read the returned `revision` and `featureID`. Send that ID alone with the document and revision to inspect the design, volume and control indices. To move the top corner and its partner, add `"move":{"vertices":[4],"deltaMM":[0,0,4],"mirror":"x","radius":20}`. For an edge or face, supply all its vertex indices. Use `"loop":[0,1]` on a fresh cube to split a ring or `"refine":true` to subdivide the editable cage.

A custom design uses `seed:"custom"` and `cage` with XYZ `vertices`, consistently oriented closed `faces` of zero-based indices and optional `creases` as pairs of adjacent vertex indices. Supply `operations` with `kind`, `axis`, `amount` and optional `start` and `end`. Use amount 0 with `path` or `lattice`, passing either `path` (2–128 XYZ stations) or `offsets` (27 XYZ offsets, X fastest).

For a faceted copy, include the original `sourceBodyID` on creation and use a design such as `{"seed":"body","divisions":1,"operations":[{"kind":"stretch","axis":"x","amount":0.2}]}`. Edit the source and reread the copy to verify the new volume. [Run the native verification](../Scripts/verify-sculpt.py) with the MacCad executable path to exercise the feature on disposable documents.
