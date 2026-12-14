# Adaptive workspace review

I compared the signed native app with the three approved concepts at the same display width. The final captures show a 1440 × 900 window in the dark theme. The compact check used an 851 × 500 window. The app was in the background during capture, so macOS dims some controls.

## Findings

| Priority | Observation | Resolution |
| --- | --- | --- |
| P1 | Dismissing an extrusion moved the viewport under the next drop. | Keep the inspector space for sketch-only documents. Repeated drops now land consistently. |
| P2 | The gear train and lathe left too much unused space around the model. | Fit the model in camera coordinates. Keep the navigator narrow as the window grows. |
| P2 | A control near the view cube appeared empty. It was hard to tell which component owned the selection actions. | Remove the empty control and point the action bar at the selected component. |
| P2 | Play Drive disappeared on compact windows. | Keep its label. Move projection into Views, shorten Measure to its icon and remove the toolbar undo and redo pair at compact widths. |
| P3 | At the narrowest widths, the floating actions can cover part of the lathe. | Zoom To or Isolate brings the selected component forward. Revisit placement for long names. |

## Open questions

No blocking questions. The inspector uses Denebola’s six real spokes as the starting point. The proposed wheel shows eight. The modeling view keeps the document finishes and uses subtler reflections than the concept images. Photo Studio remains available for presentation lighting.

## Implementation checklist

- [x] [Denebola inspector](docs/screenshots/workspace-denebola.png). Entering 17 spokes produced an inline error. Entering 8 recovered the preview. Current and Proposed switched between six and eight spokes. Apply retained eight on a disposable copy.
- [x] [Monarch navigator](docs/screenshots/workspace-monarch.png). Select Three jaw chuck, zoom to it, isolate it and exit isolation. The highlighted edges and action bar identify the same component.
- [x] [Power feed](docs/screenshots/workspace-playback.png). Pause at 2.4 seconds and check 9.6 mm of 24 mm travel. Loop wraps to the start. Edit Drive opens at the same position. Finishing the preview restores the prior workspace.
- [x] Check the compact toolbar and the distribution of space between the model, navigator and inspector at 1280 and 1920 points.
- [x] Run the integrated suite. 1,708 passed, 3 opt-in drivers skipped, 0 failed.

## Follow-up polish

Check floating actions with long localized names, then review the remaining themes and VoiceOver navigation. Those checks were outside this visual pass.

final result: passed
