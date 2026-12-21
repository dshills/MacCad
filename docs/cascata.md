# Cascata · a marble machine for a small print bed

[Editable machine](../Examples/298%20Cascata%20Marble%20Machine.maccad) · [16-second film](../Examples/videos/298-cascata.mp4) · [Plate kit](../Examples/prints/298/Cascata.zip) · [More print projects](printable-examples.md)

[![Midnight blue wheel, ivory spirals, copper ramps and a brass-colored bell tower on two joined plinths](../Examples/screenshots/298-cascata.png)](../Examples/videos/298-cascata.mp4)

Turn the red crank. The three planets orbit inside the fixed ring, advancing the wheel by **one pocket per quarter-turn**. At the summit a switch sends a ball toward one of two interleaved descents. The shorter gold route and the longer ivory route reunite behind the tower.

**This is a digital prototype.** The model and exported meshes have been checked in software. Physical printing, rolling, automatic pickup and ejection remain untested. Try the fit checks below before committing to all 17 plates.

## Try the movement first

1. Open **Help → Example Gallery → 298 Cascata Marble Machine**. Recall **Planetarium** in Saved Views. Open **Model → Compound Motion…** and advance **Drive** from 0° to 90°. The 18-tooth sun turns a quarter revolution. The 54-tooth fixed ring holds the reduction at 4∶1, so the 16-pocket carrier advances 22.5°.
2. Recall **Index**. Four complete turns of the crank advance the rear hand through all sixteen divisions. The hand counts pocket positions, including empty ones. It cannot detect a marble.
3. Recall **Passage** and compare 0° with 90° of drive. Follow the red vane. Try **Race** to see the two paths and the hinged return gate. The animation coordinates the two hand controls with the drive to show their travel. On the printed assembly, move the selector and gate separately. The film shows the mechanism alone.
4. Close motion and open **Parameters**. Set `grip_reach` from **21 mm** to **26 mm**. The grip and its arbor extend 5 mm toward you. The crank radius stays at 25 mm. Regenerate the plate plan after changing dimensions.

| Read the index | Choose a route |
| --- | --- |
| [![The rear hand points to zero on a stencil dial from 0 to 15](../Examples/screenshots/298-index.png)](../Examples/screenshots/298-index.png) | [![Red diverter tongue between the gold and ivory lanes at the summit](../Examples/screenshots/298-passage.png)](../Examples/screenshots/298-passage.png) |

## Check the kit before printing

The [Cascata ZIP](../Examples/prints/298/Cascata.zip) contains 17 numbered 3MF plates, an illustrated **Assembly.html** map and **Print-plan.json**. Unzip it, open the map locally and look up parts by name. Use a slicer to inspect each plate at 100% in millimeters. Keep both the orientation and the spacing under review if the slicer changes them. All 162 pieces individually fit the 170 mm usable box on a 180 mm printer with 5 mm side margins. The finished base spans 296 × 146 mm.

[![Plate 13 with two spiral sections, the Summit bell, three gears and the fore rail](screenshots/cascata-plate.png)](screenshots/cascata-plate.png)

Plate 13 on the **Bambu Lab A1 mini** profile mixes two spiral sections with three gears. Check their very different bed contact areas before choosing adhesion settings. The kit assumes a 0.4 mm nozzle, 0.2 mm layers and PLA. Across all plates the geometric estimate spans approximately **763–1,307 g** for 15–100% core fill and a two-nozzle skin. Add supports, brims and waste separately.

- **Additional supplies** include one smooth 10 mm ball for initial trials and adhesive compatible with the chosen filament. Keep printed parts grouped by name and mark the bottom of each half-turn while it is still on the bed.
- **Start with fits.** Test a 6 mm shaft in a 6.8 mm bore for the planet journals and in a 7 mm bore for the hand shaft. Check a 3 mm selector pin in a 3.8 mm bore. Use a printer-specific gauge first. Nominally matching diameters are bonded seats. Fit and ream these before assembly. Keep adhesive out of all running surfaces.
- **Inspect the ramps.** The channels open upward in the kit. Their inclined bases have very little initial contact and need support planning. Review the underside of every bend and half-turn, and dry-fit a pair of supported sections before printing the rest. Smooth seams and remove burrs from both lanes.
- **Inspect thin details.** Check the stencil bridges, gear tooth tips, selector, dial strokes and the tapered ends of the arch saddles in layer preview. A wall warning near an edge can be local to a taper. Check that your slicer keeps a continuous wall there. Review support contact on the cheeks and bearing holes.

## Assemble in modules

[![Separated crank, gears, lift cheeks, bridge piers, tower and half-turns](../Examples/screenshots/298-exploded.png)](../Examples/screenshots/298-exploded.png)

Recall **Exploded** and scrub the explosion back toward zero for alignment. Face the crank. Left and right refer to this view. The base seam is X = 0, the wheel plane Y = 0, and the underside Z = 0. Negative Y faces you. Measurements below are millimeters.

1. **Plinths.** Stack Lower deck, Gilt seam and Upper deck on each side. Align the seam and level both decks before attaching the plaque. The top surface is at Z = 9. Leave the halves separable while fitting the two bridges.
2. **Lift.** Position the axle at X = −74, Z = 91. The 5 mm cheeks seat in the gold pads, centered at Y = ±12.1. Face the single upper opening forward and the lower one backward. Fit the cream sleeve through the pocket wheel. Its tapered buckets widen toward the front. Keep 0.6 mm between each rotating face and the neighboring cheek.
3. **Planetary train.** Fit the three pins in the blind holes on the wheel. Each gets an 18-tooth planet and red retainer. Check that the planets spin freely. Seat the 54-tooth annulus in the front cheek and test the 18-tooth sun on its shaft before fixing the crank, spacer, arbor and grip. Hold the annulus stationary and turn by hand. Stop if a tooth binds.
4. **Index.** Fit the dark backing and stencil face to the rear cheek, zero upward. Fit the thrust plate and red hand to the rotating sleeve. Align the hand with zero while a pocket is at the top. The gold stop on the inner shaft must turn independently of the hand.
5. **Tower and saddles.** Center the tower at X = 74, Y = 0. Build the fluted column, then the lantern and dome. The near and far arches run between posts at Y = ±20 and ±66. The eastern posts stand at X = 94.5 and 140. Test the tracks on the saddles before bonding. Keep the two radii concentric.
6. **Twin descents.** Begin at the bottom with **Grand spiral 3** and **Sprint spiral 3**. Work upward through 2 to 1. Each half-turn descends 22 mm. The running surfaces at successive seams are Z = 120, 98, 76 and 54. The outer Grand route has a 53 mm center radius. Sprint has a 33 mm radius. Both have 14 mm clear channels. Align the floors flush across each joint.
7. **Bridges.** Fit the high arcade under the front run and the low arcade behind. In the direction of travel, fit Summit bend → bell → bridge and Return bridge → bell → bend. Dry-fit the tower and lift ends together before attaching the trim. Check the upper mouth at Z = 141.7 and the return floor at Z = 24.
8. **Controls.** Bond the fixed blue splitter between the lanes. Assemble the switch pin, moving red vane, knob and button so the vane can pivot freely. Mount the red return gate between its two blue piers. Turn its key to raise it before testing either lane.

Try one ball on each open track with the machine stationary. Then align a pocket with the lower opening, admit a single ball, and slowly advance two crank turns to the upper port. Check transfer and release by hand before attempting repeated cycles.

## What the checks cover

The original design passed a solid-interference check for 13,041 pairs at home. Eleven additional crank angles each checked 3,996 pairs involving moving parts. The standard per-body STL export verified 162 meshes with 86,860 triangles.

For each route, the verifier probes 996 candidate ball centers against the exported triangle surfaces, with the return gate open and the selector set for that lane. The closest sampled surface was 5.687 mm from a center. These discrete checks cover the two ports and the ramps. They leave continuous rolling contact, bounce, friction, pickup timing and manufacturing variation open for physical testing.

Reproduce the checks from the repository root against a development build. The script uses an isolated MCP client and disposable document copies.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-cascata.py --poses --export
```
