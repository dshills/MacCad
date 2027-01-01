# Scatto · A hand-cranked planetary gearbox

[Open model 392](../Examples/392%20Scatto%20Planetary%20Gearbox.maccad) · [Python recipe](../Examples/scripts/392-scatto.py) · [Print Reliability](print-reliability.md) · [Print Studio](print-studio.md)

![Scatto in MacCad Photo Studio with the crank, three planets and fixed ring](../Examples/screenshots/392-scatto.png)

Make a 136 mm gearbox with 22 printed parts. Hold the housing still and turn the crank. Three planets roll inside the dark ring. Their journals carry the blue spider around the sun. The spider turns a square socket that accepts either a square-ended shaft or a round, cross-drilled one.

## Try both reductions

1. Open **Help → Example Gallery → 392** and save a copy. Recall **Planetary** and choose **Model → Compound Motion…**. Set **Drive** to 140°. The output turns 35°. Close playback.
2. Choose **Model → Script Studio…** and preview the recipe. Set **Gear cassette** to **3.5:1 · sprint**, **Output position** to **Retracted** and **Output tip** to **Round cross-drilled**. Preview again, then apply. Recall **Output**. The tip now sits 14 mm closer to the gearbox.
3. Repeat the 140° motion. The output turns 40°. Choose **Undo** to return to the original train. The mechanism changes ratio by exchanging parts, so print a matching carrier and gear pack for each ratio.

| Cassette | Ring / sun / planet teeth | Module | Journal circle | Crank turns per output turn |
| --- | --- | ---: | ---: | ---: |
| Touring | 54 / 18 / 18 | 2 mm | 72 mm | 4 |
| Sprint | 60 / 24 / 18 | 1.8 mm | 75.6 mm | 3.5 |

For a stationary ring, divide the ring tooth count by the sun tooth count and add one. Both sets use a 108 mm ring pitch diameter. The crank drives the sun through a square tenon. The top plate captures the gears while the output barrel flange sits in the rear counterbore.

## Tune a journal before committing to the whole kit

Select **Planet 1** and **Carrier**. The 10 mm bore around a 9 mm journal leaves 0.50 mm per side. In Script Studio change **Planet pin diameter** to **9.02** and recompute the clearance. It falls to 0.49 mm. At **9.20** it falls to 0.40 mm. Check your own [calibration measurements](print-studio.md#calibrate-a-printer-and-filament) before adopting a change.

Watch which surfaces are closest. The planet’s lower face sits 0.55 mm above the carrier web. A pin thinner than 8.90 mm gives more than 0.55 mm of radial clearance, so the web becomes the limiting gap. Use half the difference between the measured bore and pin diameters for a radial fit study in that case.

The **Tooth thinning** control changes each gear's tooth thickness at its pitch circle as a percentage of module. At 24%, the touring gears lose 0.48 mm there. **Output slide per side** adjusts the square opening in the barrel. **Nut radial clearance** adjusts the grip dial’s modeled trapezoidal thread. These three controls affect different interfaces. A good journal fit says little about the thread.

## Print the touring set

These seven 3MF files contain the original geometry, with bed placement on a 180 mm square plate. Each file is a separate job. If you edited a part, regenerate its plate from the current model. Use a slicer to choose filament, support, brim, speed and other settings. The display colors help identify components.

| Plate | Parts and orientation |
| --- | --- |
| [Cassette](../Examples/prints/392/Cassette.3mf) | Ring, Sun and all three planets. Use **Print in place**, +Z up. Keep this five-body group together. Avoid support or a shared brim between the teeth. |
| [Frame](../Examples/prints/392/Frame.3mf) | Rear frame with the shallow counterbore facing upward. |
| [Drive](../Examples/prints/392/Drive.3mf) | Carrier, output barrel, grip, grip post and tension dial. The carrier sits flat with its journals up. |
| [Keeper](../Examples/prints/392/Keeper.3mf) | Top plate and hub button face down. |
| [Handle](../Examples/prints/392/Handle.3mf) | Inverted crank arm and six latches with their heads on the bed. |
| [Output](../Examples/prints/392/Output.3mf) | Square tip down. Inspect the cross holes and shoulder. |
| [Key](../Examples/prints/392/Key.3mf) | Index pin standing on its broad head, −X up. Check adhesion. |

Print Studio flagged overhangs on the keeper plate’s button, handle, latches, drive components and output. It also detected narrow samples at the thread edges of the post and dial. Inspect those layers and try the threaded pair and a latch before printing the whole set. Support trapped inside a thread or spring slit can immobilize it.

## Assemble from the rear

![Exploded Scatto showing the two frame plates, gear pack, removable crank and sliding shaft](../Examples/screenshots/392-scatto-exploded.png)

1. Seat the barrel in the rear frame from the inside. The flange nests in the recess. Lower the carrier onto the square tang, journals upward.
2. Free the five gears carefully. Align the ring holes with the rear frame. Mesh the sun and planets and fit the three planet bores over the carrier journals. The six small holes around each planet bore are reliefs.
3. Set the keeper on the ring. Align its six fastener holes and insert the split latches, checking that their tails clear the back. Pinch the tails for removal.
4. Slide the output shaft into the barrel from behind. Align one of the two index holes and insert the removable key. Support the shaft while changing positions.
5. Insert the threaded post from under the crank with its square head in the recess. Slide on the grip and turn the dial onto the 12 × 3 mm thread. Leave room for the grip to turn freely. Seat the small button on the center boss.
6. Insert the crank through the keeper into the sun. Hold the housing with the crank upward and turn by hand. The crank and index pin are removable slip fits. Stop if the gears bind.

This is an untested physical prototype intended for unloaded hand demonstration. The model prescribes motion. It does not calculate friction, latch deflection, allowable torque or service life.

## Reproduce the checks through MCP

Use the [Python API](python-api.md) or [Script Studio via MCP](mcp.md). The [verification script](../Scripts/scatto.py) opens a disposable document, measures the journals, changes the cassette and shaft, checks Undo and rebuilds both 140° poses as solids. Each configuration passed all 231 body pairs at rest and at the sampled pose. The checks do not cover every angle. The plate audit reads the exported 3MF meshes and verifies manifold edges, orientations, bed bounds and gear placement.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/scatto.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app --verify
```

To export the default kit again, add `--plates` followed by a new directory path. The stored plates and model stay unchanged.
