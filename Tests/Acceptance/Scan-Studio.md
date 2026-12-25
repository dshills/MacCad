# Scan Studio and Bronica ETR · 0.48.0 acceptance

[Release plan](../../specs/history/v0.48.0-scan-studio.md) · [User guide](../../docs/scan-studio.md) · [MCP](../../docs/mcp.md#scan-studio) · [Modeling requirements](../../specs/requirements/modeling.md#design-around-reality)

Use the local Debug app in the standard DerivedData folder. Run the [catalog check](../../Scripts/example-catalog.py) and these probes from the repository root. They operate on disposable documents.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-scan-studio.py
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-forma.py --poses
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-bronica.py --poses
```

| Requirement | Evidence to reproduce |
| --- | --- |
| MOD-135 | ScanInputTests cover OBJ, STL, PLY and XYZ, truncated rows, invalid indices, noise, decimation and rigid registration. The two grip views give 1,407 observations across 90 × 40 mm. The saved study reopens with the same scan. |
| MOD-136 | ScanRecognitionTests solve the constrained shoe. At 6 mm depth the volume is 13,296 mm³. Check four Ø4 through holes, R4 corners and the 44 × 24 mm layout. Reject torn or blind walls as a complete plate. The curved sample peaks at Z = 12 mm. |
| MOD-137 | In MCP, merge the second scan, preview an 80 → 90 mm driven extrusion, confirm the original, apply and undo. Reopen the calibrated photo link and change the reference width from 120 to 123 mm. The 80 mm reading plus 0.5 mm offset becomes 82.5 mm. Reject a stale update. |
| MOD-138 | ScanStudyTests use the native document history to preview a sleeve and pocket, create a quarter-depth test piece and undo a corrected one. The two-view cover at 2 mm wall has a 450 mm³ center coupon at fraction 0.25. |
| MOD-139 | ScanFitTests cover signed box distances, unsigned open and zero-volume meshes, clustered contact and insertion with clear endpoints but a blocked middle. Check all 264 points against the assembled shoe. The receiver has 132 contacts and 36 uncertain samples at default settings. |
| MOD-140 | Export just the trial body to STL. Verify nine sampled positions, including endpoints, for an 8 mm approach. Simulate a 0.15 mm reading against a 0.25 mm target and verify that adding the 0.10 mm correction increases the sleeve volume. |

## Flagship

The catalog contains 361 examples across 22 collections. In **362 Bronica ETR**, verify all ten caliper dimensions, including the opening tool immediately before subtraction. Apply and reopen eight configurations. Confirm the cup follows the finder during motion and disappears in Bare finder while the ocular remains.

- MOD-137 · Set the shade to 47.34 mm and refresh all ten saved links. The collar stays at Y = −137.91 mm. The front returns to Y = −180.25 mm.
- MOD-139 · All 73 points touch the throat mask at default settings. The RMS deviation is below 0.005 mm, with worst absolute deviation below 0.014 mm. This compares a projected photo contour to a profile derived from that same contour.
- Check 961 active solids in Portrait and 982 in Field kit. Expect no solid overlaps at rest or in the three frozen Portrait poses at 90°, 145° and 180°. Continuous clearance, optical performance and physical retention remain unverified.

## Forma

MCP reads the native thumbnails for 360 and 361. Run `verify-forma.py --poses` against a disposable copy. The generator and example manifest must agree before the check starts.

| Configuration or motion sample | Active solids | Candidate pairs | Scope |
| --- | ---: | ---: | --- |
| Ready | 1,652 | 632,281 | All pairs involving any of the 442 accessory bodies |
| Grip at 35 mm, 8 mm shoe and handle raised 12 mm | 1,652 | 632,281 | Same, including the clamp spindle, through bolts and finger pads |
| Packed | 1,911 | 461,279 | All pairs involving any of the 259 case parts |
| Closed | 1,911 | 461,279 | Same, with the removable lid seated |
| 45° and 180° drive samples | 1,652 | 632,281 each | Accessory checks on the frozen motion transforms |

Expect zero solid overlaps in each row. The script also checks the mating seal planes, all four feet at Z = −61 mm, no hardware below them and 6.1 mm from the hood lip to the lid cushion envelope. It returns to Ready and checks the accessory pairs again. These discrete checks exclude intersections within the original camera. They do not certify continuous motion, drop resistance or latch strength.

The observations and trial readings are synthetic. No physical fit was measured. For a workshop check, measure a known shoe with calipers, verify the scan scale against a second independent span, print the sleeve coupon at actual size and record the observed gap. Keep the printer, material and orientation constant. Compare the corrected second print to the target before making the full receiver.

### Design references

The [SmallRig wooden grip](https://www.smallrigreseller.com/smallrig-right-side-wooden-grip-with-nato-mount-2117.html) informed the palm and thumb contours. The [Tilta rig](https://www.pictureline.com/products/tilta-tiltaing-sony-a1-pro-kit-black) and [SmallRig monitor mount](https://www.smallrig.com/smallrig-swivel-and-tilt-adjustable-monitor-mount-with-nato-clamp-mount-2906b.html) informed the cantilevered handle, dial access and operator-facing display. The [Innerspace case insert](https://www.innerspacecases.com/production-support/tiltamax-nucleaus-custom-foam-insert-in-pelican-1500/) shows separate pockets, finger reliefs and convoluted lid foam. Forma uses original geometry sized around Argento. No vendor compatibility or protection rating has been verified.
