# Digital Factory

[All examples](../README.md) · [Digital Factory guide](../../docs/digital-factory.md)

For 347–353, open a copy, recall the named view and choose **Model → Digital Factory…**. **Done** restores the original stock.

### 347 Three Jaw Centering Chuck

[![Three Jaw Centering Chuck](../thumbnails/347.jpg)](../screenshots/347-three-jaw-centering-chuck.png)

[Open Three Jaw Centering Chuck](../347%20Three%20Jaw%20Centering%20Chuck.maccad) · **Center**

Change the blank diameter from 60 to 56 mm. At Clamp, all three jaws travel 12 mm instead of 10 mm.

### 348 Adaptive Milling Vise

[![Adaptive Milling Vise](../thumbnails/348.jpg)](../screenshots/348-adaptive-milling-vise.png)

[Open Adaptive Milling Vise](../348%20Adaptive%20Milling%20Vise.maccad) · **Vise**

Change stock depth from 80 to 72 mm. Apply and check that both jaws travel 16 mm at Clamp.

### 349 Progressive Pocket Milling

[![Progressive Pocket Milling](../thumbnails/349.jpg)](../screenshots/349-progressive-pocket-milling.png)

[Open Progressive Pocket Milling](../349%20Progressive%20Pocket%20Milling.maccad) · **Pocket**

Scrub through Rough 3 to see the full pocket. Advance through Drill 4 and look for four through holes.

### 350 Twin Spindle Transfer

[![Twin Spindle Transfer](../thumbnails/350.jpg)](../screenshots/350-twin-spindle-transfer.png)

[Open Twin Spindle Transfer](../350%20Twin%20Spindle%20Transfer.maccad) · **Transfer**

Advance past the spindle handoff, then scrub backward. The stock should stay in place as its carrier changes.

### 351 Automatic Inspection Gauge

[![Automatic Inspection Gauge](../thumbnails/351.jpg)](../screenshots/351-automatic-inspection-gauge.png)

[Open Automatic Inspection Gauge](../351%20Automatic%20Inspection%20Gauge.maccad) · **Probe**

Run the study. Check all six probe readings, then reduce stock diameter to 59 mm to move the side readings out of tolerance.

### 352 Argento Lens Barrel

[![Argento Lens Barrel](../thumbnails/352.jpg)](../screenshots/352-argento-lens-barrel.png)

[Open Argento Lens Barrel](../352%20Argento%20Lens%20Barrel.maccad) · **Counterspindle**

Step through **Sub clamp** and **Finish**. Look for 5.5 mm of jaw contact on the plain land between the groove and thread in **Study**.

### 353 Vettore Twin Spindle Turn Mill

[![Vettore Twin Spindle Turn Mill](../thumbnails/353.jpg)](../screenshots/353-vettore-twin-spindle-turn-mill.png)

[Open Vettore Twin Spindle Turn Mill](../353%20Vettore%20Twin%20Spindle%20Turn%20Mill.maccad) · **Vettore**

Run **Study**. Disable **Tube inside diameter** in the stock draft and compare again. Bore loses its pilot opening. Restore the 46 mm inside diameter.

### 354 Argento Close Focus Shade

[![Argento with the machined shade](../thumbnails/354.jpg)](../screenshots/354-argento-close-focus-shade.png)

[Open Argento Close Focus Shade](../354%20Argento%20Close%20Focus%20Shade.maccad) · [Axial fit](../screenshots/354-axial-fit.png) · [Part and setup sheets](../drawings/354-argento-shade.pdf) · [Vettore stock STL](../drawings/354-argento-shade.stl)

Recall **Axial fit** and set `shade_lift` to 1 mm. In **Measure → Interference**, check **Shade barrel** against **Shade pilot**. The shoulder is clear and 5 mm of the pilot remains inside the bore. Change `pilot_diameter` from 47.90 to 47.80 mm. Radial clearance changes from 0.05 to 0.10 mm. Restore both original values, then run **Compound Motion**. The shade follows the focusing cell through 6 mm of travel.

The editable camera represents the thread with annular grooves. The stock STL carries the helix. [Follow the part from turning through inspection](../../docs/digital-factory.md#make-the-argento-shade).
