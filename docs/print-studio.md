# Print Studio

[MacCad](../README.md) · [Maker Tools](maker-tools.md) · [Nine starter projects](printable-examples.md) · [Cascata](cascata.md) · [MCP](mcp.md#plan-a-print-in-print-studio)

**Local preview · v0.60** · [Calibrate with a printed gauge](print-bench.md) and [compare six directions](print-reliability.md) before making [Scatto](scatto.md).

Make a desk organizer that fits your printer. Open **Help → Example Gallery → 300 Banco Tool Organizer**. Choose **File → Print Studio** or search for **Print Studio** with Command-K. The model stays editable at its original size and position.

![Banco in Print Studio with three colored cups and a tool tray on a small bed](screenshots/print-studio-banco.png)

## Fit the bed

1. Select **Bambu Lab A1 mini**. With 5 mm margins the 180 mm square bed has 170 × 170 mm of usable space. In **Printer & material**, try changing the width to 90 mm and choose **Use once**. Inspect **Oversize**, then return to the original profile.
2. Check the first menu in **Layout**. Print Studio starts with visible selected solids, or the isolated set if nothing is selected. Otherwise it plans all visible solids. Open that menu to switch to all visible solids or **Choose solids…** to filter by name. **Low support** compares six possible axes, bed contact, downward-facing area and slenderness. **Small footprint** favors a smaller rectangle. Both prefer a fit and a seated base. Print Studio can turn a part another 90° on the bed.
3. Double-click a solid or select its name in **Plate contents**. Compare downward areas and set **This part** to lock an orientation independently. **Show plate** restores the wider view. Drag to orbit, scroll to zoom or use the grid button for a top view.
4. Turn on **Inspect**. Material and cost cover the whole plan. Findings for this plate appear first. Select a warning to visit the affected plate and focus the part. **Make It Fit & Maker Tools…** can [split an oversized body and add connectors](maker-tools.md). **Manufacturing Checks…** opens the original model for its separate feature checks and correction previews. Check the new layout after applying an edit.
5. **Save plate…** writes one 3MF. **Export print kit…** writes a ZIP with numbered 3MF plates, a printable `Assembly.html` footprint map and a `Print-plan.json` report. Review all warnings first. The guide identifies parts and locations. Follow the individual project guide for assembly order.

![A Cascata plate with track sections and gears](screenshots/cascata-plate.png)

### Print just the gauge

Open a copy of [385 Bronica Field Kit](field-fit.md). Select **Test gauge** in the navigator. Choose **File → Save or Export → Print Studio**. Look for **Test gauge only** under Layout. The amber ring should appear alone. Select **All 2 visible solids** to bring the cap into the plan and compare the material totals. Switch back to **Test gauge only** before saving the plate.

### Preserve a moving group

Open **303 Orbita Planetary Gearbox**. Select **Ring**, **Sun** and the three **Planet** bodies. Enable **Print in place** and choose **As modeled (+Z)**. This keeps the gears in their relative positions, checks nearby solid pairs and moves the whole set onto the bed. In the slicer, keep all five objects together without auto-arranging them. Export the carrier alone with **Upside down (−Z)**. [Get both plates](printable-examples.md#download-the-plates).

In separate mode MacCad seats every part independently and reserves its rectangular footprint. Empty areas inside a ring stay reserved. Print Studio uses up to 512 solids and 1.5 million verified triangles per job. It tries orthogonal orientations and a rectangular packing heuristic. A failed fit may still be possible diagonally, after remodeling or with a split. Plate 0 in the MCP report identifies unplaced items. The standard and fine meshes retain the [existing export limits](inspection-and-exchange.md#choose-stl-mesh-quality).

## Read the checks

| Signal | Meaning and next action |
| --- | --- |
| Red | Resolve an oversize body, failed mesh or overlapping print-in-place solids. A blocked review cannot export. |
| Orange underside | Downward facets shallower than the angle limit measured from horizontal. Compare another face on the bed. |
| Gold | Check the finding. A small first contact patch can need a brim or a different orientation. A possible bridge is a sampled horizontal roof with material at both ends. |
| Thin wall | A sampled interval through two opposing surfaces is narrower than two nozzle widths. Inspect the marked area. Curved edges and sharp tapers can produce small samples. |
| Purple | A print-in-place gap may fuse. Read the distance in mm. Check the rotating gauge before changing geometry. More than 1,024 nearby pair checks requires smaller groups. |
| Indigo | The chosen model pull axis points across layers. Try a different orientation. This directional warning does not predict failure load. |
| Mint | No finding for the part in this screening pass, or the currently focused solid. Check the report and slicer before printing. |

The mesh check uses the actual exported triangles. Wall screening samples up to 64 × 64 rays along each bed axis per part. It can miss small features. Span screening samples the two horizontal axes. The analysis cannot determine the slicer’s support paths, bonding, cooling, warping or dynamic fit. A material range uses two nozzle widths for a skin estimate and 15–100% core fill, multiplied by the entered density and USD/kg. Allow extra filament for supports, waste and brims.

## Calibrate a printer and filament

[Download the 44-piece gauge plate](../Examples/prints/Calibration.3mf) or switch **Model** to **Calibration kit** to check it against your bed. Keep the coupons together and preserve the model orientation. The small gaps and unsupported spans deliberately trigger warnings. Check your slicer preview for missing walls, avoid supports inside test gaps and print under the settings you plan to use.

![The calibration plate with slide slots, bore rings, rotors, clips, spans, slopes and real thread pairs](screenshots/print-calibration.png)

Read the plate **from the front edge toward the back**, with the two orange keys on the right. Keep samples in order as you remove them. For each row compare left to right.

| Gauge | Trial values | Record in Printer & material |
| --- | --- | --- |
| U slots and square key | 6 mm key, 0.1 to 0.5 mm per side in 0.1 mm steps | Smallest comfortable sliding gap |
| Rings and round shaft | Ø6 mm shaft, 0.1 to 0.5 mm added to the diameter | Hole allowance, diametral |
| Rotors | 0.1 to 0.5 mm radial gaps | Smallest freely rotating gap |
| Spring jaws and snap key | 0.1 to 0.5 mm per side | Gap that closes without damaging the jaws |
| Bridges | 5, 10, 15, 20 and 25 mm | Longest acceptable unsupported span |
| Slopes | 30°, 40°, 45°, 50° and 60° from horizontal | Shallowest acceptable underside |
| 12 × 4 trapezoidal screws and nuts | 0.1, 0.2 and 0.3 mm radial gaps | Thread trial for future screw and nut designs |

Enter measured settings and mark **Measured on this printer**. **Save profile** stores the printer and material name together on this Mac. Include nozzle diameter in the name to keep separate profiles for the same machine and filament. Changing printer, filament or nozzle calls for a fresh trial. Maker Tools uses sliding clearance for seams, half the hole allowance for round pockets, snap gap for keepers and rotating gap for captive joints. The thread value is a reference for selecting a mating clearance. **Use once** leaves the saved profile unchanged.

### Starting dimensions

These are nominal manufacturer envelopes, in width × depth × height order. Check your actual plate, clips, exclusion zones, brim requirements and installed toolhead. Adjust margin and dimensions before export.

- [Bambu Lab A1 mini](https://cdn1.bambulab.com/documentation/quick-start-f507128172bdf/Quick%20start%20guide%20-%20A1%20mini-EN.pdf#page=14) · 180 × 180 × 180 mm
- [Original Prusa MK4S](https://www.prusa3d.com/product/original-prusa-mk4s/) · 250 × 210 × 220 mm
- [Creality Ender-3 V3 SE](https://www.creality.com/support/creality-ender-3-v3-se) · 220 × 220 × 250 mm
- [ELEGOO Neptune 4](https://us.elegoo.com/products/elegoo-neptune-4-fdm-3d-printer) · 225 × 225 × 265 mm
- [Anycubic Kobra 2 Neo](https://wiki.anycubic.com/kobra-2/user/Anycubic%20Kobra%202%20Neo_User%20Manual_V1.3-EN.pdf#page=4) · 220 × 220 × 250 mm

Use **Custom** for another machine. Material and fit settings start as editable estimates. MacCad hands 3MF files to your choice of slicer. Slicing, G-code generation and printer control remain in that workflow.
