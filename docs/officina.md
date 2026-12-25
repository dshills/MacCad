# Officina · The miniature machine shop

[Open the workshop](../Examples/368%20Officina.maccad) · [Exploded sheet](../Examples/drawings/368-exploded.pdf) · [41-page Build Book](../Examples/drawings/368-build-book.pdf) · [Make the flywheel](#make-the-flywheel)

[![A walnut workbench with a lathe, mill, drill press, tool chests, red task light and bench vise](../Examples/screenshots/368-officina.png)](../Examples/368%20Officina.maccad)

In the 0.50 development build, open **Help → Example Gallery** and search for **Officina**. Choose **368** to explore the workshop or **367** for a hand-spun desktop flywheel. Each opens as an editable copy.

## Run the workshop

Choose **Model → Physics Playground…**. Select **Lathe spindle** and use **View → Drive train**. Enable **Linked rotors** and **Free spin past limits**. Set gravity and damping to zero, restart the test and flick at **60 rpm**.

| View | Try this |
| --- | --- |
| [Drive train](../Examples/screenshots/368-drive-train.webp) | Follow the 32-tooth steel wheel, the 24-tooth brass idler and the 18-tooth output. The idler turns backwards at 80 rpm and the output turns forwards at about 107 rpm. |
| [Turn](../Examples/screenshots/368-turn.webp) | Follow the chuck, jaws and stepped brass workpiece. Pause and change damping to see how rapidly the spindle coasts to rest. |
| [Bridge](../Examples/screenshots/368-bridge.webp) and [Quill](../Examples/screenshots/368-quill.webp) | Choose **Mill spindle** or **Drill spindle**. Watch the two timing marks move at the same speed. The pulleys rotate and the belt outlines stay fixed. |
| [Tool chest](../Examples/screenshots/368-tool-chest.webp) | Choose **Tool drawer** and drag the arrow. The top tray has 110 mm of travel. To test an 80 mm stroke in one second, start at zero with 80 mm/s and no resistance. |
| [Bench vise](../Examples/screenshots/368-bench-vise.webp) | Close the playground. Run **Compound Motion** and pause at 150° to move the jaw 22 mm. Scrub the drive to swing the lamp and tilt its shade. |
| [Stations](../Examples/screenshots/368-stations.webp) | Close motion and recall the exploded view. In **File → Build Book…**, follow the orange groups as they return to the assembly. |

The [playground](playground.md) solves one joint coordinate at a time. Linked rotors share the specified ratios. Compound Motion choreographs several parts together. Cutting, thread engagement, belt slip, wiring and tool forces are outside this scale model. Never use it as a plan for powered equipment.

## Make the flywheel

[![A perforated red wheel on a black plinth with M6 hardware](../Examples/screenshots/367-assembly.webp)](../Examples/drawings/367-build-book.pdf)

[Editable assembly](../Examples/367%20Officina%20Flywheel.maccad) · [Illustrated book and full-size template](../Examples/drawings/367-build-book.pdf) · [Manufacturing ZIP with STEP and CSVs](../Examples/exchange/367-officina.zip)

1. Open **367**. Choose **Model → My Workshop…** to check the printer, available hardware and design limits. The example uses an illustrative USD 3.72 parts estimate. Enter your own prices before buying.
2. Slice the [recessed base](../Examples/prints/367/Base.3mf) and [76 mm rotor](../Examples/prints/367/Rotor.3mf) at 100%. The plates place the base recess upwards and the rotor flat. Review the first layer and actual clearances. Use a test hole to check the fit on your printer.
3. Gather one M6 × 25 hex-head bolt, two 6.4 × 12 × 1.6 mm flat washers and a 10 mm across-flats M6 locknut. The model simplifies threads and shows the bolt head as a cylindrical envelope. Check your hardware against the 12.5 mm recess and 4.4 mm recess depth.
4. Insert the bolt from below. Stack the lower washer, wheel, upper washer and locknut. The supplied model leaves 0.4 mm of end play. Check that the locking insert engages, the bolt head sits clear of the bench and the wheel turns freely by hand. Stop if it binds or loosens.

The two plates and the digital assembly were checked in software. Physical fit still needs a trial. If you change the wheel, generate new plates and a fresh [Build Book](build-books.md).

## Compare five wheels

In **Model → Compare Finishes…**, select **5** options. Set **Vary** to **port_diameter**, enter **10, 12, 14, 15 and 16** in that order and choose **Compare**. Each value changes all eight holes. The original stays at the upper left.

[![Original and five flywheel variations with mass and time estimates under matched Studio lighting](screenshots/officina-variants.webp)](screenshots/officina-variants.webp)

- The 10 mm wheel leaves more material. The full assembly weighs about 146.9 g versus 134.7 g at 16 mm. Times assume solid material at 8 mm³/s. Your slicer accounts for walls, infill and travel.
- Close the comparison. Under **Model → My Workshop…**, lower the mass limit from 165 to **140 g**. Apply the brief and repeat. The 10 and 12 mm options now fail. Mix a passing finish and size, preview the result and apply or cancel. Undo restores the previous design.
- To compare bending, select one visible solid under **Strength**. Choose the alloy, the fixed end at the minimum coordinate and the direction and magnitude of the force on the opposite end. The default grid has 14 divisions. If it misses the thin webs between holes, try **Grid** at 24 and compare again. At 16 mm the holes leave just 0.84 mm of material between adjacent holes. Even the 24-division grid missed that connection in our test. Unresolved designs keep their mass, time and cost estimates, with preview disabled. Use stress estimates for trends and refine them in Structural Study. The alloy for this estimate is independent of the render finish and saved mass density. A printed part needs its own material and physical tests.

## Parts to study at the bench

These STEP exports preserve assembled coordinates. Dimensions below are nominal millimetres. Each is a single practice solid. Add the actual running fits, mounting details and tolerances for your own build.

| Station | Part | Check |
| --- | --- | --- |
| Lathe | [Spindle race](../Examples/exchange/368-spindle-race.step) | Ø48, Ø20 bore, 4.5 thick |
| Mill | [Table blank](../Examples/exchange/368-table.step) | 124 × 44 × 8, R2 corners. The raised lands are separate pieces. |
| Drill press | [Round table](../Examples/exchange/368-round-table.step) | Ø68 × 10 |
| Vise | [Jaw facing](../Examples/exchange/368-face.step) | 3 × 37 × 12 |
| Tool chest | [Drawer pull](../Examples/exchange/368-pencil-pull.step) | 124 × 4 × 3 |
| Task light | [Pivot](../Examples/exchange/368-lamp-pivot.step) | Ø20 × 14 |

The workshop book covers 20 groups including the walnut cut list. Its purchasing codes identify parts in this example. The displayed subtotal covers the priced worktop alone. Obtain quotes for the remaining purchases and estimate labor separately.

## Run it through MCP

Use the [MCP setup](mcp.md#connect-a-client) and a copy of **367**. Ask your client to use the full tool catalog. Each call below uses the current document handle. Read a fresh revision after any edit.

1. Read `maccad_design_brief` with `workshop: true`. Use [workshop presets and design briefs](workshop.md#check-a-design-through-mcp) to try smaller stock or set a budget.
2. Run [an offscreen coast test](playground.md#run-through-mcp) with `maccad_test_design` or open `maccad_physics_playground` to show the motion. Close playback before editing.
3. Call **`maccad_explore_variants`** with the following arguments.

```json
{
  "document": "<document>",
  "revision": 1,
  "parameter": "port_diameter",
  "values": [10, 12, 14, 15, 16]
}
```

4. Read each alternative’s `workshop`, `checks` and `eligible`. Optional `loadCase` takes `body`, `alloy` (aluminum, steel or titanium), `fixedAxis` (0, 1 or 2 for X, Y or Z) and a three-component `forceN` vector. Set `loadCase.divisions` from 6 to 28 to use the same resolution for every design. Check `strength.maxStressMPa` or read `strength.unavailable` for the reason a design could not be solved.
5. Reuse the latest `reviewID`, document and revision with `name` set to an eligible option. Poll `maccad_plan_status`. Call `maccad_check_buildability` with the preview’s `planId`. Then apply or cancel the plan. To combine options before staging, supply `branches` with `name`, `dimensionsFrom` and `finishesFrom` instead of a top-level name.
6. Use [Build Book export](build-books.md) to request the illustrated PDF or a manufacturing ZIP. Call `maccad_build_book` with the previous document ID and revision to check whether the exported instructions are stale.
