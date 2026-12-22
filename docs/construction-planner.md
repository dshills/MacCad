# Construction Planner · Build a removable axle

[MacCad](../README.md) · [Riccio Axle Cartridge](../Examples/325%20Riccio%20Axle%20Cartridge.maccad) · [Print Studio](print-studio.md) · [MCP](mcp.md)

A hollow steel shaft carries a spoked wheel. Two bearings hold the wheel on the shaft and a socket screw clamps a pair of brass retainers. Open **Help → Example Gallery** and search for **325**. Recall **Riccio** and **Axle stack** from Saved Views.

![Riccio on its captive axle](../Examples/screenshots/325-riccio.png)

Select **Bodies → Riccio wheel** and choose **Edit Gear**. Change the spoke count from **7** to **9**. The wheel now has nine narrower windows while the bore, brass retainers and axle remain in place. Recall **Axle stack** to see both bearing positions.

## Design a different axle

![The selected bearing, direction of assembly and parts list](screenshots/planner.png)

1. Start an empty document and choose **Model → Construction Planner…**. For an existing part, select the body first and choose an axis-aligned bore in **Locate**. The planner joins consecutive cylindrical faces at hub seams. A shoulder with a different diameter starts a new seat.
2. The manual starting seat is 22.04 mm in diameter and 18 mm wide, centered at the origin. **Plane** describes the seat’s cross section. The shaft points along +Z on XY, −Y on XZ, or +X on YZ. **Reverse shaft** swaps the screw and nut sides.
3. Select **Bearing pair** and M4. Read across the assembly steps. Click any row to highlight the part with a gold outline. The arrow shows the insertion direction and faded parts come later. The dark blue band represents the seat. It is a reference only and adds no material.
4. Choose **Check fit**. This cartridge uses two 608 bearing envelopes and a 4 mm inner spacer. Change **Width** to 16 mm. The spacer shortens to 2 mm and a shorter stock screw fits. **Compare by total length** lists alternative sleeves, bearings and screw sizes. Recheck the chosen combination.
5. **Export kit…** saves an independent ZIP from the checked design. Use this before **Build axle**, which adds the entire hardware set as one undoable change. The hardware consists of sketches and solid features at the checked seat coordinates. It does not follow later edits to the host bore.

![Axle stack in the exploded view](screenshots/riccio-stack.png)

## What the checks establish

The planner screens the selected seat dimensions against four nominal radial bearing sizes (625, 626, 608, 6000), five metric socket screw sizes (M3, M4, M5, M6, M8) and a stock length list. It requires at least two thread pitches of nominal projection beyond the nut. Check availability with your supplier.

**Diametral gap** is the difference between the mating diameters. For bearings the outer gap follows the catalog OD. For a plain sleeve the planner subtracts the chosen gap from the seat diameter. **End float** adds to the shaft length so each retainer stands half the specified float away from the seat.

An exact solid survey checks for overlaps involving the new hardware. Each insertion is checked by pulling that part back out along its axis, ignoring only later assembly steps. Hidden bodies count. An obstruction can block assembly even when the final pose is clear. Try reversing the shaft or moving the obstruction. An unresolved sweep prevents the build.

The bearing models represent outside envelopes. Nut and screw threads share a smooth nominal diameter. A passing layout still needs outer-ring or bushing retention, load and tolerance calculations, verification of wrench access and an installation method for the actual parts. No torque, press fit, thread class or real-world assembly is certified.

## Take it to the bench

Open **Assembly.html** in the unzipped kit. It shows the insertion direction and a growing section for each step. **Shopping.csv** lists one row per purchased or fabricated item, with the screw length measured below the head. The kit includes a checked STEP assembly of the hardware, a plan in JSON and a numbered SVG shop drawing and STL for each part to make. The STL files are dimensional prototypes. Review print settings and running fits separately.

## MCP

Call **maccad_construction_planner** with the current document and revision. Start with a blank part for this request.

```json
{
  "document": "ID", "revision": 0, "action": "preview",
  "centerMM": [0, 0, 0], "plane": "XY", "boreMM": 22.04, "widthMM": 18,
  "screw": "m4", "support": "bearing", "gapMM": 0.1,
  "endFloatMM": 0.2, "maxLengthMM": 40, "reverse": false
}
```

- For an existing body, request `action:"seats"` with `bodyID`. Supply the body ID and a returned `face` in place of the center, plane, bore and width fields. Repeat after changes to the model.
- Use `compare` to search across the supported screw sizes and support types. This checks dimensions only. Choose a candidate and send `preview` with those dimensions. Read `passed` and `plan.conflicts`.
- Use `export` with the same inputs plus an absolute ZIP `path`. Existing files require `overwrite:true`. Repeat without the path using `build` to commit. Use only the committed body IDs for follow-up work.

[Run the disposable test](../Scripts/verify-construction.py) to compare both support styles, detect an obstruction, inspect the archive and build Riccio.
