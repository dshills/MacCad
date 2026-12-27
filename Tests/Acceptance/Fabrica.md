# Fabrica acceptance checks

Use temporary projects and export folders.

1. SCR-01, SCR-03. Generate Fabrica from the bundled source. Switch through Watchmaker, Toolroom and Industrial. Save and reopen. The document opens without executing Python.
2. SCR-02. In Model → Script Studio change Toolroom centers from 710 to 900 mm. Compare the bed and screw, inspect a breakpoint, then preview fully. Apply once and undo once. A syntax error must identify its line and disable Apply.
3. SCR-03. Install a named tool, reload it and remove it. Regenerating a scripted part preserves an unrelated manual feature.
4. SCR-04. Record a sketch and extrusion. Stop, change a dimension and preview the generated Python in a new document.
5. SCR-05. Export a batch with a valid and an invalid project. Check the successful outputs and the failed row, then repeat without overwriting anything.
6. SCR-06. Repeat the modeling exercise over headless MCP. Verify a changed revision rejects Apply. Save and reopen the accepted result and inspect its geometry.

## Reproduce the native workflow

Run from the repository root after building MacCad.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-fabrica.py .build/DerivedData/Build/Products/Debug/MacCad.app
```

Before editing the Toolroom model, the check times the first whole-machine mass measurement over MCP. It includes all 996 visible bodies and checks volume, area, centroid and the full inertia tensor against the original integration results. A uniform test density of 2,700 kg/m³ gives 655.58923 kg. This is a regression fixture. Estimating the real machine's weight requires the individual material densities. Start a fresh session to compare timings because subsequent measurements reuse cached body properties.

On the Toolroom model the check reads the saved native feature axes. The headstock stays fixed. Both ends of the saddle move 58.9 mm. The tailstock advances 190 mm. The feed screw starts at the same X and ends 190 mm farther out. The four reference IDs survive. The 710 and 900 mm resting poses must have complete interference checks and zero overlaps.

The macro exercise changes 30 × 20 × 4 mm stock to 7 mm thick and verifies 4,200 mm³. The bush study selects a 12 mm bore for minimum volume among three candidates and exports all five formats. Every detected Python interpreter must evaluate the same bush. The API and client modules are bundled. MacCad does not redistribute the Python runtime.
