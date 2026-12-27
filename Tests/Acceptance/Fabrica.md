# Fabrica acceptance checks

Use temporary projects and export folders.

1. SCR-01, SCR-03. Generate Fabrica from the bundled source. Switch through Watchmaker, Toolroom and Industrial. Save and reopen. The document opens without executing Python.
2. SCR-02. In Model → Script Studio change Toolroom centers from 710 to 900 mm. Compare the bed and screw, inspect a breakpoint, then preview fully. Apply once and undo once. A syntax error must identify its line and disable Apply.
3. SCR-03. Install a named tool, reload it and remove it. Regenerating a scripted part preserves an unrelated manual feature.
4. SCR-04. Record a sketch and extrusion. Stop, change a dimension and preview the generated Python in a new document.
5. SCR-05. Export a batch with a valid and an invalid project. Check the successful outputs and the failed row, then repeat without overwriting anything.
6. SCR-06. Repeat the modeling exercise over headless MCP. Verify a changed revision rejects Apply. Save and reopen the accepted result and inspect its geometry.
