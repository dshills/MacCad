# Nine projects for the print bench

[Examples](../Examples/README.md) · [Model and inspect](solid-modeling.md#run-manufacturing-checks) · [3MF export](inspection-and-exchange.md#arrange-parts-on-one-build-plate) · [MCP](mcp.md#export-verified-stl-files)

Build a desktop organizer in four colors, try a mechanical puzzle or watch the planets orbit inside a herringbone ring. Each project has editable solids, named dimensions and a saved motion study.

[![Fiore with six shutters around a fluted box](../Examples/screenshots/302-fiore.png)](../Examples/302%20Fiore%20Iris%20Box.maccad)

## Start on a small bed

1. Open a copy in **Help → Example Gallery**. Recall the view named after the project for the photograph, or **Details** to look down at the mechanism.
2. Choose **Model → Compound Motion…** and drag **Drive**. For Fiore, try **150°**. The six petals turn outward by 34° each. The drive shows their coordinated positions. On the printed box you turn each petal by hand.
3. Close the motion preview. In **Parameters**, make one edit from the table and rebuild. Check the changed dimensions before exporting.
4. Start with a **180 × 180 × 180 mm** build volume and a **5 mm** margin. Export separate parts for assembly. **Only Orbita** needs a group kept together. Its five gears must stay in their modeled positions relative to each other.
5. In the slicer, confirm the faces touching the bed, hardware access, unsupported spans and any extra space for a brim. Try a short fit coupon on the same machine and filament before committing to the whole build.

These are prototype designs. MacCad verified the original meshes and tested selected motion poses. No physical prints or hardware fits have been verified. Purchased hardware is omitted from the models and plate files. Colors identify parts and can be mapped to any available filament.

| Project | Change in mm | Look for |
| --- | --- | --- |
| [299 Scalo](../Examples/299%20Scalo%20Phone%20Stand.maccad) | `foot_thickness` 6 → 8 | A deeper foot under the original pivot |
| [300 Banco](../Examples/300%20Banco%20Tool%20Organizer.maccad) | `low_cup_height` 43.7 → 55 | The cyan liner nearly reaches the yellow rim |
| [301 Maglia](../Examples/301%20Maglia%20Cable%20Chain.maccad) | `link_height` 30 → 34 | All six top straps rise by 4 |
| [302 Fiore](../Examples/302%20Fiore%20Iris%20Box.maccad) | `floor_thickness` 4 → 12 | The depth drops from 35 to 27 |
| [303 Orbita](../Examples/303%20Orbita%20Planetary%20Gearbox.maccad) | `hub_height` 5 → 7 | The carrier and all three arms thicken together |
| [304 Segreto](../Examples/304%20Segreto%20Puzzle%20Box.maccad) | `cap_thickness` 6 → 9 | The indexed lid thickens above the lock |
| [305 Fabbro](../Examples/305%20Fabbro%20Bench%20Vise.maccad) | `bed_thickness` 7 → 8 | The bench bed grows toward the slider |
| [306 Luce](../Examples/306%20Luce%20Folding%20Lamp.maccad) | `base_thickness` 12 → 14 | A deeper ballast tray |
| [307 Rosone](../Examples/307%20Rosone%20Clock.maccad) | `index_height` 6 → 7 | All twelve hour batons rise together by 1 |

## Download the plates

Each link is one 3MF plate exported from Print Studio at the original dimensions, with a 5 mm margin and 3 mm between packed footprints. The screening profile used a 0.4 mm nozzle and 0.2 mm layers. Each mesh is watertight and sits on the plate. These files contain part geometry and transforms. Set material, support, speed and other printer settings in your slicer.

| Model | 3MF plates | Before slicing |
| --- | --- | --- |
| Scalo | [Foot](../Examples/prints/299/foot.3mf) · [Cradle and right wheel](../Examples/prints/299/cradle.3mf) · [Left wheel](../Examples/prints/299/wheel.3mf) | Check the roofs of the pivot holes, cooling slots and cable recess. |
| Banco | [Tray](../Examples/prints/300/tray.3mf) · [Cups](../Examples/prints/300/cups.3mf) | Keep the hex wells and cups facing up. |
| Maglia | [Links](../Examples/prints/301/links.3mf) | Support the raised eyes. Leave access for support removal inside the channel. |
| Fiore | [Pot](../Examples/prints/302/pot.3mf) · [Leaves](../Examples/prints/302/leaves.3mf) | Inspect the six truncated tips in the first layer. |
| Orbita | [Gears together](../Examples/prints/303/gears.3mf) · [Carrier](../Examples/prints/303/carrier.3mf) | Preserve relative gear positions. Keep supports out of tooth gaps. |
| Segreto | [Lock](../Examples/prints/304/lock.3mf) · [Plug](../Examples/prints/304/plug.3mf) | Inspect the lid recesses and support the projecting key. |
| Fabbro | [Bed](../Examples/prints/305/bed.3mf) · [Moving jaw](../Examples/prints/305/jaw.3mf) · [Wheel](../Examples/prints/305/wheel.3mf) | Check bore ceilings on the frame and the rounded edges of the jaw. |
| Luce | [Base](../Examples/prints/306/lamp-1.3mf) · [Arms](../Examples/prints/306/arms.3mf) · [Head](../Examples/prints/306/lamp-2.3mf) | Review the yoke bores and support the head hinge. |
| Rosone | [Dial](../Examples/prints/307/dial.3mf) · [Hands and markers](../Examples/prints/307/hands.3mf) | Check first-layer adhesion of the twelve narrow markers. |

## Build notes

### Scalo · adjustable phone stand

Print the foot upright. Lay the cradle on one end with the pivot hole vertical. Print the knobs with the nut pockets up. Place the cradle between the cheeks, insert an M4 threaded rod through both wheels and the cradle, and fit M4 nuts in the outer sockets. Allow for washers and trim the rod to suit the assembled width of 96 mm. Loosen, tilt and retighten. The 12 mm shelf leaves a center gap for a charging lead. Check the case thickness and balance with a dummy weight first.

### Banco · modular tool organizer

Print the tray and three cups open side up. Slip the cups into their sockets, shortest at left. The gap is 0.5 mm per side. The front rack has 15 hexagonal wells about 7 mm across flats for quarter-inch bits. The adjacent dish catches loose hardware. At 150° the middle cup lifts 35 mm.

### Maglia · cable carrier

Alternate the navy and cyan links. Offer the narrow link between the two straps of the wider one, then fit separate short M3 pivots from the top and bottom of each joint. Five joints take ten pivots. Allow for an 8.6 mm lap plus retention on each pivot. Keep hardware clear of the cable channel. Print on a rib side or support the raised eyes. Try one pair before repeating. At 150° the last link turns 50° relative to its initial pose.

### Fiore · mechanical iris box

Place the pot upright and the six leaves flat. The scoop in each leaf serves as a finger slot. Align the circular bores over the six 2.7 mm pilots. Fit six pivot screws suitable for the printed pilot, for example M3 after tapping, with thin washers. Allow for 3.5 mm leaves, 0.5 mm spacing and pilots 15 mm deep. Leave each leaf free to turn. Open the shutters in small alternating steps.

### Orbita · print-in-place planetary gear pack

[![Coral sun, gold planets and cyan carrier](../Examples/screenshots/303-orbita.png)](../Examples/303%20Orbita%20Planetary%20Gearbox.maccad)

**Keep Ring, Sun, Planet 1, Planet 2 and Planet 3 together.** Use one **As assembled** 3MF for these five bodies. Translate the group as a unit to center it on the bed. Keep the common lower face down. Disable individual auto-arrangement. Inspect the first layer and tooth gaps before printing. Internal support or a shared brim can trap the teeth.

Print **Carrier** separately, upside down with the three pins pointing up. Free the gears and place the pins in the planet bores. The carrier lifts off for inspection. Test horizontally on a flat surface, holding the ring still. Turn the sun four revolutions for one turn of the carrier. The opposing 20° chevrons on the sun and planets are intended to resist axial separation.

The planet bores are 10 mm. The default `axle_diameter` of 9 mm leaves **0.5 mm radial clearance**. Try 9.2 mm for 0.4 mm clearance. At four sampled carrier angles from 1.5° to 6°, the nominal solid gap between Planet 1 and either mating gear stayed above 0.43 mm. These samples cannot predict shrinkage, first-layer spread or contact under load.

### Segreto · combination puzzle

Print the guide and three dials upright. Put the plug on its top face and check support under the projecting key. Stack coral, ivory and yellow wheels in order on the guide. Before fitting the plug, align the inside gates with the vertical keyway. Seat the plug and turn the wheels to hide the gates. The large scallop on each wheel marks zero. From the saved pose, turn the bottom wheel clockwise two marks, the middle five and the top nine, viewed from above. At 150° the gates align. Scrub to 180° to lift the plug. Use as a puzzle only.

### Fabbro · desktop vise

Print the frame upright and the moving jaw with the hex pocket facing up. Put the wheel flat with its hex socket up. Use two 6 mm smooth rods across the 140 mm frame, an M8 × 1.25 fully threaded screw, a standard hex nut in the moving jaw and a screw head seated in the wheel. Check the 13.5 mm hex sockets against your hardware. Fit the wheel against the thrust bridge with washers and provide axial retention inside the bridge. Secure the guide rods at the ends. The 38 mm stroke takes 30.4 turns. This is a light positioning model. Keep it away from powered machine tools and high clamping loads.

### Luce · folding lamp

Lay the arms on their broad sides. Print the base upright and support the hinge on the puck carrier. Install three M5 friction pivots with washers at the base, elbow and head. The seat accepts a removable battery-powered light up to 50 mm across with a 44 mm lens opening. Test the joint friction, add ballast and secure the puck before tilting the head. The model contains no wiring, electronics or heat management.

### Rosone · ornamental clock

Lay the disc, hour batons and hands flat with the hand hubs facing up. Seat the batons flush at the back and secure them with a small amount of adhesive. Gold marks the quarters. Mount a battery quartz movement behind the disc. The three round seat diameters are independently adjustable in **Parameters**.

| Parameter | Starting diameter |
| --- | --- |
| `movement_bore` | 8.6 mm |
| `hour_bore` | 5.7 mm |
| `minute_bore` | 3.8 mm |

Measure the kit first. Choose a shaft long enough for the 3.5 mm dial, its retaining hardware and two 2.1 mm hubs. For keyed or non-round stems use the movement's own hands or remodel the sockets. Fit the shorter hand first. At 30° of drive, the minute hand has made one revolution and the hour hand has moved one hour. Test a complete turn for rubbing before mounting the clock.

## Rebuild and check through MCP

Use the [MCP guide](mcp.md#connect-a-client) to open a copy. Ask the agent to recall **Details**, show Fiore at 150° through `maccad_compound_motion`, then export a Studio PNG. Close the preview and increase `floor_thickness` to 12 mm. Compare the capacity and inspect the [3MF export](mcp.md#export-a-3mf-assembly).

For development, [printable_plates.py](../Scripts/printable_plates.py) regenerates these plates with the Print Studio MCP tool. It reopens every 3MF and checks part identities, mesh edges, transformed bounds, group alignment and bed spacing. Run with `--audit` to check existing plates without launching MacCad. [printable.py](../Scripts/printable.py) generates the editable packages in a new directory. [printable_verify.py](../Scripts/printable_verify.py) opens disposable copies, changes a parameter and saves and reopens each project. Add `--meshes` to inspect shell contacts and export original-position 3MF files, and `--poses` to check selected poses using the solid kernel. These checks cover the geometry at the sampled positions. They do not simulate a printer.
