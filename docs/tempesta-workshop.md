# Tempesta at the workbench

[MacCad](../README.md) · [Print Studio](print-studio.md) · [Shop drawings](shop-drawings.md) · [MCP verification](#run-the-workshop-through-mcp)

Make a rocker that lifts a wheel, machine a lever profile or fit a sliding cradle around a phone. Open a copy in **Help → Example Gallery**. Each project has a **Bench** view and uses millimetres.

**These are tabletop studies only.** Keep all three off vehicles. The lever is a nonfunctional machining sample. No braking, road loads or device retention have been tested. The models and print plates were checked in software. Physical fit still needs a trial on your equipment.

## Suspension demonstrator

[![Red rocker with a spoked wheel and two gold return posts](../Examples/screenshots/363-tempesta.png)](../Examples/363%20Tempesta%20Suspension%20Demonstrator.maccad)

[363 · Editable assembly](../Examples/363%20Tempesta%20Suspension%20Demonstrator.maccad) · [Assembly sheets](../Examples/drawings/363-tempesta.pdf) · [Exploded layout](../Examples/drawings/363-parts.pdf)

Choose **Run Compound Motion**. Pause at cycle phase **150°**. The **Bump travel** joint has moved the arm 16°, raising the axle about 19.3 mm on its 70 mm radius. The short gold post follows a slot in the tower. The animation drives the arm directly. It does not predict spring force or wheel spin.

Close playback. In **Model → Parameters…**, change `rim_drill` from **3.3 to 4 mm**. All eight rim holes grow around the same axle. Undo to return to the supplied plates.

### Print and assemble

Download each 3MF at the original scale. The bed is 180 × 180 mm with a 5 mm margin. In your slicer, keep the parts on the supplied faces and review the first layer.

| Plate | Contents | Suggested colour |
| --- | --- | --- |
| [Plinth](../Examples/prints/363/Plinth.3mf) | 158 × 74 × 6 base | Graphite |
| [Frame](../Examples/prints/363/Frame.3mf) | 8 thick tower and 9 thick swingarm | Slate and red |
| [Wheel](../Examples/prints/363/Wheel.3mf) | Ø64 × 12 wheel | Graphite |
| [Anchors](../Examples/prints/363/Anchors.3mf) | 5 and 15 long posts, flange down | Gold |

Gather four M4 × 30 socket-head screws, four M4 locknuts and **nine** M4 flat washers (Ø8 × 0.8). The printed bolt holes are Ø4.5. Check the shortest stack against your hardware and make sure each nut engages its locking insert. The model represents the screw threads by smooth cylinders.

1. Dry-fit the two 20 × 8 tabs in the plinth’s 20.4 × 8.4 sockets. The slot in the tower sits on the right when the wheel faces you. Secure the tower square to the base with an adhesive compatible with your print material.
2. Assemble each row below from front to rear. Use the 15 mm post at the bottom and the 5 mm post on the moving arm. Both wide flanges face the screw heads.
3. Leave enough freedom at the pivot and guide for the arm to move without binding. Check that the wheel clears the base and rotates by hand. Press the left end of the rocker to raise it.
4. For a light return, fit a thin elastic loop behind the gold flanges. The post spacing changes from 26 to about 34 mm. Start with little tension and remove the loop if it rubs or pulls the tower loose. The loop is optional and omitted from the CAD assembly.

| Screw | Stack between screw head and locknut |
| --- | --- |
| Lower | Long post → tower → washer |
| Pivot | Washer → swingarm → washer → tower → washer |
| Guide | Short post → swingarm → washer → curved slot in tower → washer |
| Axle | Washer → wheel → washer → swingarm → washer |

## Brake lever

[![Anodized-red bench sample with five through holes and a shallow milled recess](../Examples/screenshots/364-tempesta.png)](../Examples/364%20Tempesta%20Brake%20Lever.maccad)

[364 · Editable model](../Examples/364%20Tempesta%20Brake%20Lever.maccad) · [Drawing and hole map](../Examples/drawings/364-tempesta.pdf) · [STEP solid](../Examples/exchange/364-tempesta.step)

This exercise teaches hole placement and pocket machining. Use **Bench lever** as a profile sample only. It has no actuation interface and must never be used as a brake.

Select **Bench lever** and open **Drawing → Shop Drawing…**. Check the second sheet. Change `pivot_bore` from **6.4 to 8 mm** in **Model → Parameters…** and reopen the drawing. Tag **H05** changes diameter at the same X14, Y32 location. The supplied STEP and PDF use 6.4 mm.

### Read the machining plan

Use one flat blank, for example 170 × 60 × 8 aluminium. The finished envelope is 156 × 46 × 8. Use the lower-left corner of the **finished top-view envelope** as X0 Y0. If you center the outline on this blank, add 7 mm in each direction for coordinates from the blank corner.

| Hole | X | Y | Through diameter |
| --- | ---: | ---: | ---: |
| H05 · Pivot | 14 | 32 | 6.4 |
| H01 · Inner relief | 36 | 33 | 10 |
| H02 · Middle relief | 53 | 32 | 8.5 |
| H03 · Outer relief | 68 | 29 | 7 |
| H04 · End eye | 147 | 9 | 6 |

The shallow recess is **5 mm wide and 2 mm deep** from the top. Its semicircular ends are centered at **(85, 23.5)** and **(117, 12.5)** in the same drawing datum. The editable outline uses straight segments sampled along the curves. Use the STEP perimeter for the contour. Leave stock for workholding, machine the internal features first, then finish the outline and deburr. The STEP file contains geometry only. Choose workholding, tools and cutting conditions for your own setup.

## Phone mount

[![An open-ended desk mount with two sliding red jaws](../Examples/screenshots/365-tempesta.png)](../Examples/365%20Tempesta%20Phone%20Mount.maccad)

[365 · Editable assembly](../Examples/365%20Tempesta%20Phone%20Mount.maccad) · [Assembly sheets](../Examples/drawings/365-tempesta.pdf) · [Exploded layout](../Examples/drawings/365-parts.pdf) · [Deck 3MF](../Examples/prints/365/Deck.3mf) · [Jaws 3MF](../Examples/prints/365/Jaws.3mf)

Change `jaw_gap` from **80 to 88 mm**. Each jaw, its bores and its two fasteners move outward by 4 mm. The slots and the deck stay fixed. Recall **Parts** to see how the screws enter from below.

### Fit the jaws

Print the 150 × 146 deck feet up and both jaws lip down as supplied. Gather four M4 × 30 socket-head screws, four M4 locknuts and eight flat washers (Ø8 × 0.8).

1. Place the deck feet down on a level bench. Put both lips toward the center. Pass each screw through a washer, deck slot and jaw. Add the upper washer and locknut. Leave the jaws free to slide.
2. Start with a cardboard gauge the size of the cased phone. The lips extend 4 mm inward, with 13 mm from deck to lip. Allow clearance for pads, side buttons, camera bumps and print variation.
3. Center the gauge with a loose sliding fit. Tighten the hardware against the deck and jaws, then slide the gauge out through an open end. Recheck the clearance before trying a phone. The open ends allow cables through and will also let a device slide out if tilted.

## Run the workshop through MCP

The [verification script](../Scripts/verify-tempesta-workshop.py) uses a private headless MacCad session. From the checkout with a current Debug build, choose a **new** output directory.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-tempesta-workshop.py --out .build/workshop-export
```

It recalls each view, exports the original drawings, print plates and STEP solid, then performs the edits above on disposable copies. It checks both jaw positions, the lever’s hole table and STEP round trip, and three discrete suspension poses. The motion checks sample positions and do not certify the entire path.

To make a changed plate, call [Print Studio through MCP](mcp.md#plan-a-print-in-print-studio) with only the printed bodies selected. Keep the purchased hardware out of the build. The [generator](../Scripts/tempesta_workshop.py) can recreate all three packages in a new folder.
