# Ornamental Geometry · Cut a pattern in metal

[MacCad](../README.md) · [Example Gallery](../Examples/README.md) · [MCP](mcp.md)

![The native ornament editor with live rosette preview](screenshots/ornament-panel.png)

## Turn a stack of cams into a flower

[![Mandolina’s stepped cams and gilded central rosette](../Examples/screenshots/326-mandolina.png)](../Examples/326%20Mandolina.maccad)

Open **Help → Example Gallery** and search for **326 Mandolina**. Recall **Crown** in Saved Views to look down the shaft. Three large lobed cams surround a cluster of smaller rosettes. Each has a separate recipe.

1. Choose **Model → Ornamental Geometry…** and select the third **Rosette** under **Design**.
2. Change **Lobes** from **12** to **16**. Choose **Check solid** to rebuild a disposable candidate. A successful check reports the volume in mm³.
3. Choose **Update**. The upper brass cam now has sixteen peaks against the green cam’s twelve. Undo to restore the original rhythm.

## Pierce a pendant

[![Arabesque with staggered openings and a fringe of drops](../Examples/screenshots/328-arabesque.png)](../Examples/328%20Arabesque.maccad)

Open **328 Arabesque**. Choose **Model → Ornamental Geometry…**, select **Lace** in **Design**, then increase **Lobes** from **12** to **16** and choose **Update**. There are now 48 through openings instead of 36. The bail and pendants keep their positions. Recall **Chasing** to inspect the edges.

## Make your own

Start in a blank part. Choose **Model → Ornamental Geometry…** or type **rosette** into Command-K. Select **New** under **Design**, then choose a pattern. The diagram looks straight down the profile in its local plane. Dimensions use millimetres.

| Pattern | What MacCad builds | Try this |
| --- | --- | --- |
| Rosette | Lobed disk with optional circular bore | Set mean radius to 30, amplitude to 2 and lobes to 12. The peaks reach 32 and the valleys dip to 28 at phase zero. |
| Guilloché | Concentric undulating channels cut below the top surface | Set fill to 25% and depth to 0.25 for fine grooves. |
| Relief | Raised bands on the same wavy path | Change the height to 1 and compare shadows at a low camera angle. |
| Lace | Staggered rings of petal openings | Add a row and compare how much metal remains between the rows. |
| Knurl | Staggered diamond bosses forming a crosshatch on a flat face | Set 24 lobes and four rows to raise 96 diamonds. |

**Plane offset** follows the datum normal. **Center X** and **Center Y** use axes in the sketch plane. For any pattern except a rosette, you can select a planar face before opening the editor. **Use selected face** centers the pattern on its area centroid. A face uses the existing stock. Lace on a face cuts to the specified depth. A new lace disk has through openings. **Check solid** rejects clipped cuts, disconnected additions and invalid solids. **Build** adds the sketch and extrusion features in one undoable edit.

**Fill** controls each band’s radial fraction or each cell’s angular spread. Reducing it increases the gap between neighbors. On a rosette, the local radius follows `mean + amplitude × cos(lobes × angle + phase)`. One degree of phase rotates a twelve-lobe profile by one twelfth of a degree clockwise. The editable sketch samples each lobe with 12 straight edges and uses at least 48 edges in all. A bore is an exact circle. On a groove or ridge, each boundary uses eight edges per lobe with a minimum of 48.

The editor limits the number of edges to keep the sketch and solid manageable. Use up to 2,048 wave edges, 120 lace openings or 192 diamond bosses. Reduce rows or lobes if you run into the limit. These are polygonal ornamental profiles with straight walls. Check cutter radius, minimum wall thickness and clearances separately. Updates regenerate the generated sketches and extrusions. Save a copy before editing their geometry directly.

## Drive the editor through MCP

Use `maccad_ornamental_geometry` with the current document and revision. It is included in the full tool list and the `motion` and `spatial` tool groups. For a new pattern send the following request with your own document ID.

```json
{
  "document": "ID", "revision": 0, "action": "preview",
  "kind": "guilloche", "lobes": 12, "rows": 3,
  "radiusMM": 30, "innerMM": 6, "amplitudeMM": 2,
  "thicknessMM": 3, "depthMM": 0.25, "fillPercent": 25
}
```

- Use `analyze` to inspect the polygon loops in local coordinates before applying any translation. The bore of a rosette and the circular blank of a disk are specified separately by the recipe.
- Repeat with `build` after checking the preview. Keep the IDs from the committed response. For a selected extrusion cap, omit `plane`, `offsetMM` and `thicknessMM` and provide `"support":{"body":"BODY_ID","cap":"end"}`.
- Use `list` to find saved recipes. Call `preview` with an existing `ornamentID` and a change such as `"lobes":16`. Repeat with `update` to preserve the body and feature IDs. To switch pattern types, start a new pattern.

[Reproduce the gallery exercises and profile checks](../Scripts/verify-ornamental-geometry.py).
