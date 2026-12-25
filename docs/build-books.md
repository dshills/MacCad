# Build a flywheel from an illustrated book

[MacCad](../README.md) · [Officina Flywheel](../Examples/367%20Officina%20Flywheel.maccad) · [Open the example book](../Examples/drawings/367-build-book.pdf) · [MCP](mcp.md)

The flywheel needs a plinth, a drilled rotor, an axle, two washers and a locknut. Open **Help → Example Gallery → 367 Officina Flywheel** in MacCad 0.50 and choose **File → Build Book**. Click **Rotor** in the sidebar. The orange parts belong to this step. The smaller view shows the new parts on their own.

[![The six flywheel parts separated along their assembly axis](../Examples/screenshots/367-assembly.webp)](../Examples/drawings/367-build-book.pdf)

## Take it to the bench

1. Open **Shopping & cut list**. Find the two washers on one line, then follow their step numbers. Item numbers refer to the Parts List. A purchased assembly can contain several solids and count as one purchase.
2. Read **Tools & review**. Check the actual hardware and the quoted prices. The book includes the [saved workshop requirements](workshop.md) and their current results. An unassigned line needs a purchasing decision.
3. Open **1:1 templates** and select **Perforated wheel**. Choose **Templates** in the sidebar and **Export PDF**. Print the A4 sheet at actual size. Measure the 50 mm bar before using it as a paper reference.
4. In the model, change the parameter `port_diameter` from **14 to 12 mm**. All eight holes shrink. With the saved densities, the modeled mass rises from about **139.4 g to 143.5 g**. The preview regenerates and flags the previous export as out of date. Check **Tools & review** again and export the updated book.

The template uses visible edges from the first occurrence in its assembled pose. MacCad chooses the principal view with the largest bounding rectangle and rotates the page content when needed. If the outline exceeds the usable A4 area, remove that template and use a [shop drawing](shop-drawings.md) on a larger sheet. The other illustrations are schematic.

To use the original [base plate](../Examples/prints/367/Base.3mf) and [rotor plate](../Examples/prints/367/Rotor.3mf), undo the change first. For a modified rotor, export a fresh plate in [Print Studio](print-studio.md). Check the fit of the hardware on a physical sample. Explore spin and coast in [Physics Playground](playground.md).

## Control the sequence and supplies

- Save [exploded groups](inspection-and-exchange.md#exploded-views) in **removal** order. The book starts with the stationary bodies, then reverses the groups. Each orange group appears at its exploded offset. The move back is described along the world X, Y and Z axes.
- Without an exploded layout, the book suggests component order or purchasing rows. Large lists combine into up to 24 sets. Verify tool access and the path of each part by dry-fitting. The order is a suggestion and has no collision certification.
- In **File → Parts List → Purchasing**, mark parts **Buy**, **Make** or **Cut**. Supply the material, purchasing code, price and stock axis where applicable. Cut lengths exclude kerf and extra stock for finishing. The priced subtotal covers only quoted rows.
- The book includes **hidden active parts**. Inactive exploded members produce a review note. Check final fit, joint travel and hardware with the mechanism unpowered.

## Send a manufacturing package

Choose **Manufacturing ZIP** to export the illustrated PDF, `Guide.json`, `Parts.csv`, `Procurement.csv`, separate Buy, Make and Cut lists when applicable, and `Assembly.step`. The STEP exchange contains every active occurrence in its assembled pose. MacCad checks the STEP exchange before publishing the ZIP. Generate print plates separately in [Print Studio](print-studio.md).

The preview follows the model while the window is open. Exported files are snapshots. A changed or closed document interrupts an export before replacement. Review the book again if you change the design or the template selection.

Try the same command on [368 Officina](../Examples/368%20Officina.maccad). The workshop’s 567 bodies appear across 20 steps. The worktop has a walnut cut line. The printed nameplate is one purchase. Codes are local identifiers. Get supplier quotes and check the fit of the scale parts before building.

## Generate the same book through MCP

Call `maccad_build_book` with the open document handle. Inspect `guide.steps`, `rows`, `review` and `guide.workshop` when present. Use the returned revision and the desired **drawing item numbers** from `rows[].items` in `maccad_generate_build_book`. For the original flywheel, select the rotor from item 4.

```json
{
  "document": "<open document handle>",
  "revision": 1,
  "templateItems": [4],
  "path": "/absolute/path/Flywheel.pdf"
}
```

Use `maccad_prepare_manufacturing` with the same arguments and a new absolute `.zip` path. The general `maccad_export_build_book` command accepts either extension. Up to 12 distinct items can have templates. Existing files are protected unless you pass `overwrite: true`.

To check a saved package, send its `Guide.json` values for `documentID` and `revision` as `knownDocumentID` and `knownRevision` to `maccad_build_book`. A mismatch returns `stale: true`. The comparison checks identity and revision only. Re-export after switching between divergent copies of the same revision.
