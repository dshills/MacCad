# Script Studio and the Python API

MacCad 0.56 development · [Fabrica acceptance](../../Tests/Acceptance/Fabrica.md)

| ID | Requirement |
| --- | --- |
| SCR-01 | Provide an importable Python modeling API with units in mm, stable geometry identities, patterns, finishes and named controls. Interpret a bounded subset for shared source inside the app. Never run code when opening a model. |
| SCR-02 | Offer a native editor with completion, diagnostics, source locations, breakpoint inspection, control-driven previews and a single undoable Apply. A failed or stale preview cannot change the document. |
| SCR-03 | Save reusable features locally. Keep source, inputs and generated object identities in editable packages. Preserve unrelated geometry when rebuilding. |
| SCR-04 | Translate supported recorded modeling operations to editable Python and replay through the native modeling plan validator. Report unsupported recordings. |
| SCR-05 | Evaluate multiple designs with independent diagnostics and export selected formats into fresh destinations without modifying inputs. |
| SCR-06 | Expose scripts, controls, previews, recording, tool management, automation and revision-checked Apply through MCP. Support headless operation. |
