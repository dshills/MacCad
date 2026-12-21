# Print Studio and Maker Tools · 0.34.0

The local macOS arm64 Debug build passed 2,123 hosted tests with five opt-in skips and zero failures. This run reused the compiled Metal library for the unchanged viewport shader because the installed Xcode could not locate its Metal compiler. The native plate view and MCP image exports were exercised separately.

## Repeat the checks

Run `Scripts/test-maccad.sh` for the hosted suite. Use the resulting app for the following checks. Choose a new output directory for each Cascata export.

```sh
app=.build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-print-studio.py "$app"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-maker-tools.py "$app"
python3 Scripts/with-maccad-scratch.py python3 Scripts/printable_plates.py --audit
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-cascata.py "$app" --poses --export
python3 Scripts/with-maccad-scratch.py python3 Scripts/print-cascata.py "$app" --out .build/cascata-check
```

| Contract | Exercise and evidence |
| --- | --- |
| UI-36 | Open a copy of [Banco in Print Studio](../../docs/print-studio.md). Compare a 180 mm bed with a 90 mm width, inspect the oversize part and restore the profile. Check focus, plate contents and orientation overrides. Native captures show the bed, parts and inspection controls. The stdio check reused a measured fit and planned 44 gauge pieces on one plate. |
| MOD-68 | Follow [Make It Fit](../../docs/maker-tools.md) on First Plate. The native preview and apply path produced two keyed 32.5 mm sections. The SVG, undo, redo, reopen and fit checks passed. A captured hinge and bearing retained 0.25 mm clearance in place. Keep a copy before splitting. One operation divides along one axis into two to four sections. Recheck the seam after changing the source. |
| XCHG-11 | The [MCP print workflow](../../docs/mcp.md#plan-a-print-in-print-studio) rejected oversize and stale jobs, protected an existing destination and checked a 13-part archive. The [nine smaller examples](../../docs/printable-examples.md) passed mesh and layout checks for 54 objects across 20 plates. Keep Orbita’s five gears together when importing the plate. |

## Cascata

The [editable machine](../../docs/cascata.md) rebuilt with 162 bodies. The 26 mm grip edit survived reopen. The home position cleared 13,041 pairs. Eleven further crank positions cleared 3,996 moving pairs each. Both routes were sampled with a 5 mm ball radius. The smallest sampled center-to-surface distance was 5.687 mm.

The [kit](../../Examples/prints/298/Cascata.zip) contains 17 numbered 3MF plates, a footprint map and the plan. Reopening the plates checked all 86,860 triangles, edge pairing, transforms, seating, margins and spacing. Review the overhang, adhesion and thin-wall findings in the plan before slicing.

These checks cover modeled geometry and selected poses. They do not establish continuous clearance, loaded operation, gravity feed, pickup, ejection or physical print quality. The film animates the manual selector and gate. The index counts wheel pockets. No slicer or physical printer was used.
