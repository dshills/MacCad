# Build a canopy from linked sheets

[MacCad](../README.md) · [Open Seabird](../Examples/279%20Seabird%20Canopy.maccad) · [Freeform cages](solid-modeling.md#trim-a-blade-at-an-intersection) · [MCP setup](mcp.md#connect-a-client)

[![Two curved sails joined along a smooth crown with brass rails](../Examples/screenshots/279-seabird.png)](../Examples/screenshots/279-seabird.png)

The turquoise and blue panels in **279 Seabird Canopy** are independent NURBS faces with zero thickness. A curvature match keeps the crown smooth as the west sail changes. The trim and feet are separate reference parts.

1. Open a copy. In History, edit **West sail**, choose column **4**, row **2** and raise **Z** from **79** to **82 mm**. Choose **Preview**, then **Apply**.
2. Edit **East sail**. Column **1**, row **2** now reads **82 mm**. The next two columns follow the west sail to maintain curvature at the seam. Check the reflection with **Zebra**. Choose **Build & fair → Detach** if you want independent controls again.
3. To see the seam readings, select **West sail** under **Other face**. Set **From** to **U start** and **To** to **U end**. The readout shows maximum gap, tangent-plane angle and principal curvature jump over 33 evenly spaced rim samples. Inspect between the samples for small local defects.

## Make a new sheet

Choose **Model → Surface… → NURBS cage**. Turn on **Sheet**. A sheet has area, a rim and no material volume. To make a wall, turn **Sheet** off and enter a normal depth. Use closed solids for mass, manufacturing and solid exports.

In **Build & fair** choose a construction, click **Sample**, change one height and choose **Replace cage**. Coordinates are XYZ millimeters in the active component. **Preview** checks the shape before **Apply**.

- **Through points** interpolates a network of 2–16 sections. Put one section on each line. Separate its XYZ stations with commas. Use the same 2–16 stations per section. Uniform cubic Hermite spans pass through every crossing with continuous first derivatives.
- **Boundary fill** makes a Coons surface from four Bézier curves. Enter U start, U end, V start and V end in that order. Use 2–8 controls on each rim. Use matching counts and directions on opposite rims. Corners must meet. The inner controls follow the four boundaries.
- **Smooth** moves interior controls toward their four neighbors. Use a low strength for a subtle change. The outer rim stays fixed. Recheck interior dimensions after smoothing.

## Fair the crown of Tempesta

Look along the motorcycle tank in **Zebra**. A sudden change in stripe spacing can show a ripple even when the edges meet perfectly. Try this on a copy of **Tempesta**.

1. Edit **Tank crown** in History. In **Freeform → Build & fair → Curvature fairing**, choose **Tangent · G1**. The first two bands of poles stay fixed at every edge, preserving the position and tangent of the adjoining panels.
2. Choose **Both**, **8 passes** and a **0.5 mm** limit. Click **Fair cage**. Inspect the curvature comb along U and V. Compare **RMS Δκ** before and after, then choose **Revert fairing** to restore the draft and try just one direction. A directional pass can also affect the other direction.
3. Check the reflection and clearances, then **Preview** and **Apply**. A pass edits the existing poles. The model retains the new cage, weights, knots and linked edges. Use Undo after applying.

**Choose a hold.** G0 fixes the outer rim. G1 fixes one additional band and G2 fixes two additional bands, preserving second derivatives at the edge. An existing stronger rim link takes priority. For a free interior pole with G0, G1 or G2 on every side, allow at least 3 × 3, 5 × 5 or 7 × 7 poles respectively. Insert a knot to add local controls without moving the surface. Fair the complete, untrimmed cage before trimming or sewing.

**Read the result.** MacCad samples normal curvature at three stations per nonempty knot span in each direction. RMS Δκ is the root mean square of changes between adjacent samples along the chosen directions, in inverse millimeters. Each accepted pass reduces this value on that grid. A smooth constant-radius bend can already have zero variation. The sample count depends on the knots, so compare readings on the same cage.

The limit caps each pole's **total** travel from the start of one fairing operation. With knots and positive weights unchanged, the same bound holds at every fixed UV position on the front skin. The displayed sampled deviation can be smaller. Check the offset wall separately because its normal can rotate. Every new **Fair cage** operation starts from the current draft.

Fairing keeps coordinates driven by Shape Study fixed. For example, a width parameter can hold X while fairing adjusts the other two coordinates. Complete any separate pole or knot edits on a linked design first.

## Link a rim or trim two faces

Choose **Other face**. **From** selects the current rim and **To** selects the rim of the earlier feature. Reverse the second rim if the endpoints pair backward. Choose **G0** for position, **G1** for tangent or **G2** for curvature, then **Match & link**. Preview and apply. The next rebuild resolves the current rim from the source. Repeat for up to four distinct driven edges. Linking the same edge again replaces its source. Use **Detach** beside one edge to free only that rim.

MacCad aligns the knot spacing along each seam and can raise the degree of a single Bézier span. For multi-span rims use the same degree. G0, G1 and G2 control one, two and three rows of poles respectively. MacCad adds controls when two opposite edges need independent rows. A single span with G2 at both ends becomes a quintic. Where adjacent links share poles, their positions and weights must agree. Check matching directions, align corners or lower continuity if a conflict appears. Inspect the preview for folds before applying.

### Add a liner under Seabird

![Seabird from below with the silver liner following both outer bows](screenshots/seabird-liner.png)

1. In a copy of **279 Seabird Canopy**, start a new **NURBS cage** with **Sheet** on. Under **Build & fair → Through points**, paste the two lines below and choose **Replace cage**.

   ```text
   -135 -43 19, -135 43 19
   135 -43 19, 135 43 19
   ```

2. Under **Other face**, select **West sail**. Set both **From** and **To** to **U start**, choose **G0** and **Match & link**. Repeat with **East sail** and **U end** on both selectors. Apply the sheet.
3. Raise row **2** from **36** to **38 mm** on West sail column **1** and East sail column **4**. The liner follows both outer bows, even after reopening. The reference tubes stay fixed.

### Trim at an intersection

**Intersect** draws the crossing. On the current face, position the U and V sliders inside the region to keep and choose **Trim at probe**. Enable **Link upstream cutter** first to follow edits to the cutting feature. Alternatively, for two existing independent NURBS faces, enter a second **Other UV** point and choose **Trim both**. Both features use snapshots so neither depends on a later feature. Choose **Remove trim** to restore a face. The controls, comb and maps still describe the supporting surface. Inspect the preview for the actual trimmed rim.

## Sew a solid

Create a set of sheets that enclose a volume. Start a new NURBS cage and open **Build & fair → Sew to solid**. Select all the sheet features and click **Use sheets** with the selected count. **Preview** checks the shell. A gap, missing wall or multiply shared edge can prevent closure. **Apply** creates one solid linked to the selected sheets. Hide the original sheets before exporting the result.

## Drive the same tools through MCP

Use the full or spatial catalog. Supply the current document and revision on every `maccad_surface` call. Add `preview:true` first, inspect the result and repeat without preview to apply. Use the returned revision on the next edit.

Create a zero-thickness network from three sections.

```json
{"network":[[[0,0,0],[0,25,16],[0,50,0]],[[50,0,0],[50,30,25],[50,60,0]],[[90,0,5],[90,25,20],[90,50,5]]]}
```

Or fill a four-sided opening.

```json
{"boundary":[[[0,0,0],[0,30,16],[0,60,0]],[[90,0,5],[90,30,20],[90,60,5]],[[0,0,0],[45,0,8],[90,0,5]],[[0,60,0],[45,60,10],[90,60,5]]]}
```

For a pair of compatible features such as Seabird, use the feature IDs from the document. Replace `match` with `inspectRim` to request just the seam report. Use `clearMatch:true` to detach.

```json
{"featureID":"<East sail>","match":{"featureID":"<West sail>","edge":"uStart","sourceEdge":"uEnd","continuity":"G2","reverse":false}}
```

Use `matches` to replace the complete link list. The returned `seamReports` follow the same order. To remove one link, send only those to keep. To test the liner before creating it, send the current revision and these arguments to `maccad_surface`.

```json
{"network":[[[-135,-43,19],[-135,43,19]],[[135,-43,19],[135,43,19]]],"matches":[{"featureID":"<West sail>","edge":"uStart","sourceEdge":"uStart","continuity":"G0"},{"featureID":"<East sail>","edge":"uEnd","sourceEdge":"uEnd","continuity":"G0"}],"preview":true}
```

- Set `depthMM` to **0** for a sheet or a positive normal depth of at least **0.05** for a wall. Apply `smooth` between **0** and **1** to relax the net.
- For [curvature fairing](#fair-the-crown-of-tempesta), use the four `fair` options below in place of `smooth`. Choose `G0`, `G1` or `G2`, direction `U`, `V` or `both`, 1–32 iterations and a 0.001–1000 mm travel limit. Compare `fairing.beforeRMSPerMM` and `afterRMSPerMM`, inspect `sampledDeviationMM` and `maxPoleMoveMM`, and check `movedPoles`, `lockedPoles` and `acceptedSteps`. If no pass improves the score, an otherwise unchanged feature keeps its revision.

  ```json
  {"featureID":"<Tank crown>","fair":{"hold":"G1","direction":"both","iterations":8,"maxDeviationMM":0.5},"preview":true}
  ```

- Send `trimBy` with a cutter feature ID and `keepUV` such as `[0.25,0.5]`. Add `linkTrim:true` for a live upstream cutter or `otherKeepUV` for the second region in a two-face snapshot trim. Use `clearRegion:true` on each face to restore it.
- Send `sew` as an array of **2–128** distinct sheet feature IDs in one component. Read the returned `volumeMM3` and the new feature and body IDs.

Run [verify-seabird.py](../Scripts/verify-seabird.py) with the path to the MacCad executable to test the crown and both liner seams on a disposable copy and sew a 10 mm cube.
