# Make a part fit your printer

[MacCad](../README.md) · [First Plate](../Examples/01%20First%20Plate.maccad) · [Printing through MCP](#run-through-mcp)

Start with a tiny virtual printer. Divide a plate into two sections that register on a rectangular key. The split, key and socket are regular history features. One Undo restores the original solid.

| Plan the seam | Review both sections |
| --- | --- |
| [![Assembly guide for two keyed pieces with a seam at 27.5 mm](illustrations/make-it-fit.svg)](illustrations/make-it-fit.svg) | [![A raised locator beside a matching pocket on a 52 mm build plate](screenshots/make-it-fit-plate.png)](screenshots/make-it-fit-plate.png) |

## Split a 60 mm plate

1. Open a **copy** of **01 First Plate**. Use Command-K to open **Print Studio**. In **Printer & material**, try a custom 52 × 52 × 34 mm build volume with a 5 mm margin. The 60 × 40 × 8 mm plate exceeds the usable space in every axis-aligned rotation.
2. Choose **Make It Fit & Maker Tools**. Select **Plate**, **Make It Fit**, **Automatic** axis and pieces, and **Rectangular key**. Enter **4 mm** size, **5 mm** length and **0.25 mm** clearance per side. Leave all offsets at zero.
3. Look for two pieces along +X. **Save Guide** writes a schematic SVG with the assembly direction, seam coordinates and connector dimensions. It records the proposed layout before geometry checks.
4. Choose **Preview in Model**. The seam is 27.5 mm from the low X end. The first section gains a 5 mm key. Both pieces now span 32.5 mm. The 6 × 4 mm key enters a 6.5 × 4.5 mm socket 5.25 mm deep.
5. Keep the change, then reopen Print Studio with **Print in place** off. The two solids can now fit independently. Review the orientation and warnings, then verify the resulting meshes and support placement in your slicer.
6. Try Undo and Redo. Save the derived design under a new name. If the original dimensions change, recheck the seam, engagement and fit.

The planner tests rectangular envelopes in six axis orders. It divides one solid along one axis into two to four sections. Automatic mode skips a split if a rotation already fits. Force a count to divide a smaller part. The allowance includes the projection of each pin. A positive **Seam shift** moves every seam toward the last part. If more than one dimension is oversized, divide the source with **Split Body** before running the planner on individual sections.

The bounds suggestion cannot see an internal void. The geometry preview checks connected solids, volume change, envelope fit and interference between the new pieces. If a locator would land in empty space, move its U/V center or choose a plain seam. Print separately and dry-fit before bonding. A single round pin allows rotation. A key controls orientation. Use Assembly Drawing for dimensioned views.

## Add a print detail

Use a solid with a flat end or edge. Maker Tools starts from the Print Studio profile. Sliding clearance sets the gap on split connectors, nut pockets and dovetails. The rotating gap applies to hinges and bearings. The snap gap applies to the keeper. Magnet pockets and teardrop bores use half the diametral hole allowance per side. Adjust any of these before previewing. The signed axis tells you which end the tool starts from. U and V measure from the center of the bounding rectangle on the selected plane.

| Axis | Plane | U | V |
| --- | --- | --- | --- |
| +X | YZ | Y | Z |
| −Y | XZ | X | Z |
| +Z | XY | X | Y |

| Tool | Dimensions and placement |
| --- | --- |
| Magnet pocket | Enter diameter and thickness. The tool adds clearance at both sides and the floor. |
| Heat-set pilot | Enter the insert supplier’s recommended straight pilot diameter and depth. Start with zero allowance. Check surrounding wall thickness separately. |
| Captive hex nut | Enter width across flats and nut thickness. Add the bolt hole separately. |
| Teardrop bore | Choose X or Y. The 45° roof faces +Z. Keep +Z up when printing. |
| Vent slots | Size sets slot width. Length is the distance between the semicircular end centers. Pitch is twice the width. |
| Alignment pin | Size and length set the pin diameter and projection. |
| Dovetail tongue and socket | Enter matching neck widths and lengths. The tongue extends from the high V edge. The socket opens on the low V edge and adds normal clearance to the sloping walls. Slide the parts together along the tool axis. |
| Snap hook | Enter beam thickness and length. The hook extends along +V and catches toward +U. Check material strain and layer direction separately. |
| Snap keeper slot | Match size to beam thickness. Set length to the beam span through the original plate thickness. Position the slot in the mating wall. |
| Captive hinge | Size sets pin diameter. Length runs from pivot to leaf tip. The hinge extends from the high V edge. |
| Sleeve bearing | The pin and retaining lip join the stock at its end. A separate ring surrounds the pin. Enter pin diameter, sleeve height and clearance. |

For a **hinge** or **bearing**, select both the fixed and moving bodies in Print Studio and enable **Print in place**. Inspect the gaps in your slicer, including the underside of the free part and retaining lip. A trapped support or sagging bridge can lock the mechanism. The preview checks clearance at rest. It does not simulate travel, fatigue, cooling or layer adhesion. Print a small sample first.

## Run through MCP

Use the `printing` catalog. Supply both `savedPrinter` and `savedMaterial` from [Print Studio](print-studio.md) to use a saved bed size and measured fit defaults, or supply a single `preset` name. Explicit dimensions and `clearanceMM` take precedence. The reply includes the applied `clearanceMM`.

Use the full catalog or launch with `--mcp-mode headless --mcp-tools printing`. Read the body ID and revision from the current model. Pass dimensions in millimeters to `maccad_maker_tools`.

```json
{
  "document": "DOCUMENT_ID",
  "revision": 1,
  "body": "BODY_ID",
  "action": "suggest",
  "kind": "split",
  "widthMM": 52, "depthMM": 52, "heightMM": 34, "marginMM": 5,
  "axis": "auto", "pieces": 0, "joint": "key",
  "sizeMM": 4, "lengthMM": 5, "clearanceMM": 0.25
}
```

Read `summary`, `instructions`, `seamsMM` and `assemblySVG`. When `alreadyFits` is true, no steps are needed. To try a different seam, set `shiftMM`, `uMM` or `vMM`. Change `action` to `preview`, poll `maccad_plan_status` with the returned `planId`, then use `maccad_apply_plan` or `maccad_cancel_plan`. Run `maccad_print_studio` again with the new revision and matching printer profile. Preview and Apply preserve the original features in history.

Other values of `kind` are `magnet`, `insert`, `nut`, `teardrop`, `vent`, `pin`, `dovetail`, `groove`, `snap`, `keeper`, `hinge` and `bearing`. For vent slots use `slots` from 1 to 12. Pass `clearanceMM` explicitly to match the chosen profile. A direct tool call defaults to 0.25 mm per side, or zero for insert pilots. For a captured mechanism, include both bodies and set `assembled` to true when planning the print.
