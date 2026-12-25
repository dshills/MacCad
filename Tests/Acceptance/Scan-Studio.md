# Scan Studio and Forma · local 0.48 acceptance

[User guide](../../docs/scan-studio.md) · [MCP](../../docs/mcp.md#scan-studio) · [Modeling requirements](../../specs/requirements/modeling.md#design-around-reality)

Use the local Debug app in the standard DerivedData folder. Run the [catalog check](../../Scripts/example-catalog.py) and these probes from the repository root. They operate on disposable documents.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-scan-studio.py
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-forma.py --poses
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

The local catalog contains 360 examples across 22 collections. MCP reads the native thumbnails for 360 and 361. The disposable rig at home and at the wider grip setting each completed 464,386 accessory-related pair checks with zero solid overlaps. The home case configuration completed 72,197 case-related checks with zero overlaps. The display and hatch were sampled separately at 45° and 180° of the drive. Internal decorative camera intersections are excluded. The check is discrete and does not certify continuous clearance.

The observations and trial readings are synthetic. No physical fit was measured. For a workshop check, measure a known shoe with calipers, verify the scan scale against a second independent span, print the sleeve coupon at actual size and record the observed gap. Keep the printer, material and orientation constant. Compare the corrected second print to the target before making the full receiver.
