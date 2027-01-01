# Five projects for your print bench

[Print Studio](print-studio.md) · [Print Reliability](print-reliability.md) · [Scatto](scatto.md) · [All five models and Python sources](../Examples/collections/printing.md#387-intelligent-calibration-plate)

Start with the gauge, then use those readings to study a moving fit. Open a copy from **Help → Example Gallery**. Choose **Model → Script Studio… → Preview** to change a dimension. Each 3MF below contains the original geometry. Export fresh plates in Print Studio after an edit.

The seven plates use a 180 mm bed with 5 mm margins. Keep the groups in 387 and 389 together in the slicer. Set your own material, layer height, supports and temperatures. These are digital prototypes awaiting physical trials.

## 387 · Intelligent Calibration Plate

[Open the model](../Examples/387%20Intelligent%20Calibration%20Plate.maccad) · [Print the gauge](../Examples/prints/387/calibration-1.3mf)

![The marked bore ladder, master pin, square frame, pitch bar and wall steps](../Examples/screenshots/387-calibration.png)

Keep **+Z** up with the blue bore block in front. Use the same slicer settings as the intended parts. Let the pieces cool.

1. Measure the green frame across the flat faces above the foot. One dot marks the X edge and two dots the Y edge. The outside dimensions are 40 × 40 × 20 mm. For each axis enter `100 × (measured / nominal − 1)` percent. For example, 39.92 mm on X gives −0.2%.
2. Measure X again across the first layer. Record half of any excess over the higher wall as spread per side. Inspect the step walls from 0.8 through 2.4 mm in 0.4 mm increments. The edge marks along the bar are 5 mm apart.
3. Measure the orange pin shaft and the middle bore along X. Their nominal diameters are 10.00 and 10.30 mm. For each, record the residual error in mm as `measured − nominal × (1 + X percent / 100)`. Keep both observations from one plate in the same row of the [printer fingerprint](print-reliability.md).
4. Try all five bores. One to five bars identify diameters of 10.10 through 10.50 mm. Changing **Center bore allowance** from 0.30 to 0.50 adds 0.20 mm across each bore and leaves the pin unchanged.

## 388 · Miniature Bench Vise

[Open the model](../Examples/388%20Miniature%20Bench%20Vise.maccad) · [Print the bed, jaw and wheel](../Examples/prints/388/vise-1.3mf)

![Miniature vise with a guided moving jaw and a scalloped wheel](../Examples/screenshots/388-vise.png)

Use a fully threaded M8 × 55 hex bolt, 1.25 mm pitch, and a matching nut with 13 mm flats. Their simplified envelopes appear in MacCad only. Check support under the traveling jaw wings and through the bridge. Seat the nut on the jaw side of the bridge. Put the bolt through the wheel, engage the hex head, then thread it through the bridge toward the moving jaw. Five turns advance 6.25 mm. Back off the wheel and slide the loose jaw back by hand. Use this as a positioning demonstration only.

Study the **Bed** and **Traveling jaw** along Y. Specify a 46 mm mate and **0.30 mm** per side. Increasing **Rail clearance per side** to 0.50 moves the guides 0.40 mm farther apart.

## 389 · Print-in-Place Ratchet

[Open the model](../Examples/389%20Print-in-Place%20Ratchet.maccad) · [Print the captive pair](../Examples/prints/389/ratchet-1.3mf)

![A twelve-tooth wheel retained inside a flexible pawl frame](../Examples/screenshots/389-ratchet.png)

Keep the wheel inside the frame. Inspect the section in the slicer for support inside the opposed slopes, under the pawl and across the leaf recess. Clear the first layer before attempting to turn the wheel by hand. The compound motion shows a drive stroke. Pawl flexure during return needs a physical check. This is a mechanism study with no torque rating.

Increase **Race radial gap** from 0.50 to 0.65 mm. Compare the exploded **Captive race** view. The perpendicular gap on each slope is smaller than the radial gap. Specify the radial gap explicitly when adjusting `runningGap`.

## 390 · Iris Lens Cap

[Open the model](../Examples/390%20Iris%20Lens%20Cap.maccad) · [Plate and six leaves](../Examples/prints/390/iris-1.3mf) · [Dial](../Examples/prints/390/iris-2.3mf) · [Collar](../Examples/prints/390/iris-3.3mf)

![Iris with six driven petals, follower pins and a graduated ring](../Examples/screenshots/390-iris.png)

Place the six leaves over the fixed pivots, all follower pins up. Align the slots of the dial with the followers. Retain the dial with six M3 × 8 screws and 10 mm outside-diameter washers over the rim after checking pilot fit. Bond the fluted collar concentrically beneath the bearing plate. Try the slip fit on a dummy cylinder first. The sectors have running gaps and admit light.

**Barrel outside diameter** means the measured exterior of a cylinder. Changing **Barrel radial gap** from 0.35 to 0.60 mm increases the **Filter seat** bore from 58.70 to 59.20 mm. The pivot circle stays fixed.

## 391 · Quick-Release Tool Organizer

[Open the model](../Examples/391%20Quick-Release%20Tool%20Organizer.maccad) · [Print the dock, key and three inserts](../Examples/prints/391/organizer-1.3mf)

![Slide-out drill, bit and parts inserts with a transverse release key](../Examples/screenshots/391-organizer.png)

Inspect the four horizontal slots for bridging. Slide in the three cassettes, then insert the orange key from the right. Pull it out to release them. The inserts lift out vertically as well. Keep the dock horizontal.

In **Print Reliability**, select **Receiver** and **Tool cassette**, choose **Sliding**, **X**, **40 mm** mate width and **0.35 mm** per side. Map `slideGap` to **Gap per side**. Change it to 0.50 mm in the script and check that each bay grows 0.30 mm while the removable pieces stay interchangeable.

## Verification

[The headless check](../Scripts/printbench.py) rebuilds the scripts, checks every pair of active solids, tests the four moving examples at 45°, 90° and 150° of **Drive**, exports Print Studio plates and repeats an interference check after each exercise. It saves and reopens only temporary copies. These samples leave positions between them unchecked. Inspect the actual print and record both tight and loose results.
