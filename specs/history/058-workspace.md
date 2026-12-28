# MacCad 0.58 · A connected workspace

Keep the viewport, theme colors and familiar shortcuts. Make an exercise possible using the names on its screen.

1. Let Find Command browse native tools and show prerequisites. Connect exact names to offline Help.
2. Group tasks into Design, Assemble, Analyze, Manufacture and Present without forcing a workspace switch.
3. Surface useful next steps for the active selection or example.
4. Carry verified inputs between studios. Differentiate a proposal from the applied design.
5. Locate print and drawing issues where the user can resolve them.
6. Keep compact layouts, keyboard navigation and model feedback legible.

Use disposable copies. Verify a Bronica Field Kit edit, check and gauge plan, a First Plate hole and drawing, and discovery on Galileo, Falco and Monarch. Check normal and compact windows. Preserve explicit review before running scripts.

## Regression checks

| Requirement | Exercise | Expected result |
| --- | --- | --- |
| UI-40 | Search for Python, Field Fit and Concept Studio with ⌘K. Repeat on a blank model. | Where available, each studio opens on the original document. An unavailable exact match explains its prerequisite. Escape dismisses search. |
| UI-41 | Open 385 Bronica Field Kit from the gallery, then select Test gauge. | Two finished bodies are listed. Opening a copy in Script Studio does not execute Python. Selecting the gauge suggests Print Studio. |
| UI-41 | Open 383 Galileo, 338 Falco and 209 Monarch. Resize Monarch between 790 and 1450 points wide. | Suggestions follow saved studies and selection. Hole, Measure, Play Drive, Motion and Fit stay legible as the toolbar adapts. |
| UI-42 | Follow the [kit exercise](../../docs/getting-started.md#find-commands-by-task) or run [the MCP check](../../Scripts/verify-field-fit.py) against a local build. | Applying 0.50 mm produces 96.37 × 82.08 mm openings. At a 10 mm seat, Field Fit samples both planes. Verify a single gauge in Print Studio. |
| UI-42 | Place a through-hole on 01 First Plate and open a shop drawing. | Locate hole offers missing dimensions. Check the preview before saving. |
