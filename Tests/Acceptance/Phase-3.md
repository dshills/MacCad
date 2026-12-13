# Phase 3 acceptance evidence

The development checks ran on December 8–9, 2026 with the native arm64 Debug app and bundled OCCT 8.0.2. Run the hosted checks with `Scripts/test-maccad.sh`, then run `Scripts/check-file-transactions.sh` to exercise the four interruption checkpoints. Verify the performance assets with `cd Tests/Fixtures/Performance && shasum -a 256 -c SHA256SUMS`. After each native test run, quit the test instance and confirm its process has exited before launching another build.

| Case | Entry point and observed result |
| --- | --- |
| PLAT-02, AT-11 modeling and exchange | A network-denied Debug app process created a fully constrained 60 × 40 mm sketch, extruded it to 8 mm, and saved a 19,200 mm³ native part. It exported AP242 STEP and binary STL and reopened the STEP at the same dimensions and volume. After closing and reopening the native document, changing the sketch width to 65 mm rebuilt the extrusion at 20,800 mm³. Undo restored 19,200 mm³. Byte inspection verified 12 outward STL facets with 60 × 40 × 8 mm bounds. The test applied the network restriction only to MacCad's process. |
| PLAT-02, FILE-05, FILE-06 | A separate network-denied test process published an unsaved native snapshot after changing the sketch width from 60 to 65 mm. It was stopped after the catalog entry published. A fresh restricted process offered the named snapshot and recovered one 65 × 40 × 8 mm solid at 20,800 mm³. Saving the recovered copy used a new document ID, removed the recovery entry, and left the original package manifest byte-identical at 60 mm. |
| AT-01 | Phase 2 hosted bracket replay retained the body ID, centered hole and editable width through Undo, Redo, Save and reopen. The Phase 3 native walkthrough opened the same 65 × 40 × 8 mm part at 20,171.681 mm³. |
| UI-01 | Opening two case variants of the same package listed one entry in the native Window menu. A new window changed to centimeters and gained its own Undo entry. Returning to the saved package showed millimeters and Undo remained disabled. |
| UI-01, UI-08, HIST-06 | In the 25-feature plate, Command-F focused the navigator filter. `hole 11 valid` found Hole 11 and its sketch. Filtering for a nonexistent name left Hole 11 selected and the solid at 78,596.239 mm³. Clearing the filter restored the navigator rows. In the 100-body STEP assembly, `PLATE-r6-c2 visible` exposed one matching row while the viewport still reported 100 solids at 20,000 mm³. Selecting the result opened the 10 × 10 × 2 mm body at 200 mm³. |
| UI-01, UI-08, XCHG-02, XCHG-04 | In the native nested STEP fixture, **By Assembly** showed Stock Run and its three named carrier branches. Collapsing the file group hid the nested rows. After saving and reopening the native file, searching for `Carrier B` returned its ancestor rows and one body. Isolating the branch selected the blue 160 mm³ solid, while **All Visible** STEP export still offered all three bodies at 480 mm³. Hosted checks distinguish repeated imports from the same file, handle older packages with unnamed paths, reject a malformed name array, and omit inactive bodies. Both native test instances closed and the disposable files and scratch were removed. |
| UI-01, HIST-01, HIST-03, HIST-06 | In the native 25-feature plate, References linked Fillet's target and edge to Hole 11. Hole 11 linked to its profile and Hole 10 and listed Fillet under Used by. Following the links kept Undo disabled and left the navigator filter in place. After deleting the profile through review, Hole 11 showed Deleted feature and Fillet showed its target version as unavailable. One Undo restored the links and the 78,596.239 mm³ solid. Selecting Body 1 and opening Latest feature returned to Fillet. The hosted check also distinguishes same-named sources and preserves links to historical body versions. The app quit and the disposable package and scratch were removed. |
| UI-01, HIST-06, HIST-08 | The native app opened two bodies both named Stock, at 1,200 and 1,800 mm³. After an unsubmitted rename on the smaller body, selecting the larger body showed its saved name, Stock. Renaming the larger body to Right Support left the smaller body's name intact. Undo and Redo restored the corresponding names in both the navigator and the field. |
| UI-01, MOD-03 | The native Boolean Cut picker distinguished two hidden bodies named Cutter as Cutter (1 of 2) and Cutter (2 of 2). Choosing the first previewed 18,912 mm³ and choosing the second previewed 18,816 mm³. Hosted checks verified stable labels through role filtering and visibility changes, with both original names preserved in the manifest and STEP export scope. |
| AT-02, AT-04 | Hosted Phase 2 tests passed for cut and fillet reference repair, independent geometry, sketch solver status, constraints and dragging. |
| SK-07, SK-11, HIST-06 | In the native app, a fully constrained 200-hole plate accepted a width change from 240 to 250 mm through the canvas annotation and ledger. Finish Sketch rebuilt the solid from 325,493.807 to 339,893.807 mm³, and one Undo restored its original width and volume. Standalone solving and editing on a 200-hole sketch took about 27 ms combined on this Mac. The previous solver rejected the width edit at its deadline. Hosted checks cover 100 independent constrained rectangles, an independent drag, one shared deadline, and preserving the complete draft when a group fails. |
| SK-07, SK-11, HIST-06 | A closed, fully constrained 142-segment stair profile accepted a change to its first width from 4 to 5 mm in the native sketch ledger. Finish Sketch rebuilt the plate at 281 × 210 × 5 mm and 150,150 mm³. Undo restored 280 mm width and 149,100 mm³. The standalone previous solver timed out on a 140-segment connected width edit. The revised solver finished the edit on a 200-segment chain in about 0.43 seconds on this Mac. |
| GEO-03, SK-02, MOD-02 | At X = 90,000 mm, the native sketch editor accepted an exact 0.001 mm width, retained 0 DOF, and rebuilt the 0.1 mm³ extruded solid. Undo restored the original 8 mm width and 800 mm³ volume. Hosted checks also accepted a 0.001 mm Revolve axis at an offset and rejected a genuinely shorter axis. |
| HIST-03 | Suppressing the reference plate's base sketch reported 13 affected features. Current showed the committed solid and Proposed showed the remaining sketches. Both decision buttons stayed visible while scrolling to the final Fillet row. Cancel left Undo disabled. Keeping deletion blocked the downstream Fillet and removed the solid. One Undo restored the 78,596.239 mm³ solid. The hosted test also verified Save a Copy during review and Undo on the rebound document. |
| UI-06, SK-12, HIST-03 | Removing one line from the native plate's sketch produced a review with 13 affected features. Back to Sketch restored its zoom, the open outline, and draft Undo. Undo restored the line and 16 degrees of freedom. A reverse 9 mm extrusion then produced 12 affected features. Back to Command retained Reverse, the 9 mm distance, and the preview. Changing to Normal applied a valid 70,734.469 mm³ result with its Fillet intact. Document Undo restored 78,596.239 mm³. Hosted checks verify return to a rebound preview after Save a Copy and confirm the review leaves committed geometry intact. |
| HIST-03, UI-03 | In a three-body native part, Proposed removed the local stock and left two distant pieces in view. Fit Current Geometry on the affected Stock row switched to Current and framed the removed body. Cancel restored the earlier wide camera and the committed geometry. Hosted checks also exercised fitting affected geometry in Proposed and respecting hidden bodies. |
| AT-03 | Hosted tests checked positive overlap, a rejected contact-only Join, a rejected target split, signed Revolve with axis contact and crossing, Boolean Union and tool consumption, Chamfer, and XYZ rotation with translation. The native app previewed and applied a 90° Z rotation and 30 mm X move. Width and depth became 40 × 65 mm and the B-rep volume stayed at 20,171.681 mm³. A 5,000 mm Chamfer failed visibly, and Escape dismissed the editor without an added feature. |
| AT-03, HIST-03, HIST-05 | In the native Extrude editor, changing New Body to Join previewed 3,350 mm³. The review explained that Cutter Blank would be unavailable, blocking Lift Tool. Current showed the original geometry. Keeping Join, changing to Cut, and reopening produced 3,050 mm³. Restoring New Body brought back the original 300 mm³ Cutter Blank with the same body ID and returned Lift Tool to Valid. Hosted checks exercised the same sequence for Extrude and Revolve, including Cancel, Undo, Redo, and restored body visibility. |
| AT-03, MOD-02 | In the native app, mirrored profiles revolved at 270° reported an overlap on the Profile field and offered no Apply action. At 180° the boundary-touching solids committed as two valid bodies totaling 9,424.778 mm³. Hosted checks also verified that an invalid edit leaves the original revision and bodies intact and that Join and Cut still accept their overlapping sweep tools. |
| AT-03, MOD-02, GEO-03 | A hosted full-turn Revolve rejected two annular solids that overlapped radially by 0.000005 mm. Exact cylindrical contact and a 0.000005 mm clearance each produced two valid solids with the expected combined volume. A separate Extrude regression verified that the profile still closes gaps within its join tolerance. |
| AT-03, MOD-02, MOD-07 | A native 30° Revolve of a profile crossing its construction axis by 0.0000001 mm produced a repairable axis error. The app remained open, and the same operation on a profile touching the axis produced one valid 261.799 mm³ solid. Standalone probes reproduced the original OCCT crash and verified the guarded path. The hosted regression covers crossings at an arc's interior extremum and exact rotated contact at a large sketch-local offset. |
| MOD-02, MOD-07, HIST-04 | A native Revolve at 6.283185307178786 rad flagged the angle because OCCT would merge its distinct end faces. Editing the draft to 180° enabled Apply with an 863.938 mm³ preview. Hosted checks exercise both signs, a representable near-full sweep with two end faces, and exact full turns. A refused edit preserves the committed cap-supported sketch. |
| MOD-07, UI-06, HIST-06 | In the native Extrude editor, Edit Profile opened the diagnosed open perimeter. Cancel Sketch restored the Reverse direction, 12.125 mm distance, and original error. Drawing the missing line and finishing the sketch restored the draft and required a fresh Preview, which produced 29,100 mm³. One Undo after Apply removed Extrude and kept the repaired sketch. Hosted checks also covered keeping or canceling a downstream review before the draft resumes. |
| MOD-07, UI-06, HIST-06 | In the native Extrude editor, Edit Profile opened a valid 60 × 40 mm sketch from an active 29,100 mm³ preview. Cancel Sketch restored the preview and its Symmetric 12.125 mm settings. Adding a centered 10 mm circle and finishing the sketch kept those settings. Preview and Apply produced one Valid solid at 28,147.705 mm³. One Undo removed the extrusion and left the revised sketch. Suppressing the sketch and opening Replace Reference on the blocked extrusion named the unavailable sketch and marked the Profile field before Preview. The native app quit, the test recovery lock was removed, and the hosted scratch directory was empty. |
| AT-03, MOD-08 | A radius-5 mm cylinder cut a 0.0002 mm-deep notch into the edge of a 60 × 40 × 10 mm plate. In the native Revolve editor, both X = 55 mm and X = 10 mm previewed and applied as Valid, with Undo between them. Measure reported 23,999.999881 mm³ after the X = 55 mm cut. The hosted regression checked the analytic 0.000119256 mm³ removal at both positions and exercised cuts on either side of the minimum material-change threshold. |
| MOD-03, MOD-08, HIST-04 | Native Boolean Union combined two rotated cylinders at a world translation of (69,000, 23,456, 22,222) mm with a 0.00005 mm axial overlap. Apply left one solid under the target body ID. Hosted checks verified Cut and Union volumes against the analytic overlap, retained face provenance and its world centroid, and rejection below the unchanged material threshold. |
| AT-03, GEO-03 | Hosted fixed Extrude Cut and Revolve Cut tests used tools that reached Z = 100,001 mm and removed 8π mm³ and 20π mm³ from stock below the envelope. The finished body kept its bounds and identity through both cuts and replay. The same sweeps in New Body and Join were rejected because the resulting geometry would exceed the envelope. |
| MOD-01, HIST-04 | The native app changed a saved rectangular Cut from fixed depth to Through All. The downstream exit-rim chamfer stayed Valid at 22,428.567 mm³ after Apply, Save, and reopen. Hosted replay covers an upstream stock thickness edit, Reverse and Symmetric Through All, canceling a prepared edit, and the correct loss of the exit rim when changed to a blind cut. |
| MOD-04, MOD-05, MOD-07 | Selecting a cylinder's seam together with a valid rim rejected the whole edge finish. The hosted test verified the typed error and precise edge index for Fillet and Chamfer. The native Chamfer test marked Edge 1, kept Edge 2 selected when the seam was removed, and previewed a 217.817 mm³ solid. One Undo restored 226.195 mm³. |
| MOD-04, MOD-05, MOD-07 | On a 24,000 mm³ native plate, previewing Edge 4 in Fillet or Chamfer marked Edge 7 as its tangent continuation. **Add 1 Tangent Edge** selected both edges and built an uncommitted preview. Fillet applied at 23,987.124 mm³, Undo restored 24,000 mm³, and Chamfer applied at 23,970 mm³. The saved chamfer contained two distinct edge provenance keys and reopened with both edges selected. Hosted checks cover exact missing edges across two contours, unchanged source B-rep after rejection, and legacy retargeting. The native test app closed and the disposable package and scratch were removed. |
| MOD-05, HIST-04 | A native 1 mm chamfer on a 60 mm plate edge exposed its new bevel boundary for selection. A second 0.2 mm chamfer on that boundary applied at 23,969.151 mm³. Editing the first chamfer to 2 mm kept both features Valid at 23,879.151 mm³. The hosted check verified both boundary keys, a retained stock edge key, and replay of the same downstream reference after saving. |
| FILE-01, MOD-04, MOD-05 | Historical one-edge Fillet and Chamfer packages opened in the native app with both finishing features Valid. Editing the Fillet radius from 1 to 0.5 mm, saving, and reopening retained its one-edge record and replayed the 23,996.781 mm³ result. The hosted check verified that replacing the edge set or target adopts the current explicit-selection rule. |
| MOD-10 | In the native app, picking a circular pattern center changed its coordinates while retaining the seed hole. The rectangular default showed 0.590551 in and the hosted check confirmed exactly 15 mm in storage. The hosted test also placed a pattern on a rotated face, checked that the guide followed the plane, compared exact cut volume, and used Undo. |
| MOD-10, HIST-04 | The native Hole editor applied seven coincident blind counterbores on a 0.000001 rad sweep as one circular feature at 23,899.469 mm³, the volume for one cut. Its committed inspector retained all seven instances. Undo restored the rectangular pair. Hosted checks covered all three entrances, two centers separated by 0.001 mm, and legacy reference replay through a pattern edit. |
| MOD-10, UI-04 | Choosing the bottom face of a 60 × 40 × 10 mm plate from Subshape Selection started Hole at the face centroid. The bottom face's local fields showed (30, −20) mm. Applying the Ø5 × 5 mm blind hole produced 23,901.825 mm³, and Undo restored 24,000 mm³. The hosted check verified the center in world coordinates, the analytic cut volume, and that a viewport click supplied its own center. |
| UI-05, MOD-10 | While placing a circular pattern on an imported plate, Escape exited Pick Center on Face and retained the Ø4 mm Hole draft and Circular pattern. A second Escape canceled the Hole command and restored the untouched 24,000 mm³ solid. Hosted checks also cover exiting Boolean target and tool picking while retaining the command draft. |
| GEO-04, SK-01, MOD-10 | A native AP242 import of a 60 × 40 × 10 mm plate with planar B-spline faces enabled Sketch on Face and Hole. Two Ø5 × 5 mm blind holes in a rectangular pattern applied as one Valid feature at 23,803.65 mm³. The hosted fixture checks outward normals after placement, trimmed containment at the openings, and refusal of a genuinely bowed spline face. |
| MOD-10, UI-04, GEO-01 | A native Hole pick just outside a plate's visible silhouette snapped to the trimmed edge at X = 0.00045 mm, previewed, and applied. Undo restored the 19,200 mm³ plate. The hosted check verified a picked center of 0.00048 mm against OCCT, then switched display to meters and preserved the exact center even though its field formatted as zero. A rotated-face check also retained the exact picked circular pattern center. |
| MOD-10 | On the annular counterbore seat, Preview rejected a hole centered in the opening and marked both center fields. Moving the center onto the seat accepted the Ø1 × 2 mm blind hole. Reopen restored both Hole features as Valid and reported 28,572.235 mm³. Hosted checks verified exact blind-floor and seat areas and replayed an older document with its original placement rules. A downstream Hole on a copied floor stayed valid after deepening a rectangular or circular pattern. Shifting the parent laterally left the floor reference intact and flagged the displaced center in the downstream review. |
| MOD-10, HIST-04 | In the native Hole editor, changing a Ø8 mm Through All hole to 6 mm Blind kept Underside Sketch Valid and committed at 23,698.407 mm³. Undo restored the through-hole result at 23,497.345 mm³. A second fixture placed two Move / Rotate features between Hole and the supported sketch. The same edit, save, and reopen kept all three downstream features Valid. Hosted checks exercised both depth directions and a true split of the supported stock face that correctly blocked its dependent. |
| MOD-10, HIST-04 | In the native app, changing a through-hole to 6 mm Blind kept the later Fillet, Chamfer, pocket Cut, and underside sketch Valid at 23,648.573 mm³. Save and reopen replayed the same chain. The hosted test used the original face key to measure the new underside at 2,357.433629 mm², then verified that a later true face split blocked the sketch. |
| UI-06 | Native drags changed circular center X from 32.5 to 35.5 mm and rectangular column spacing from 15 to 12 mm. Both updated the uncommitted preview. Scrubbing a 3 mm X translation and 3° Z rotation changed the world-axis bounds while preserving volume. Undo restored the original 75 × 40 × 16 mm bounds. |
| UI-06, UI-08 | Moving Body 2 by 25 mm showed its amber preview beside the existing stock in shaded and Blueprint views. Moving hidden Body 3 showed its 800 mm³ result during Preview and its saved hidden state after Apply. Boolean Cut reported one body removed with a visible tool and with a hidden tool. Hosted checks confirmed the stock's material color, equal-depth draw order, and buffer reuse on Apply. |
| UI-04 | The native viewport selected one sketch by its outline and switched to an 8 × 9 mm profile during Extrude. Selecting the second construction axis in Revolve produced 6,333.451 mm³, and Undo restored the sketches. The XZ picker started a sketch on XZ. Hosted tests checked the eight-point hit radius and occlusion in both projections. |
| UI-04, UI-06 | Editing a committed 60 × 40 × 8 mm extrusion in Top view exposed a 20 × 16 mm alternative profile that the result had covered. Clicking the inner outline switched the profile, and Preview reported 2,560 mm³. Cancel restored the committed 19,200 mm³ extrusion with Undo disabled. The saved manifest digest was unchanged. |
| UI-04, UI-10, GEO-05 | Fit Selection framed a 1.9 mm reference body beside a 1,000 mm radius sketch circle. Clicking the visible circle selected its sketch in both Blueprint and shaded Perspective with the divider between them. Hosted checks also exercised a clockwise arc and verified the strokes within 0.25 points of their analytic locations under greater magnification. |
| UI-04, GEO-04, SK-01 | Pick Sketch Plane showed all three datums in the native Solid viewport. Clicking the orange YZ plane started a 20 × 12 mm sketch. A 6 mm extrusion along +X produced 1,440 mm³ and both features reopened as Valid. Clicking the foreground face started a face-supported sketch. Escape after using Fit in the picker restored the previous Right view and framing. Hosted tests exercised depth, edge-on outlines, stale pick generations, and the eight-point radius. |
| UI-05 | In a native window with two visible bodies, Shift-click added a face on the second body and then removed it. The inspector returned to the body with the remaining face. Move / Rotate opened with that body as its target. Shift-clicking the last face cleared the body selection. |
| UI-05, MOD-04, MOD-05 | In Fillet and Chamfer, a plain click in the viewport background cleared the pending edge and Preview reported that an edge was required. Selecting a fresh edge recovered the preview. Shift-clicking the background preserved the selected Chamfer edge. Cancel retained the 20,171.681 mm³ bracket. Hosted checks exercised both commands and confirmed that an active missing-edge replacement stayed open. |
| UI-04, UI-09, MOD-04, HIST-04 | Retargeting a native Fillet opened two repair slots. Option-clicking the bore rim left both slots open, highlighted the rim in amber, and reported 37.699112 mm at centroid (30, 20, 5) mm. Fit Edge framed the bore. The list's scope button measured a 5 mm vertical edge at (0, 0, 2.5) mm. Assigning both candidates produced a Valid Fillet and an 11,433.028 mm³ target body. Hosted checks cover exact readings, unchanged slots during inspection, and stale picks after retargeting. |
| UI-01, UI-05, UI-09 | After moving hidden Body 3 from a command started on Body 2, the inspector and Measure both reported Body 3 at 800 mm³. The next Move / Rotate offered Body 3 as its target. In a three-body fixture, selecting the two-output Extrude outlined its two solids and showed 22,027.433 mm³. Applying 9 mm reported 24,780.863 mm³ for those solids. Move / Rotate asked for a target, and Undo restored the 8 mm result. Selecting Independent Stock and then its feature in the trail showed that body's 500 mm³ in both contexts. |
| UI-03, SK-01 | Command-1 opened the bracket sketch. After zooming in and changing the draft width to 70 mm, Command-2 showed the committed solid while the draft stayed open. After using Top and Fit in Solid, Command-1 returned to the 70 mm draft at its original framing. The toolbar switch also worked in both directions. Finish rebuilt the solid at 21,771.681 mm³, and one Undo restored 65 mm and 20,171.681 mm³. The New Sketch button started a separate sketch on XZ. |
| UI-03, SK-01 | In a 720 × 24 mm native sketch, Fit All used the full canvas width and kept both plate ends visible when the window narrowed. Shift-Command-0 framed the selected 4 mm bore. Selecting its center at X = 600 mm and using the same shortcut centered the handle at the current zoom. The sketch stayed fully constrained and extruded at 8 mm to 138,139.469 mm³. A new sketch on its top face opened with the full support perimeter and bore outline in view. Cancel returned to the solid. Hosted checks cover both canvas orientations, exact arc extrema in both sweep directions, and a sketch spanning the face-local coordinate limits. The test instance quit and scratch was empty. |
| UI-03, UI-09, UI-10 | The native bracket measured 2,521.460184 mm² on the same face in Orthographic and Perspective. The split view showed a 440 mm² section in both projections. Hosted checks rendered a distinct intermediate projection in Metal, verified framing and cursor anchoring at several depths, resolved picks against the correct foreground, and checked reversal during a transition. |
| UI-03, UI-09, UI-10 | In the native app, changing Projection to Perspective changed the shaded half of the bracket while the Blueprint edges stayed registered to the orthographic view. The divider moved from 50% to 62% shaded. Picking the top face in the Blueprint pane enabled Hole and populated its center. Metal pixel and pick tests also checked the two lenses during transition, Section caps, and selection on either side of an uneven pixel divider. |
| UI-03, UI-08, UI-10, XCHG-04 | The Solid viewport showed **Blueprint** beside **Section** before and after toggling the comparison. A checkmark indicated the active split. On the 100-body STEP fixture, isolating Plate-r6-c2 reduced the XY section at Z = 1 mm from 10,000 to 100 mm². Turning Blueprint off and on kept Section active. **All Visible** STEP export still offered all 100 bodies. **Exit Isolation** restored the original framing and 10,000 mm² section with the split active. The hosted test also checks preserved visibility and revision, stale outside picks, camera restoration, and resuming isolation after canceling a model command. The native app closed and test scratch was empty. |
| UI-03, UI-10, MOD-04 | Opening the saved 25-feature plate and selecting Fillet in the trail showed **R 1 mm** on the actual rounded edge after moving the divider. Switching the shaded pane to Perspective kept the Blueprint leader aligned. Changing units showed **R 0.1 cm**, and moving the divider past the fillet removed the label. A separate native view retained the circular countersink callout with four Ø4 mm holes, Ø8 mm entrances at 90°, and PCD 29 mm. The hosted checks covered occlusion, the exact Blueprint pane, and the distinction between a generated blend and a preexisting cylindrical bore. |
| UI-10, MOD-10 | The native Blueprint leader for two counterbores attached to the visible copy while the seed was in the shaded pane or covered by another solid. Hiding the covering body moved the leader back to the seed's entrance rim. Hosted checks verified that the selected edge is the Ø8 mm entrance at the support plane and that covering both entrances hides the leader. |
| UI-10 | The hosted trackpad check tested an inward swipe after a small diagonal opening sample. It recognized the comparison gesture and kept outward, vertical, pan, and zoom gestures in their own modes. The native check moved the live divider and verified both lenses. |
| GEO-03, UI-03, UI-09, UI-10 | Metal checks compared an origin-centered thin solid with the same solid translated 90,000 mm, including mixed body origins and a redraw using the existing mesh buffers. Hosted picking preserved submillimeter locations in both lenses. In the native app, Front showed the 0.001 mm edge of an offset solid. A YZ section at X = 90,000.0005 mm displayed a hatched 0.0006 mm² cap and blocked face selection there. Hiding Section enabled the same pick and populated the Hole center at (90,000.016, 90,000.013) mm. |
| GEO-03, UI-03, UI-09, UI-10 | A single 90,000 mm wide part retained a 0.001 mm step in its surfaces, edges, and corners. The native app framed the end face and then its outer vertex with Fit Selection. In Top, Shift-clicking the other vertex reported a distance of 0.001 mm and an X delta of −0.001 mm. The measurement remained active when switching to Perspective with Blueprint visible and when fitting the whole body again. Hosted checks verified an open 0.001 mm through-slot in both Metal panes and selection against a section through a 0.0015 mm step. |
| UI-09 | The native inspector, viewport status, and Measure Volume all showed 6E-7 mm³ for the 0.001 × 0.02 × 0.03 mm solid. The hosted readout test also checked ordinary grouped volumes and exact zero. |
| UI-09, UI-10 | A native two-vertex distance on a 60 × 40 × 50 mm solid reported 87.749644 mm with exact X, Y, and Z deltas. At close zoom the dashed witness and value stayed visible in Perspective and Blueprint as the measured vertices left the frame. The hosted check verified near-plane clipping and drew vertex markers only for real visible endpoints. |
| UI-05, UI-08, UI-09, HIST-07 | In Top view of the native 100-plate STEP import, Shift-clicking empty space and hiding two unrelated plates kept the 15 mm witness and all signed deltas. Hiding one measured plate removed its endpoint and kept the other vertex marked. Undo showed the plate again. Shift-clicking its corner restored the 15 mm reading and reversed the sign of ΔX. The hosted check also covered an unrelated rename, a stale viewport callback, and Undo replacing measured geometry. |
| SK-08, SK-10, UI-06 | Trim highlighted the rectangle overhang and named its length constraint. Keep Span preserved the 70 mm length. Trimming removed the overhang and kept the horizontal relation. Trimming the circle against its diameter retained the 15 mm radius and fixed center. The 8 mm extrusion produced a 19,200 mm³ plate and a 2,827.433 mm³ half-round. Undo and Redo restored the two operations. Reopen and Edit Feature showed two solids, a combined volume of 22,027.433 mm³, and both individual volumes under Result bodies. The hosted preview check excluded independent stock from the feature result. |
| SK-05, SK-07, SK-08 | Shift-click selected two circles. Canvas Constrain offered Tangent, and applying it lowered the sketch from six to five degrees of freedom. The tangent glyph and ledger row appeared. The menu showed the remaining choices for that pair. On a line, the driving length field started at 30 mm, marked an invalid negative input, and accepted 28 mm. The ledger added Horizontal and the sketch reached three degrees of freedom. After an 8 mm extrusion and reopen, the solid measured 628.319 mm³ and the 28 mm canvas dimension still opened the ledger editor. |
| SK-05, SK-12 | Clicking the native lock marker at a circle's fixed center focused the X field in the sketch ledger. Changing X from 20 to 24 mm moved both the circle and the marker, with Y still at 15 mm and 0 DOF. Cancel Sketch kept the source fixture unchanged. The hosted layout check verified the leader and kept the point selection regions clear. |
| UI-04, SK-06, SK-07 | A second circle was drawn with its center at the previous location of a native radius annotation. The annotation moved and kept its leader. Clicking the new center selected the point and offered Fix Point. Hosted cases verify eight-point hit clearance, stable positions for clear labels, and relocation at the viewport edge. |
| UI-05, SK-01 | In the native editor, Escape cleared an unfinished arc and kept the 60 × 40 mm rectangle. Escape dismissed the driving-length popover with the edge still selected and dismissed a pending trim with the 74.654378 mm line dimension intact. Escape also returned from Solid inspection to the same draft. The finished centered-hole sketch extruded to 18,571.681 mm³ at 8 mm. The hosted check verified Escape during a pending rebuild preserves the draft and commits no revision. |
| GEO-04, SK-01, MOD-02, MOD-10 | Both ends of a full-turn revolved ring were selectable in the native app. With both ends selected, Sketch on Face and Hole were disabled. Selecting one end enabled both and opened a planar sketch. A Ø2 mm through hole reduced the volume from 6,333.451 to 6,314.601 mm³. Reopening restored the valid feature, volume, diameter, and depth mode. |
| GEO-02 | Hosted tests round-tripped formatted lengths and angles in US English, French, Arabic, Persian, and Swedish locales and rejected grouping separators. In the native app, typing Arabic-Indic digits into the Hole count and center fields saved a five-position pattern at (35.5, 20) mm. Reopen replayed 45,472.327 mm³ and restored both editable values. |
| GEO-05, SK-03 | The native app extruded a profile with a clockwise arc of radius 2,000 mm and sweep magnitude 0.000002 rad. Its STEP contained two circular edges and one cylindrical surface at radius 2,000 mm. Opening the STEP reproduced a 0.004 × 1 × 5 mm solid at 0.02 mm³. Hosted checks covered both sweep directions and verified the volume of sector profiles that crossed the circle seam. |
| GEO-05, SK-03, FILE-01 | The hosted three-point arc regression accepted both signed sweeps of magnitude 0.0000005 rad and a radius of approximately 40,000 mm. The profiles extruded to 0.06 mm³, reopened with identical sweep bits, and exported an analytic cylindrical surface in STEP. Collinear inputs still failed. |
| GEO-05, SK-10, MOD-01, HIST-04 | Two complementary arcs drawn with the native three-point Arc tool extruded 3 mm into one valid 1,040.45 mm³ solid. Hosted checks swept two analytic semicircles into a 12π mm³ solid, preserved separate lateral face references through native package replay, and accepted a distinct-circle tangent cusp at 15.219027549 mm³. True overlap, a second intersection near a tangent joint, and touching separate loops were rejected. |
| GEO-04, FILE-01 | A hosted test rotated stock by 30° and moved it to (90,000, 90,000, 0) mm. The solid remained inside the modeling envelope and the projected side-face origin exceeded 100,000 mm on X. A native package save and reopen preserved that frame, both the supported Sketch and Hole, and the exact cut volume. |
| AT-05 | Hosted tests imported the AP242 assembly with one plate definition, 100 names and placements, and 600 planar faces. They checked inch conversion, partial import confirmation and cancel, Undo, and a colored Union followed by STEP export and reimport. The native open and save panels round-tripped the bracket with the same volume and dimensions. |
| AT-05 | The native app imported and round-tripped `Tests/Fixtures/Exchange/colored-occurrences.step` through its Open and Save panels. Definition Red, Override Blue, and Override Green retained their displayed colors and a combined volume of 480 mm³. The hosted check verified one shared source definition, three occurrence paths, one rotated instance, each body's world bounds and colors, and 160 mm³ per body after reimport. Fixture SHA-256 is `bc9495effc36737220edd20eb2f86f8edc2a006344043e068a7dfe39eb57393b`. |
| XCHG-02, XCHG-04 | The native app displayed a three-solid STEP product with a red solid, a blue solid, and an uncolored solid. A second occurrence displayed all three solids in green. The six solids totaled 720 mm³. Hosted checks verify names, placements, volumes, colors, and ignored mixed per-face styles through native Save, reopen, and AP242 round-trip. |
| XCHG-02, XCHG-04 | A native STEP import used a part definition named `=> Shared Plate` and occurrences named `=> Override Blue` and `=>[0:1:1:2]`. All three names survived AP242 export and reimport at 480 mm³ total. The unnamed occurrence inherited the definition name. The hosted check verified the position and 160 mm³ volume of each occurrence. |
| AT-05, XCHG-01, FILE-01 | The native app opened `Tests/Fixtures/Exchange/mixed-units.step` and saved four bodies totaling 988 mm³. The inch plate measured 25.4 mm wide and preserved source scale 25.4 in its native package. All three metric occurrences preserved scale 1. Hosted checks verified each unit and scale on reopen and rejected conflicting, missing, and inconsistent contexts without changing the loaded model. Standalone checks imported OCCT-generated AP203 and AP214IS nested assemblies, verified their world bounds and per-occurrence volumes, and round-tripped them through AP242. |
| XCHG-01, FILE-01 | The native importer opened a three-solid AP242 assembly specified in decimetres and reported 480,000,000 mm³. Hosted checks cover decimetre, yard, and mil geometry and source factors through native Save and reopen, along with rejection of a named yard conversion carrying the wrong factor. |
| AT-05, XCHG-02, XCHG-03 | The native AP214 partial-import panel named `missing-maccad-sibling.step` as an external reference and reported one valid body and one skip. Cancel kept the empty model. Import Valid Bodies produced the 508 mm³ inch plate, and one Undo cleared it. The hosted test also verified that an existing readable STEP referenced by the file was skipped while the embedded plate still imported. |
| XCHG-03, HIST-06 | A native STEP file declared Left and Right, with Right's shape representation unresolved. The partial-import panel reported one valid body and one skip and named Right. Cancel left the model empty. Import Valid Bodies committed only the 120 mm³ Left body, and Undo cleared it. The hosted test also checked that canceling preserved an existing model and its revision. |
| UI-02, XCHG-01 | An explicit macOS Open request for the `.step` fixture launched MacCad directly into a new untitled document with four solids. Command-O then opened an uppercase `.STP` into a separate untitled document with one 508 mm³ solid. The same Open panel reopened the saved four-body `.maccad` package. |
| AT-06 | A native 1 × 1 × 1 in cube measured 1 in along an edge, 1 in² on a face, and 1 in³ for the solid. With inches still selected, the export sheet stated that STL coordinates are written in millimeters. The native export contained 12 outward facets, 0 to 25.4 mm bounds along all axes, and a signed volume of 16,387.063 mm³. The earlier native bracket export produced 220 triangles with consistent outward winding and 20,173.270 mm³ signed mesh volume. The 1.589 mm³ difference from the bracket's B-rep volume is the tessellation error on the circular hole. Hosted cancellation after staging preserved the previous STL bytes. |
| XCHG-05 | The native radius-1 mm NURBS sphere export contained 2,056 outward binary STL facets and 3,084 edges, each shared by two triangles. The maximum sampled interior change between exact radial normals fell from 0.560237 to 0.282381 rad when STL explicitly set both face and edge angular deflection to 0.25 rad. Display tessellation stayed at 690 facets in the standalone comparison. |
| AT-06, XCHG-05, XCHG-06 | The native app reported an STL precision error for a 0.001 × 10 × 10 mm plate translated to X = 90,000 mm and preserved the selected STL destination byte for byte. Its native STEP export reopened through OCCT at the original placement, width, and 0.1 mm³ volume. Hosted checks verified 12 STL facets for the same stock at the origin, rejection of a reversed facet, and outward normals and positive volume for a full-turn sphere. |
| XCHG-04, XCHG-05 | In the native export dialog, all three source bodies were hidden and Choose File was disabled until bodies were checked. Selecting Stock and Cutter Blank exported those two bodies at a combined 3,500 mm³ on STEP reopen. The STL contained 24 triangles with X bounds of 0 to 25 mm. The unselected Reference body at X = 45 mm was excluded and all three source bodies stayed hidden. Hosted checks also verified that moving a body after scope selection leaves the exported geometry frozen at the selected revision. |
| XCHG-04, XCHG-05 | In the native 100-plate STEP assembly, the hidden Plate-r0-c1 was found by name and visibility. Select Shown and Clear Shown changed that row while Plate-r0-c0 stayed checked. Selected only showed the two checked bodies and a 400 mm³ total with one hidden. The reopened STEP contained exactly those two names and 400 mm³. The source retained the Plate-r0-c0 selection and Plate-r0-c1 visibility. Hosted tests confirm the filtered checklist also supplies the same frozen scope to binary STL. |
| XCHG-04, XCHG-05 | After isolating Carrier B in the native nested fixture, **All Visible** offered three bodies at 480 mm³, and **Isolated Bodies** offered one at 160 mm³. Searching the checklist for `Carrier B` showed its assembly path and one occurrence. The isolated AP242 export reopened as one blue Stock Child solid at 160 mm³. The matching binary STL had 12 outward facets, the original (13, −6, 4) to (23, 2, 6) mm bounds, and 160 mm³ signed volume. Hosted checks verify that moving the source body after scope capture preserves its original placement in both exports. Both test windows closed and the files and scratch were removed. |
| XCHG-06 | The hosted test held the STEP writer on the geometry worker, invoked Cancel Export, and verified that the document immediately entered the canceling state while the worker remained busy. The existing destination retained its original bytes and the temporary staging directory was removed after the worker returned. |
| XCHG-06 | A second hosted STEP test canceled immediately after the coordinated rename. MacCad published the success path, retained the replacement bytes, removed the staging directory, and reimported the completed STEP. |
| FILE-03, XCHG-06 | STEP preparation has its own Importing STEP progress row and Cancel Import action. A hosted check held the STEP reader on the geometry worker. Cancel returned the document to idle while the reader was still busy. Releasing it published no revision and left Undo disabled. Native pointer acknowledgments are recorded below. |
| AT-07 | Hosted tests checked a pre-replacement `ENOSPC`, a competing save, Save a Copy with new identity and Undo, successful and failed Reload, session locking and a divergent snapshot. After an abrupt stop of the isolated native app, relaunch offered both the named bracket and the untitled STEP import. Both recovered windows saved under new names. The recovered STEP package embedded its 4,012-byte B-rep. |
| AT-07 | Hosted Reload rejected a required B-rep with one corrupted byte and unchanged length. A package with a matching checksum and unreadable B-rep was also refused with the import enabled or suppressed. The dirty model, saved package, body identity, and Undo and Redo remained available. A separate recovery check retained and reopened a divergent revision 10 snapshot when revision 11 occupied its original path. |
| FILE-07, AT-07 | One byte in a disposable imported B-rep changed externally while its manifest and package identity stayed intact. In the native app Save offered Save a Copy, Reload, and Cancel. Save a Copy rebound the window with four solids, the local centimetre edit, and working Undo. A fresh process reopened the copy at 0.988 cm³. Byte checks confirmed the original manifest and changed payload were untouched, and all four copied B-reps matched their manifest digests. |
| FILE-05, FILE-06, AT-07 | A two-document hosted Quit test preserved both existing recovery catalogs and a recovered document's original claim when the discard record could not publish. Aborting Quit immediately rescheduled that window's latest dirty revision. A second test kept a committed discard marker on disk while cleanup could not remove its catalog. Recovery refused the stale offer and still offered a new snapshot for the same session. A source B-rep change under the same manifest marked the recovery copy potentially divergent. In the native app, two disposable windows each reported a saved recovery snapshot. Discarding both on Quit removed both catalogs, preserved the original package manifests byte for byte, and exited the process. |
| FILE-05, FILE-07, AT-07 | The hosted single-window test prevented recovery cleanup from publishing while both a live snapshot and the original recovery claim existed. Failed Close and Revert kept both catalogs, and Save wrote the requested package while reporting the cleanup failure. Successful Revert removed both catalogs. An older Save preserved a newer recovery revision and rejected stale writes. In the native app, canceling Revert preserved the centimeters edit. Confirming Revert restored millimeters and cleared Undo. The subsequent Close dialog kept a new edit on Cancel and closed the window on Discard. The saved manifest kept its digest, and no recovery catalog remained for the test files. |
| FILE-05, FILE-06, AT-07 | Hosted checks denied recovery cleanup after a successful Save, then restored permissions. A clean window retried and removed the old recovery record while open. The clean Close path also attempted cleanup before closing. The saved native bytes were preserved. |
| UI-01, FILE-07, AT-07 | `Scripts/check-file-transactions.sh conflict` held two independent MacCad processes open on the same file generation before racing Save. The −9 mm Move / Rotate won. The losing process kept its +7 mm geometry and Undo, saved it under a new document identity, and reopened that copy at the expected bounds and volume. The winning manifest stayed byte-identical after Save a Copy. Both test hosts exited. Either process can win on a repeat run. |
| FILE-07, AT-07 | A hosted Save a Copy check refused the original package reached through a symlinked parent and verified that ordinary Save through the alias and saving to a separate package worked. A separate hosted check held Reload in the geometry worker. Save and Save a Copy were unavailable until validation finished, and the saved package kept its original generation and contents. |
| FILE-07, AT-07 | The native app published a revision 5 recovery snapshot for an inches edit over a saved revision 4 millimeter bracket. Revert restored millimeters, cleared Undo, and removed both that snapshot and its catalog entry. The saved package manifest retained its original SHA-256 digest. |
| AT-08 | The hosted test holds an OCCT job open, cancels its preview, starts a replacement, and changes display units in a second document before releasing the old job. Save a Copy during the replacement preserves the command, rebinds its preview to the new document identity, and leaves Undo isolated to each document. The coalescing test confirms rapid edits evaluate only the active and newest queued drafts and Save writes the committed geometry. In the native app, scrubbing a circular Hole pattern from four to six instances regenerated the preview and committed one editable feature. |
| UI-06, AT-08 | Dragging across the focused Extrude value changed the native preview from 10 to 14 mm and 32,500.443 mm³. With viewport focus, a second drag on the value reduced the preview to 12 mm. Clicking the value, typing 9, and pressing Return applied a 9 mm solid. One Undo restored the 8 mm solid, and Escape dismissed a later draft without changing it. |
| UI-06, MOD-07, HIST-07 | In the native plate, Move / Rotate previewed a 5 mm X move. Entering 99,999 mm exceeded the modeling envelope. The amber plate stayed at its last preview position, the inspector labeled it Previous preview, and Apply was disabled. Changing X to 7 mm enabled Apply and committed a valid move at the original 78,596.239 mm³ volume. Undo removed that feature. The hosted regression also verified that trying to apply the rejected input left the committed manifest intact. |
| UI-06, MOD-10 | Dragging the native Hole diameter changed it from 5 to 7 mm and kept both center coordinates intact. After setting the center to (45, 30) mm and the rectangular step to −12 mm, dragging the Columns value changed the count from two to three. Apply saved a valid blind Hole pattern at 17,994.414 mm³. Escape from a later Extrude preview preserved the saved pattern. |
| UI-06, SK-07 | In the native bracket sketch, dragging directly across the Width value changed it from 60 to 63 mm. Typing 65 and pressing Return updated the canvas, and finishing the sketch rebuilt the bracket at 20,171.681 mm³. Reopen retained 65 mm. Clicking the 65 mm canvas label focused the Width field. Typing 90 and pressing Escape restored the displayed 65 mm value and kept the sketch open. |
| UI-06, SK-07 | In the native Sketch ledger, one rightward detent took 120,000 to 120,001 mm. Two separate leftward detents returned to 120,000 and then reached 119,999 mm. The canvas annotation followed and reopening the finished sketch retained 119,999 mm. Hosted checks covered both line length and point distance and verified the radius and angle bounds. |
| SK-01, SK-03 | Inside an existing 60 × 40 mm sketch, Command-K showed the active Sketch tools. Searching for Circle and pressing Return selected it. A second Command-K followed by Escape preserved the circle center already placed on the canvas. The next click completed a circle, and Finish Sketch rebuilt the existing Extrude at 18,556.176 mm³. |
| UI-03, UI-04, GEO-05 | On the same 25 mm radius sketch fixture at the same high zoom, the previous canvas drew a chord about 24 screen points away from the circle's pick. The current canvas draws the visible arc at the analytic location. Clicking the stroke selected Circle 1 in the native sketch ledger. A hosted regression also covers clockwise arcs and disjoint visible portions. |
| SK-05, SK-07, SK-08 | In the native Sketch ledger, changing the driven R10 mm circle to R3 mm reversed its internal tangency with an R4 mm circle. The second center stayed on the same side at 1 mm separation. Entering equal radii diagnosed the attempted edit and retained the solved R3 geometry. The native Save a Copy reopened with the two radii and the Internal Tangent relation intact. Hosted checks covered equal-radius links and incompatible fixed centers. |
| SK-05, SK-07, SK-09 | Editing a tangent circle's center Y from 5 to −8 mm moved it across its construction line and retained 0 DOF in the native Sketch ledger. Finish Sketch rebuilt the cylinder from 628.319 to 1,608.495 mm³. Undo restored the original solid. The previous build rejected the same edit. Hosted checks cover a clockwise arc, a valid drag across the line, and an incompatible drag that holds the last solved geometry. |
| SK-05, SK-07, SK-08 | In the native Sketch ledger, an internally tangent circle accepted R9.999991 mm against R10 mm and retained one degree of freedom. Setting both radii to R10 mm was rejected. Setting R10.000001 mm succeeded, and Finish Sketch rebuilt the cylinder at 20.000002 mm outside diameter and 2,513.275 mm³. The hosted test checked the positive center separation and preserved direction for a clockwise arc at a large offset. |
| UI-01, UI-06, GEO-01 | Selecting the patterned Hole in the native feature trail showed its committed 2 mm diameter and blind depth, two circular instances, and 180° sweep with Edit Feature visible. Switching the document to inches showed 0.07874 in for the diameter and depth. Edit Feature retained the pattern, Cancel preserved it, and one Undo restored millimeters. After scrolling past the Hole parameters, selecting Cut returned to the top and showed the 2 mm reverse cut and its Edit Feature action. |
| UI-06, UI-10, SK-07, MOD-10 | The native Solid ledger took Extrude from 8 to 11 mm and Hole diameter from 2 to 3 mm through direct pointer drags. Apply committed the preview and one Undo restored each original solid. Clicking the Hole instance count focused its typed editor. Escape discarded a typed count of three. Blueprint showed two Ø2 mm holes, 2 mm depth, and a 10 mm pitch circle at the opening. In Sketch, direct X and Y drags moved the bracket anchor to (3, −2) mm with 0 DOF. Escape restored X after another unsubmitted entry, and the saved bracket kept its volume and both anchor coordinates. |
| UI-04, SK-04, SK-05 | The native Sketch selected the exact origin where it overlapped a construction line. Shift-clicking added it to a circle center and Concentric moved that center to the origin, reducing the sketch from seven to five degrees of freedom. The Entities ledger exposed the fixed Origin even in an empty draft. Hosted checks exercised the one-point tie and two-point separation. |
| UI-04, UI-10 | The hosted viewport regression checked that a pending section cap defers picks only in the clipped pane at Metal's exact divider column. Left-side shaded picks remained available. A completed empty section allowed picking to resume. The native split view switched to Section and reported 450.326896 mm² for the rotated stock. |
| UI-03, UI-10 | In the single-pane native YZ section at X = 38 mm, Fit framed the nearby retained stock and the 400 mm² cap. Moving the plane to X = 100 mm and flipping the kept side let Fit frame the distant body. Enabling Blueprint comparison let Fit frame the full model again. The hosted check also covers a tapered solid and a visible sketch circle cut by the plane. |
| UI-03, UI-04, UI-09 | In the native app, Fit Selection framed a sketch centered at X = 800 mm independently of the stock. On the selected stock, a single-pane YZ section at X = 15 mm fitted the retained solid and its 400 mm² cap. With Section off, one ambiguous underside face remained individually selectable and measured 1,120 mm². Hole and Sketch on Face stayed unavailable for that face. Hosted checks also cover clipped faces, edges, vertices and arcs, split comparison, and excluding anonymous edges from a modeling pick. |
| GEO-03, GEO-04, SK-01, MOD-10 | In the native app, a 45° rotation and a 90,000 mm move along both X and Y put the selected face's local X above 100,000 mm. A positioned circle at (127,309.220614, −4) mm solved with 0 DOF. A reverse Ø2 × 2 mm cut and a separate blind Hole reduced the solid from 19,200 to 19,187.434 mm³. After reopening, editing the Hole into two instances on a 180° sweep around (127,294.220614, −4) mm produced 19,181.15 mm³. The hosted test also checked a circular pattern from the sketch cut, a repaired Hole with local Y above 200,000 mm, unchanged world bounds, and native package replay. |
| UI-03, SK-01 | Starting another sketch on that 60 × 8 mm face fitted its perimeter and showed the three openings in an empty draft. Drawing directly on the face created a circle with three degrees of freedom. Cancel Sketch restored the committed body and its volume. The hosted outline check verified the four outer segments and each aperture contour. |
| MOD-01, MOD-10 | The native Hole editor showed an angle step of 359.99998° for two through-hole instances and saved the entered sweep at full binary64 precision. The resulting bracket measured 18,571.676 mm³. Hosted checks verified the endpoint, separate cuts, exact sweep replay, and the distinct spacing rule for a complete turn. |
| GEO-01, UI-06 | With display units set to metres, a native direct drag added 1 mm to a Move X value initially shown as zero. The saved package stored 1.000499 mm and preserved Y at −0.000215 mm, Z at 0.00125 mm, and the display unit. Hosted checks also covered exact values through Hole diameter, pattern spacing, Extrude thickness, and a Revolve scrub that retained the same rounded text. |
| GEO-01, SK-07, UI-06, MOD-01, MOD-10 | In the native app, `6 cm + 5 mm` created a 65 mm driving width. Extrude kept its draft open and marked the distance after `1 in / 0`. Replacing it with `1 in / 2 - 4 mm` enabled Apply and produced a 22,620 mm³ solid at 8.7 mm depth. The saved package contained numeric lengths of 40 and 65 mm and an 8.7 mm extrusion, and a fresh app instance reopened the same solid. Columns `(8 - 2) / 2` then previewed three blind holes. Hosted checks also cover angle arithmetic, localized input, unit incompatibility and fractional counts. |
| GEO-01, UI-06, MOD-01, HIST-06, FILE-01 | In the native Parameters editor, `wall = stock / 2` drove the extrusion expression `wall + 1 mm`. Changing `stock` from 8 to 16 mm changed Body 1 from 5 to 9 mm thick and from 12,000 to 21,600 mm³. Undo and Redo restored those states in one step each. The editor identified a `stock → wall → stock` cycle and disabled Apply. A fresh app instance reopened the 9 mm solid and the editable formula. Hosted checks verify persistent body identity and preservation of a custom 21 mm pattern step after a linked count shrinks to one and grows again. |
| GEO-01, SK-07, SK-12, MOD-01, HIST-06, FILE-01 | In the native app, `stock_width` drove the sketch width and extrusion depth, and `bore_diameter` drove the centered circle. Changing the width from 60 to 72 mm and the bore from 10 to 14 mm rebuilt the solid from 23,214.602 to 32,712.744 mm³ and changed its depth from 10 to 12 mm. One Undo restored the original solid. After Redo and reopening, the fully constrained sketch showed both formulas beside their solved values of 72 and 7 mm. Editing the width formula to `stock_width + 1 mm` solved at 73 mm, and sketch Undo restored the 72 mm formula. The hosted check also verifies fixed-coordinate bindings, same-value linking, body identity, and removal of a deleted entity's bindings. |
| GEO-01, SK-07, UI-06, HIST-06, FILE-01 | The native **Uses** list for `stock_width` showed its dependent parameter, linked sketch, and downstream extrusion. Renaming to the existing `wall` was rejected. Renaming to `plate_width` rewrote the dependent and sketch formulas while the solid stayed 60 × 40 × 8 mm and 19,200 mm³. Undo restored the old name and formula, and Redo and reopening restored the new ones. The Uses link opened the sketch, and an incomplete draft expression kept deletion disabled. Hosted checks verify unchanged body and mesh identities, file replay, complete identifier matching, scientific notation, and protection against name capture. |
| GEO-01, UI-06, HIST-06 | In the native app, a 60 × 40 mm stock sketch used `stock_depth` as the extrusion distance. Its 12 mm proposal showed 28,800 mm³ in amber and **Current** showed the committed 19,200 mm³ at the same orientation. Editing to 15 mm updated the proposal to 36,000 mm³. An incomplete expression kept that result visible as **Previous preview** and disabled **Apply**. Cancel restored 19,200 mm³. Applying 12 mm and undoing once restored 19,200 mm³ again. The hosted check also verifies that Save a Copy writes the committed dimensions and the rebound draft can still be previewed and applied. The native walks closed both test instances and left the hosted scratch directory empty and the recovery inventory unchanged. |
| MOD-11, HIST-05, HIST-06, FILE-01 | In the native **Body Pattern** command, an XY rectangular pattern accepted a −75 mm column step and **Fit Pattern** framed the source with its preview copy. A circular pattern at (−10, −10) mm with four positions and a −270° sweep showed a −90° step and three amber copies totaling 57,600 mm³. Apply preserved the source, Undo removed the three copies, and Redo restored them. Changing the source extrusion from 8 to 10 mm rebuilt four solids at 96,000 mm³ and kept the copy named Quarter Turn. Reopening preserved the four bodies, the name, and the editable pattern values. Hosted checks cover signed XY and XZ placements, source color, and restoration of a hidden named copy and its downstream feature after a linked row count increases. The test app exited and the scratch package and files were removed. |
| MOD-11, UI-04, UI-06, HIST-04, HIST-05, FILE-01 | In the native app, Body Pattern selected Face 6 of a flange tilted 30° about X. Look at Pattern Plane framed the face and exposed its local axes. A nearby viewport click snapped both center coordinates to zero. Four positions over −270° produced three new standoffs at −90° steps, totaling 353.429 mm³. Moving the flange 5 mm along X moved the array with the face centroid while keeping the source standoff and Leading Copy. Undo, Redo, and reopening preserved the expected placement and editable face and sweep. In a second package with the original support suppressed, Replace Reference assigned the earlier flange cap through Choose Face. The pattern recovered with the same source and all three copy UUIDs and names. Hosted checks verify analytic oblique placements, signed local rectangular steps, updated face normals, exact center snapping, and canceling a pending face lookup. Xcode passed 370 tests in 72.7 seconds with three standalone drivers skipped. All test instances exited, scratch and new system temporary files were cleared, and removing the empty test lock restored the recovery baseline. |
| MOD-12, UI-06, HIST-05, FILE-01, XCHG-05 | In the native app, **Mirror Body** reflected the offset bolt-circle bracket about the YZ datum at −15 mm. **Fit Mirror** framed the original and its 21,235.516 mm³ copy. Replacing the datum with the source's right face and entering 8 mm moved the mirror to that side and retained the copy named Handed Copy. Escape during a new face pick restored the existing preview. Undo returned to the offset datum, and Redo restored the face. Reopening showed both bodies totaling 42,471.033 mm³, the saved face reference, and the editable 8 mm offset. Hosted checks cover a signed named offset, a rotated support face, stable copy identity and color, and twelve outward STL facets. The test app exited, temporary files were removed, and the recovery inventory matched its baseline. |
| MOD-13, UI-06, HIST-04, HIST-05, FILE-01 | In the native app, **Split Body** centered the YZ datum at 30 mm on a 60 × 40 × 8 mm plate. **Fit Split** framed two proposed 9,600 mm³ halves. A 25 mm offset showed 8,000 and 11,200 mm³. A tangent offset of 60 mm kept that preview, marked the offset field, and disabled Apply. Applying 35 mm gave 11,200 and 8,000 mm³ and added Body 2. Undo restored the original stock and Redo restored the split. Picking the right face and entering −40 mm produced 6,400 and 12,800 mm³. Save and reopen preserved both bodies, the persistent face, and the editable offset. Hosted checks also cover formula-driven offsets, downstream sketches supported by both new cut faces, rotated support from another body, and rejection of disconnected halves. The full Xcode run passed 320 tests and skipped three separately invoked drivers. The test app exited, test scratch was empty, and the recovery inventory matched its baseline. |
| UI-12, SK-01, MOD-11, HIST-07 | **Measure Angle** in native Command Search reported 90° between the chamfered plate's perpendicular face normals, a 90° supplement, and a 90° angle between straight edges. The inspector gave selection guidance for extra edges and Undo stayed disabled. Cancel Sketch after Solid inspection returned to the selected Stock Outline. In a circular Body Pattern, Return left Pick Center on Datum active with Preview disabled. Escape restored the previous five-copy preview and Apply. Hosted checks measure 150° between rotated face normals and 30° between straight edges, reject curved picks, restore sketch selection, and return to the last settled preview if the latest scrub fails. The test app exited, scratch was empty, and the recovery inventory matched its baseline. |
| MOD-14, UI-06, HIST-04, HIST-05, FILE-01 | In the native app, a 2 mm Shell opened the end cap of a 60 × 40 × 20 mm rectangular blank and left 11,712 mm³. A 20 mm thickness preserved that preview and disabled Apply. The same thickness opened the start cap of a rounded blank with corner radii of 3, 4, 5, and 6 mm and left 11,458.77 mm³. A 3 mm wall on the rounded blank also preserved the previous preview. Both shells kept their outside dimensions. A 5 mm through hole on each cavity floor stayed Valid after increasing the original extrusion from 20 to 24 mm. Undo, Redo, and reopening preserved the respective 13,208.73 and 12,907.429 mm³ rebuilt parts, the original body UUIDs, and each floor support. Hosted checks verify formula-driven thickness, collapse diagnostics, exact cap selection, and stable floor provenance. The full Xcode run passed 326 tests and skipped three independently invoked drivers. MacCad exited, scratch was removed, and the recovery inventory matched its baseline. |
| MOD-14, UI-03, UI-06, HIST-04, HIST-05, FILE-01 | In the native app, Shell used `wall = 2.5 mm` on a Ø40 × 18 mm blank and previewed 7,706.719 mm³. Look at Opening faced the end cap from Top. A 20 mm thickness left the previous preview visible and disabled Apply. A Ø5 mm through hole in the cavity floor left 7,657.632 mm³. Raising the blank to 22 mm rebuilt the hole on the same floor and produced 8,835.729 mm³. Undo, Redo, and reopening preserved the expected geometry and wall formula. The 25° rotated obround opened from the start cap with a 2.5 mm thickness and 7,490.592 mm³. Look at Opening faced it from Bottom, a 12 mm thickness retained the earlier preview, and its centered YZ section measured 140.680685 mm². Reopening preserved the valid shell, and both parts retained their original body IDs. Hosted checks also cover the exact bore diameter, wall and floor geometry, collapse, rejection of an annular blank, and camera behavior on an invalid draft. Xcode passed 368 tests in 73.3 seconds with three standalone drivers skipped. All test instances exited and scratch was empty. Removal of one empty test lock restored the recovery baseline. |
| MOD-15, UI-04, UI-06, HIST-04, HIST-05, FILE-01 | In the native app, two 20 × 10 mm pockets used **To Face** with a 25 mm column step and a face on an independent stop. Raising the stop from 8 to 12 mm changed the stock from 44,800 to 43,200 mm³. The Cut stayed Valid and preserved the stock UUID through Undo, Redo, and reopening. A 20 × 10 mm rib used a face tilted 30° and previewed 6,154.701 mm³. Raising the tilted stop by 5 mm rebuilt the same rib at 7,154.701 mm³. Reopening preserved the reference, and the named face menu reproduced the result. Hosted checks cover Reverse Join, termination on the target itself, replacement of a suppressed end face, and cap-attached sketch replay through Fixed Depth and To Face edits. The full Xcode run passed 330 tests and skipped three independently invoked drivers. Test instances exited, scratch was removed, and recovery was unchanged. |
| SK-14, GEO-04, UI-06, HIST-04, HIST-05, FILE-01 | The native sketch used `stand_off` as its plane offset. At 12 mm, Solid inspection showed the uncommitted outline above the original plate. A 100,001 mm entry left the 12 mm placement intact. Finish Sketch rebuilt the plate, Undo restored zero, and Redo restored the linked 12 mm offset. Editing `stand_off` to 18 mm in Parameters showed the moved solid in Proposed and the earlier position in Current at the same camera angle. Both showed 19,200 mm³. Save and reopen preserved the 60 × 40 × 8 mm solid, its body UUID, the unshifted XY frame, and the editable 18 mm formula binding. Hosted checks cover all signed datum axes, a rotated face support, downstream cap references, legacy zero offsets, and concurrent sketch edits. The full Xcode run passed 334 tests and skipped three independently invoked drivers. MacCad exited, scratch was removed, and recovery was unchanged. |
| MOD-16, UI-06, HIST-04, HIST-05, FILE-01 | The native Loft joined a 40 × 30 mm rectangle to an offset 20 × 10 mm rectangle. Moving the outlet plane from 20 to 25 mm rebuilt the solid from 12,666.667 to 15,833.333 mm³. Undo restored the first volume. Redo and reopening restored the second. Adding an intermediate circle changed the round Loft from 7,665.486 to 5,403.539 mm³. An empty section and a nonmonotonic order each kept the previous solid visible and disabled Apply. Reopening preserved the three selected sketches in order. Edit Sketch opened the focused middle section and Cancel Sketch returned to the Loft inspector. Hosted checks cover cap references and body identity after source edits, reversed order, and reopening. The full Xcode run passed 339 tests in 72.3 seconds with three independently invoked drivers skipped. Both test instances exited, test scratch was empty, and the recovery inventory matched its baseline. |
| MOD-17, UI-06, HIST-04, HIST-05, FILE-01 | The native Sweep traced a tangent line–arc–line path from a 4 mm radius circle and previewed 2,699.657 mm³. A 2 mm wall linked to `tube_wall` gave 2,024.743 mm³. Entering a 4 mm wall kept the prior preview and disabled Apply. Changing the linked path length from 18 to 24 mm gave 2,250.937 mm³ in Proposed and 2,024.743 mm³ in Current. Undo restored the first tube volume. Redo and reopening restored the second. The reopened tube had three stored path segments and retained the wall formula. Looking straight at the section showed an open bore and 37.699112 mm² of material. The final build highlighted the lead over the coincident datum and applied a fresh 25 mm path-length preview at 2,288.636 mm³. Hosted cases verify exact cylinders and tori, persistent cap references, blocked path repair, and rejection of intersecting routes. Xcode passed 346 tests in 73.3 seconds with three separately invoked drivers skipped. Every test instance exited, no new MacCad temporary entries remained, and the recovery inventory matched its baseline. |
| SK-15, MOD-17, UI-06, HIST-03, HIST-05, FILE-01 | In the native app, picking between two angled lines updated the selected path and plane guide. Start and End moved the guide to the matching endpoints. A fully constrained 4 mm circle at the End gave Sweep the earlier sketch and first segment automatically, producing 251.327 mm³ along a 20 mm line. Moving the linked endpoint shortened the line to 13 mm and rotated the section, giving 163.363 mm³ in Proposed. Current kept 251.327 mm³. Undo, Redo, and native reopening restored the expected results. Suppressing the original path blocked the section and Sweep. Reattaching the existing section and Sweep to the alternate path reproduced 163.363 mm³, and reopening retained the alternate segment and End reference. Hosted checks also cover arc orientation, signed offsets, lost segments, and stable body identity after source edits. Xcode passed 350 tests in 73.6 seconds with three separately invoked drivers skipped. Every test instance exited, scratch was empty, and the recovery inventory matched its baseline. |
| SK-16, UI-06, HIST-03, HIST-05, FILE-01 | The native picker rejected a nonparallel face and a coplanar face before previewing a pair with 20 mm separation. An 8 mm circle on the midplane cut a 10 mm deep pocket in 50 × 30 × 20 mm stock, leaving 29,497.345 mm³. Raising the linked stock and support to 28 mm gave a 14 mm pocket and 41,296.283 mm³ of stock. Undo, Redo, and reopening restored the expected geometry. Suppressing the independent support blocked the sketch and Cut. Replacing that face with the stock cap kept the other reference and recovered 41,296.283 mm³. The reopened sketch listed both saved stock cap references in order and stored its unshifted origin at Z = 14 mm. The Cut retained the stock body UUID. Hosted checks cover oblique supports, independent face movement, signed offsets, and saved frame orientation. Xcode passed 354 tests in 71.3 seconds with three separately invoked drivers skipped. Every test instance exited, scratch was empty, and the recovery inventory matched its baseline. |
| SK-17, UI-06, HIST-03, HIST-05, FILE-01 | The native picker accepted Face 6 and its straight Edge 4, with the zero-degree guide on the cap and an arrow along the directed hinge. Entering 181° retained the previous guide and disabled Open Sketch. A 6 mm circle with a 12 mm extrusion at the named 30° angle produced 339.292 mm³. Raising the hinge from 20 to 26 mm and changing the angle to 60° changed the solid bounds from 6 × 11.196152 × 13.392305 mm to 6 × 13.392305 × 11.196152 mm at the same volume. Undo, Redo, and reopening restored the expected solid. Suppressing the original support blocked the sketch and extrusion. Replacing the face and edge on the alternate body recovered the solid and preserved the `tab_angle` link after reopening. Return opened a −30° draft from the angle field, and Cancel Sketch retained the saved 60° formula. Hosted checks cover exact directed edges under rigid moves and rejection of nonincident and circular references. Xcode passed 358 tests in 71.1 seconds with three separately invoked drivers skipped. All test instances exited, test scratch was empty, and removing the walkthrough’s empty recovery lock restored the baseline. |
| SK-18, UI-06, HIST-04, HIST-05, FILE-01 | The native picker rejected a perpendicular edge and previewed Edge 4 of a 60 mm stock face on a sketch offset 12 mm. Escape retained the draft, including unsubmitted dimension text. The linked midpoint fully constrained a circle whose 5 mm extrusion previewed 251.327 mm³. Widening the stock to 80 mm moved the circle center from X = 30 to X = 40 mm with the extrusion Valid. Undo, Redo, and reopening restored the expected center and the saved link. Replacing Edge 4 with Edge 10 previewed and moved the circle to Y = 40 mm. In a second package, suppressing the source blocked the sketch and pin. Replace Reference exposed the unavailable edge, and Make Independent restored the pin at the saved location. Hosted checks also verify rejection of forward references, duplicate links, and a collapsed link on replay. Xcode passed 363 tests in 72.3 seconds with three standalone drivers skipped. All test instances exited, no test scratch or new system temporary files remained, and removal of an empty test lock restored the recovery baseline. |
| SK-18, SK-05, HIST-04, FILE-01 | The native picker previewed the bore rim at (10, 12) mm with a 3 mm radius on a sketch offset 12 mm. Concentric and Equal Radius fully constrained a 6 mm pilot extrusion. Changing the bore to R5 grew the pilot from 169.646 mm³ to 471.239 mm³, with Undo, Redo, and reopen giving the expected result. The arc picker saved an analytic 25 mm semicircle with distinct endpoints at X = −25 and 25 mm and a −180° sweep. It rejected an oblique selection and a straight-edge replacement. Hosted regressions verify exact arc trims under opposing normals, rejected drags on a linked arc, stable lock identity, concentric and equal-radius replay, and prior straight-edge links. Xcode passed 365 tests in 72.4 seconds and skipped three standalone drivers. All test instances exited, scratch and new system temporary files were cleared, and recovery matched its baseline. |
| UI-13, UI-12, HIST-06 | The swept elbow showed no periodic seams or tangent joins in Shaded or Blueprint by default. View → Show Tangent Edges drew both smooth joins continuously in Isometric and Top. With the toggle off, Length mode made the outer join available and measured 25.132741 mm. In the Blueprint split, the XZ section at Y = 12 mm measured 37.699112 mm². The solid volume stayed at 2,024.743 mm³ and Undo stayed disabled. Hosted checks cover visible-edge picking, a shallow crease, retained cap rims, exact measurements, and alignment with the face mesh before and after rotation. Xcode passed 361 tests in 72.6 seconds and skipped three separately invoked drivers. All test instances exited, scratch was empty, no new MacCad files remained in system temporary directories, and the recovery inventory matched its baseline. |
| UI-10, UI-13 | The native Blueprint pane traced the outside of a 50 mm analytic sphere translated 90,000 mm along X. Moving the divider from 50% to 32% shaded cropped the outline without adding a vertical ink line. The same sphere retained its hatched section and reported 1,963.495408 mm². In Front view the 76 mm torus showed both its exterior and the open bore, with no periodic seam. Undo stayed disabled in both documents. The hosted Metal check confirms the sphere's contour in both palettes, unchanged shaded pixels, and the original Section styling. Xcode passed 361 tests in 71.2 seconds with three separately invoked drivers skipped. All test instances exited, test scratch and new MacCad temporary files were cleared, and recovery matched its baseline. |
| UI-11, HIST-06 | In the native app, four 60 × 40 × 8 mm bodies were spaced 30 mm apart in a rectangular pattern. **Check Interference** reported 9,600 mm³ for the first two and **Fit Pair** framed the blue and amber operand outlines and red shared-volume outline. Section clipped the overlap guide on the Blueprint side. Choosing the first and third bodies reported contact. Clicking the first and Shift-clicking the fourth reported 30 mm of clearance along X with a closest-point witness. The saved manifest digest stayed unchanged, all four solids remained at 76,800 mm³ in total, and Undo stayed disabled. Hosted checks cover changed selections, named hidden bodies, disconnected overlap regions, and byte-identical operand B-reps. Both app instances exited and scratch was removed. |
| UI-04, UI-06, MOD-11, FILE-01 | **Look at Pattern Plane** faced the XZ datum. Clicking near its origin snapped both center coordinates to zero, and Escape from a subsequent pick restored the three-copy preview at that center. In the Blueprint pane, Section hid the datum and the same click left the picker active at zero. Turning Section off accepted the click at X = 20.914678 mm and Z = −11.754966 mm, moved the center marker, and rebuilt the 57,600 mm³ preview automatically. Apply, Save, and reopen preserved the chosen plane, four bodies, and the editable coordinates. The hosted check covers stale and edge-on clicks and preserving coordinates finer than the current display unit can show. The test app exited, the recovery inventory matched the baseline, and scratch was removed. |
| SK-05, SK-13, MOD-01, GEO-01, FILE-01 | In the native sketch ledger, **Dimensioned Slot** added a fully constrained slot at (10, 12) mm with 25 mm between cap centers and a width linked to `slot_width`. Two through slots 15 mm apart left 15,195.752 mm³ in the 60 × 40 × 8 mm stock. Changing the parameter from 8 to 10 mm previewed 13,943.363 mm³. Apply, Undo, and Redo updated both cuts together. Reopening preserved the solid, both analytic caps, 0 DOF, and the radius formula `(slot_width) / 2` evaluated at 5 mm. Hosted checks cover both slot directions, tangent joints after editing the driving dimensions, the original body identity, and package replay. The test app exited and its scratch and recovery entries were cleared. |
| FILE-01, MOD-10 | A hosted edit preserved the placement rule, valid state, and cut volume of an older Hole centered over the opening in a counterbore seat. Moving that center required the current trimmed-face rule and produced a field error while preserving the committed solid. |
| HIST-04 | In the native app, suppressing Move / Rotate blocked its supported Sketch and Hole. Replace Reference restored the sketch on the earlier top face and transferred the blind hole to the bottom face without changing its center, diameter, or 5 mm depth. The hosted round-trip also verifies repairing a sketch onto a perpendicular face, excluding later body versions, and rebinding a patterned hole onto another earlier body. |
| UI-03, UI-04, UI-09, HIST-04 | For a blocked patterned Hole, native Replace Reference showed the saved +Z plane at 10 mm. The raised body's opposite faces both measured 1,568 mm². Their centroids differed in Z at 16 and 26 mm, and Look at Face switched to the outward Bottom and Top views. Applying the upper face kept the 4.75 mm hole diameter and produced a Valid 15,454.37 mm³ solid. Undo restored the Blocked state. The hosted check also verifies that an earlier face's measurements clear when the selection changes. |
| HIST-04, HIST-05 | In an older native package, adding a Ø6 mm opening to the stock sketch kept both downstream Holes Valid and changed the volume from 28,572.235 to 28,232.943 mm³. Undo, Redo, and reopen preserved the same body and both original support keys. Deleting the opening restored 28,572.235 mm³ with both Holes still Valid. Hosted checks confirmed the same behavior when removing an existing inner loop and when returning a full-turn Revolve to a partial sweep. Replacing the stock's outer-loop entities blocked the dependent Hole. |
| AT-12 | Native accessibility-tree checks found the named body, visibility controls, subshape selection, the transform fields and modeling buttons. Selecting a named edge and pressing Measure reported 8 mm. The oversized Chamfer exposed a text error, and Escape left the committed geometry visible. VoiceOver-only navigation and increased-contrast acceptance remain open. |
| AT-13 | `Scripts/check-file-transactions.sh preview` kept two independent MacCad processes alive at the Save checkpoint. The reader reopened the exact saved generation at revision 26 with 26 valid features and X bounds of 7–107 mm. The writer retained the same valid uncommitted 27-feature preview at X bounds of 26–126 mm while the reader reopened the file. In the native app, Continue Editing retained a valid Fillet preview. Cancel Command and Close discarded a later 0.5 mm preview and offered Save, Discard, and Cancel for the committed edit. Cancel kept the window open with the applied 0.4 mm fillet. Save and Close quit the app. Reopening in a separate process replayed the 0.4 mm fillet at 11,430.393 mm³. In a copy with a read-only parent folder, a failed Close save offered Save a Copy and Cancel. Cancel kept the dirty 0.6 mm fillet and its Undo entry. Discard then closed the window with the saved package intact. |
| AT-14 | Hosted tests rejected sparse manifests above 32 MiB and sparse imported payloads above 256 MiB before B-rep loading. A synthetic 1.25 GiB declaration and a 10,001-entry manifest were rejected. A sparse oversized derived cache was ignored and the 25-feature plate recomputed. |
| FILE-02, AT-07 | Hosted Open and Reload rejected a checksum-consistent imported payload containing two solids, including when the import was suppressed. A failed Reload kept the current dirty geometry and Undo/Redo. A translated and rotated legacy wrapper containing one solid retained its bounds, volume, and all 26 face, edge, and vertex keys derived from the original payload bytes. |
| FILE-08, XCHG-01 | A hosted STEP check used synthetic declarations for previously embedded geometry. A real inch-plate import filled the remaining space exactly, and a repeated import failed against the shared 1 GiB package limit. The commit preflight also rejected an added byte at the limit. |
| XCHG-04, AT-05 | Native STEP export and reopen retained Stock A and Stock B, two coincident solids totaling 320 mm³ that shared one B-rep payload in the native package. The hosted round-trip also verified their distinct red and blue colors, exact world bounds, and 160 mm³ per body. |
| HIST-06, HIST-08, FILE-02 | The native app deleted First Import from a package where two STEP features shared one payload. Second Import and Stock B stayed Valid at 160 mm³. Undo restored both features and both bodies at 320 mm³. The hosted check also verifies that suppressed imports retain their payloads and that deleting the final reference removes its payload record and bytes. |
| XCHG-04, UI-01 | Selecting Disjoint Extrusion in the native navigator preselected Left Bracket and Right Bracket in the STEP checklist while Independent Stock stayed unchecked. All Visible still offered all three bodies. Hosted checks covered both formats and navigator and viewport selections. |
| XCHG-02, AT-05 | The native app imported direct and nested STEP occurrences at identical world bounds. In each fixture toggling body visibility showed the three bodies' own red, blue, and green colors. Hosted round-trips checked names, colors, dimensions, and 160 mm³ per body. A face-only override preserved the base body color on that instance and kept the other instance's uniform override. |
| XCHG-03, AT-05 | A nested STEP import in the native app reported three valid and three omitted parts, naming the missing screw under each of Carrier A, B, and C. Cancel preserved the existing 19,634.954 mm³ solid. Import Valid Bodies added three stock instances, and one Undo restored the original document. Standalone checks also covered an omitted placement and de-duplication against empty-shape and external-reference diagnostics. |
| MOD-05, HIST-04 | The two longitudinal edges of a semicircle extrusion were independently selectable in the native Chamfer editor. A 1 mm chamfer on either edge produced 19,624.889 mm³, with Undo restoring the 19,634.954 mm³ base solid between checks. The hosted test reordered the arc and chord, changed their size, and confirmed both endpoint-derived references and the existing Chamfer through save and reopen. The old ambiguous key still failed to resolve. |
| MOD-01, MOD-05, HIST-04 | In the native app, a Chamfer applied to Edge 21 on the copied position of a circular semicircular Cut. The expanded rectangular Cut and its Chamfer reopened as Valid at 23,246.421 mm³. Hosted replay tested both copies' longitudinal references through grid expansion and a circular sweep edit, preserved the earlier rim keys, and saved and reopened both chains. |
| MOD-05, MOD-07, HIST-04 | The native editor opened a historical Chamfer with two legacy Cut rim references and accepted a distance-only edit from 0.3 to 0.45 mm, reducing the volume from 23,747.485 to 23,745.937 mm³. Undo restored the original solid and distance. Hosted checks verified the same stored keys and historical tangent rule after Apply. |
| SK-05, SK-07, HIST-03 | In the native sketch editor, selecting the two arc endpoints and applying a 15 mm driving distance moved a radius-10 semicircle onto the minor branch with one degree of freedom. Finish rebuilt the 8 mm extrusion from 1,256.637 to 281.587 mm³. Hosted checks covered both sweep signs, a preceding major branch, a near-diameter edit, and an impossible chord that preserved the solved sketch. |
| SK-04, SK-05, SK-07 | In the native editor, expanding Arc 1 listed its start at (40, 30), end at (20, 30), and center at (30, 30) mm. The start and end stayed individually selectable where they coincided with the chord. Selecting both from the ledger and applying 15 mm left one degree of freedom. Finish rebuilt the extrusion at 281.587 mm³, and the saved package recorded a distance between the arc's own start and end. |
| SK-07, SK-09 | A hosted check dragged fixed-length line and arc endpoints to the exact opposite side of their anchors, including at a sketch offset of 90,000 mm. It checked both arc endpoint roles and sweep signs and retained the preceding solved geometry for an impossible drag. |
| SK-09, SK-11 | In the native sketch canvas, dragging an anchored 40 mm construction axis across its fixed point moved the handle to the feasible side within one screen point of the cursor. A drag farther out kept the last endpoint. Finish Sketch rebuilt Quarter-turn Revolve as Valid at 415.841 mm³. Hosted checks verified that the nearby solve also works for a tangent circle on a locked line, keeps driving constraints and degrees of freedom, and preserves the last valid geometry for a farther miss. |
| UI-04, SK-09, MOD-01 | A native sketch drag started on a line five screen points from a circle center and left the center at (25.368664, 26.428571) mm. Grabbing the center three points to its right and dragging 32 points right and 20 up moved it to (29.792627, 29.193548) mm. Undo and Redo restored both positions with seven degrees of freedom. After marking the line as construction, the circle extruded 8 mm to a valid 972.72 mm³ solid. Hosted checks cover stable curve ties, point priority, and the preserved grab offset. |
| MOD-01, HIST-04 | The native editor applied seven centered circular Cut instances over 0.000001 rad. The blind cut measured 23,528.761 mm³ and kept Floor Layout Valid. Through All measured 23,214.602 mm³. Hosted checks verified both opening rim references, the saved blind-floor reference, concentric annuli, and distinct cutting geometry with a 0.001 mm offset. |
| MOD-01, HIST-04 | A native two-instance circular Through All Cut with a 10 mm offset from its pivot accepted a sweep edit to 0.0001 rad. Apply, Save, and reopen kept one Valid solid at 23,214.502 mm³. The hosted check verified the analytic volume and face area for both sweep signs and kept a sketch supported by the original top face. |
| UI-04, UI-06, MOD-01 | In the native Top view, the circular sketch cut showed both semicircular outlines and its pivot before Preview, even with the sketch behind stock. Escape canceled center picking and left the inspector open. A viewport click moved the center to (19.992364, 25.035689) mm. Apply produced a valid 23,497.345 mm³ solid. Switching the draft to Rectangular showed two outlines at a 15 mm X step before Preview. Hosted tests cover exact solved-point snaps, stale picks, signed layouts, and plane picking in both viewport lenses. |
| UI-09, UI-10 | In native Measure Distance, sectioning a 60 × 40 × 8 mm plate at Y = 20 mm clipped the 40 mm witness line and showed only the retained vertex ring. Flipping the section moved the ring to the other vertex and left the inspector reading and signed Y difference unchanged at 40 and −40 mm. The Blueprint split also kept the uncut shading while clipping the section-side witness. The inspector retained the diagonal reading of 72.111026 mm in both split section directions. |
| UI-03, UI-09, UI-10 | On the native 100-plate STEP import, the XY cut at Z = 1 mm reported 10,000 mm² total and 100 mm² for Plate-r0-c0. The body row highlighted only its cut. Look at Cut moved it into the right-hand section pane below the expanded controls. Undo still removed the import in one step. Hosted checks verify the focused cap color, unchanged shaded pixels, and framing inside the clear region of an uneven split. |
| GEO-05, UI-04, UI-10, XCHG-02 | In the native rotated STEP bracket, **Align to Selected Face** placed the plane at zero depth. At 5 mm inward, **Look at Section** showed the round bore open in a hatched 2,286.902664 mm² cut. **Flip Section** preserved the depth and area in Blueprint while the shaded side showed the complete 22,869.027 mm³ body. Switching back to XY restored the world offset field and a 456.119591 mm² cut. The hosted regression also verifies face selection by mesh ordinal, the plane and cap near the modeling envelope, cap occlusion, and preservation of the document revision. |
| FILE-05, FILE-06 | The isolated native Recovery Center offered Recoverable Plate in a catalog that also contained a valid discard for another snapshot and two malformed markers. Recover opened the 25-feature part with centimetre units and one 78.596 cm³ solid. Saving the recovered copy recorded a fresh document identity, and the original remained in millimetres. |
| FILE-07, AT-07 | A hosted Save check changed a required B-rep in place at the final replacement checkpoint, with its byte count and manifest unchanged. Save reported a conflict and retained the external bytes. Restoring the original geometry allowed Save and reopen to complete. |
| UI-10, MOD-04, MOD-10 | A native Blueprint callout followed the selected Hole after a 90° Z rotation and a translation of (50, −20, 0) mm. Reopening showed four Ø4 mm holes, Ø8 mm countersinks at 90°, and a 29 mm pitch circle on an actual moved rim. A separate R1 mm callout followed a fillet moved 12 mm in X. Hosted checks verified rotated counterbore rims through two rigid moves, retained fillet faces, and removal of the earlier callout after a new cut. |
| UI-10 | The native Solid viewport showed **Blueprint** beside **Section** with the comparison closed. Clicking **Blueprint** displayed a checkmark and the shaded and linework panes. Opening **Section** retained the shaded left pane and displayed a hatched 480 mm² cut through the plate on the right. Closing Blueprint hid the divider and cleared its checkmark. |
| UI-10, GEO-05 | In native Section, an XY slice through the relocated spline sphere at Z = 92,000.65 mm reported 1.81427 mm². A slice at Z = 92,000.999999 mm reported 0.000006 mm², and the exact tangent plane at Z = 92,001 mm reported no material. The saved manifest and payload digests stayed unchanged. The hosted check compares the analytic area and exact cap placement and verifies that Section leaves the source B-rep encoding byte-identical. |
| HIST-02, HIST-03, MOD-01, MOD-02 | An open-profile pocket in the native app initially showed Failed. Unsuppressing Earlier Pocket opened a review that named it as the consumer of the stock version and showed Main Pocket as Blocked. Cancel restored the previous view. Suppressing Stock Plate reported the unavailable target, and Undo restored valid stock and the actionable open-profile error. Hosted checks cover fixed and through-all Extrude Cut, Revolve Cut, replay, and Undo. |
| FILE-05, FILE-07, AT-07 | Hosted checks preserved unfamiliar files created at the final replacement checkpoint in the package root, geometry directory, and cache directory. Save reported a conflict and kept the previous revision in each case. A symbolic link named like a recovery discard marker remained unread and could not hide an eligible snapshot. |
| MOD-10, UI-04, GEO-01 | In the native Hole editor, Pick X Step rejected a point directly across from the seed in Y, marked the column field, and kept the picker active. Picking points for X and Y set signed steps of −24.266949 and −16.389719 mm while the seed stayed in place. Four blind counterbores previewed at 18,500.996 mm³ and stayed editable through Apply, Save, and reopen. The hosted check verifies exact signed spacing in a rotated face frame with inches displayed, rejecting the wrong face, Escape, and preserving the values in the native record. |
| MOD-10, HIST-04 | In the native Drilled Pair editor, changing column spacing from 33 to 30 mm moved the copied blind-hole floor entirely inside the stock. Inner Bore stayed Valid at 28,291.062 mm³ after Apply, Save, and reopen, with the same stored support key. Removing the pattern reported the dependent as Blocked. Hosted replay covers the reverse edge crossing, a removed copy, and a true floor split that requires reference repair. |
| UI-10, GEO-05 | Native Section reported a 0.016 mm² YZ cap at X = 4.9999999 mm on the cylinder and no material at X = 5 mm. On the box, XY at Z = 8 mm reported 2,400 mm², and Z = 8.00000001 mm reported no material. Both close offsets within each case round to the same six-decimal field display. Hosted and standalone checks compare the requested plane and analytic area, cover a displaced cylinder, and verify unchanged source B-rep bytes. |
| UI-10, GEO-01 | On the native cylinder, typing 4.9999999 mm showed 5 in the field and a note that the plane was 1E-7 mm below it. Escape discarded an unsubmitted 4.5 mm value and kept the 0.016 mm² section. Use Shown set the plane to exact tangency and reported no material. Undo stayed disabled. Hosted checks cover hidden precision in millimetres and inches and a section translated to X = 92,001 mm. |
| XCHG-04, XCHG-06 | In the native app, exporting and reopening two coincident bodies as AP242 preserved both exact names, including a 128-scalar Unicode label and literal STEP escape text with an apostrophe. Reimport reported two solids at 320 mm³. Hosted checks also verify individual placements and volumes and confirm that an unsupported null in a body name preserves an existing export file. |
| MOD-01, MOD-10, UI-06 | In the native Hole preview, columns 2 and 4 of a four-position row missed the stock. One was entirely inside a pre-existing bore and the other was outside the plate. The result remained valid at 22,963.274 mm³. Changing to three overlapping positions at 2 mm spacing gave a valid 22,935.88 mm³ preview without a miss notice. A circular edit with four positions centered on the seed reported three coincident copies and reopened at 23,088.938 mm³. Blueprint labeled the four pattern positions on the single opening. Hosted tests also verify a multi-profile Extrude Cut whose position remains effective when just one of its profiles reaches the stock. |
| SK-03, SK-10, UI-05 | In the native editor, Trim rejected the circle with one tangent contact and reported that it needed two distinct intersections. The sketch retained seven degrees of freedom and rebuilt Analytic Disc at 314,159,265.359 mm³. Hosted checks distinguish exact tangency, a nearby miss and a shallow secant at a large sketch offset. |
| XCHG-06 | Hosted file checks created a previously absent destination during staging and replaced another destination during staging. Export refused both replacements, preserved the external files, and removed its staging entries. Standalone checks used actual STEP and STL geometry and also verified ordinary replacement and reopen. |
| UI-01, AT-13 | A hosted check verified that a pending Save a Copy claims its destination for the current window, including through a path alias, and releases it on cancellation or failure. After a successful save the window remained bound. The separate-process file harness passed all four interruption cases, the concurrent Save conflict and Save a Copy, and reopening committed geometry while a writer held an active preview. |
| UI-04, UI-06, HIST-04 | In the native app, retargeting a Blocked Fillet to Replacement Stock kept both edge slots and let the user replace them in order. Changing the target during a valid preview restored edge picking. Returning to Replacement Stock restored the two picks. Apply showed 2,399.113 mm³ for the finished body. Undo restored the Blocked feature, Redo restored the repair, and reopen kept the three references owned by Replacement Stock. The hosted test uses two coincident imported bodies with identical topology keys and verifies that each replacement must belong to its target body. |
| HIST-04, MOD-04, MOD-05, MOD-10 | In the native app, shrinking a rectangular Hole pattern from Ø8 to Ø2 mm kept both downstream Chamfers Valid at 28,768.104 mm³. The saved feature records kept their edge keys, and both Chamfers stayed Valid after reopen. Hosted replay covers both directions of the stock edge trim, retains an independent body, and leaves a dependent Blocked when its reference splits into three candidates. |
| SK-03, SK-07, SK-11, GEO-03 | In the native sketch editor, changing the semicircle radius directly from 100,000 to 0.001 mm kept one degree of freedom and rebuilt the 1 mm extrusion as Valid at 1.571E-6 mm³. Save recorded exact 0.001 mm radii for the arc and linked construction circle. Reopening retained the small solid, and changing back to 100,000 mm rebuilt it at 15,707,963,267.949 mm³. Hosted checks repeat the edits and reloads for both sweep directions and two arc start angles. |
| SK-02, SK-09, MOD-01 | The native canvas Rectangle snapped its first corner from five screen points away to the XY origin. Dragging the opposite corner in Select kept two degrees of freedom and left the first corner at (0, 0) mm. Finish, Preview, and Apply built one 40.576037 × 29.608295 × 8 mm solid at 9,611.098 mm³. |
| SK-03, SK-05, SK-09, MOD-01 | A circle drawn near the construction diagonal's midpoint in a native 60 × 40 mm sketch snapped to (30, 20) mm and gained a Midpoint constraint. Setting the radius to 5 mm fully constrained the sketch. Widening the plate to 70 mm moved the bore to (35, 20) mm and kept its radius. Extruding 8 mm built one Valid solid at 21,771.681 mm³. Save and reopen retained the volume, editable sketch, and Midpoint constraint. Hosted checks cover point priority at equal distance, off-canvas midpoints, and rectangle corner attachments. The native app closed and the test package and scratch were removed. |
| FILE-03, AT-07 | Hosted Save checks changed the validated staging manifest and a required B-rep before replacement. Save refused both stages, preserved the prior revision and generation, and removed its staging files. Retrying with untouched staging saved and reopened the intended revision with its original geometry bytes. |
| GEO-05, MOD-10, UI-04 | In the native app, selecting the top surface of a 0.01 mm annular wall from Subshape Selection placed the Hole center on the exact 29.99 mm inner rim. The default Ø5 × 5 mm blind cut previewed, applied, and reopened Valid at 18.596 mm³. The hosted test also checks a viewport point in the gap between the displayed mesh and the analytic inner rim, and verifies that an already valid viewport point retains its coordinates. |
| HIST-04, MOD-05 | Shrinking a rectangular Hole pattern from Ø8 to Ø2 mm in the native app kept the left and right corner Chamfers, two bevel-supported sketches, and a third Chamfer on the bevel boundary Valid. Save and reopen kept all five sets of input keys and the 28,768.093 mm³ result. Hosted replay also checked the original bevel face areas and boundary length, and confirmed that removing the supporting corners blocks all five dependents. |
| UI-02, FILE-04, AT-13 | In the native app, Command-W on the thin-wall document offered Continue Editing and Cancel Command and Close. Continue Editing kept the editable Hole preview. Cancel Command and Close dropped the preview and opened the dirty-window Save, Discard, and Cancel choices. Cancel kept the applied Hole open. Save then closed the window, and reopening restored its Valid Hole. The hosted test checks Close eligibility with no tracked document, an attached sheet, an active preview, Save in progress, and file finalization. |
| SK-10, MOD-01, MOD-07 | The native Extrude preview rejected a line and arc with a second crossing 0.00001067 mm past their common endpoint. It marked both curves, offered Edit Profile, and committed no feature. A companion profile with an exact tangent joint extruded 3 mm as one Valid solid at 8.575 mm³. The hosted test compares analytic volume for tangent and nearby noncrossing profiles and verifies specific entity diagnostics for the crossing in both arc directions. |
| UI-04, UI-05, UI-06, MOD-10 | On the 0.01 mm-wide native ring face, the same viewport click that previously put the seed in the opening moved it to the exact inner rim and previewed a valid blind Hole. Pick X Step set −37.631753 mm and previewed two holes at 18.346 mm³. A circular pick placed the orbit center on the exact rim while keeping the seed fixed. Applying, saving, and reopening retained both rim points. The hosted test verifies both rectangular steps, circular center, and exact rotated face coordinates. A held kernel lookup confirmed that Escape leaves the pattern unchanged and the latest click supplies the seed. |
| SK-05, SK-07, SK-11, MOD-01 | In the native sketch editor, adding a 15 mm driving length to a horizontal chord that closes an R10 mm semicircle fully constrained the sketch and kept the arc above the chord. Finish, Save, and reopen kept Circular Segment Valid at 281.587 mm³. Hosted solver checks cover Line Length and Point Distance, a clockwise major arc, and rejection of an oversized chord with the prior solved geometry intact. |
| GEO-03, GEO-05, XCHG-01, XCHG-05 | The native app imported and displayed an AP242 NURBS cylinder with a 0.001 mm radius at 3.142E-7 mm³. Saving and reopening its MacCad package retained the embedded B-rep and the same volume. Native binary STL export produced 180 outward facets, with all 270 edges paired and a 0.342% volume difference from the B-rep. The hosted test also verifies three displayed faces and a closed STL for an analytic cylinder of the same size. |
| HIST-04, MOD-03, MOD-10 | In the native app, changing a Boolean tool's Through All passage to a 3 mm Blind Hole preserved the pocket floor. The Boolean Pocket, its floor-supported sketch, and its nested Hole stayed Valid and reopened at 22,193.717 mm³. The saved dependent records retained their original input keys. Hosted replay measured the retained floor at 600 mm² and verified that changing Cut to Union correctly blocks both floor references. |
| GEO-03, MOD-02, AT-03 | The native Revolve editor reported overlapping profiles at 180.0000005729578° and withheld Apply. At exactly 180°, the profiles previewed as two boundary-touching solids at 9,424.778 mm³. Cancel left the saved revision byte-identical. Hosted checks cover both sweep directions, a rotated frame translated to 69,000 mm, and a disjoint profile inside the reflected section's hole. |
| UI-03, UI-10, HIST-04, MOD-04 | After a separate pocket cut, the native Blueprint pane still placed the R1.5 mm leader on the original blend. Moving the divider to 61% shaded kept the anchor on the visible portion. Switching between Sketch and Solid and canceling the sketch preserved the divider and left Undo disabled. The leader disappeared at 88% shaded when the blend moved fully out of Blueprint, and it stayed absent in the package where a later cut removed the blend. The hosted test checks the face hit at a clipped divider and exact face-area continuity through a rigid move and pocket. |
| UI-02, HIST-06, HIST-08 | In the native app, Return committed Entry Radius for the Fillet and Pocket Plate for its body. Command-Z and Command-Shift-Z immediately restored the corresponding names in the navigator, inspector, and feature trail. Saving and reopening retained both names and 18,969.967 mm³. Text Undo before Return stayed in the field, and an invalid blank submission left the saved name intact. The hosted test verifies that each changed name adds one transaction, unchanged names add none, and twice undoing and redoing preserves geometry and body identity. |
| XCHG-02, XCHG-04, AT-05 | MacCad imported four placed copies of the same stock as red, blue, green, and yellow in the native viewport. A uniform blue or green assembly style overrode the red stock definition, and the yellow child style took precedence inside its blue assembly. Native Save and reopen, then AP242 export and reimport, retained all four colors and 640 mm³ total. The hosted check compares each body's placement, 160 mm³ volume, name, and exact color. |
| GEO-03, SK-07, SK-11, HIST-06 | In the native sketch ledger, reducing the 100 mm height of a 1 mm-wide rectangle at (3,000, 1,000) mm to 0.001 mm kept zero degrees of freedom. Finish Sketch rebuilt the 10 mm extrusion at 0.01 mm³. Undo restored 1,000 mm³, and Redo, Save, and reopen restored the minimum geometry. The hosted check measures all four edges, their joins, and the fixed corner. An independent OCCT check also rebuilt a previously rejected 0.00101 × 2,000 mm rectangle after changing its height to 0.001 mm. |
| GEO-03, MOD-01, MOD-03, MOD-10 | The native Hole editor rejected exactly tangent Ø4 mm through holes at 4 mm rectangular spacing and at a 2 mm circular orbit radius. It explained the zero-thickness edge and withheld Apply. Changing the rectangular spacing to 3 mm accepted the overlapping cut and reopened at 11,883.403 mm³. Canceling the circular edit retained the 11,874.336 mm³ solid. Hosted checks verify both analytic volumes and the unchanged revision on failure. Standalone checks also cover cylindrical cavities, periodic seams, and a conical pole. |
| SK-05, SK-07, SK-11, MOD-01 | In the native sketch editor, changing the radius of an internally tangent circle from 10 to 2 mm switched the enclosing curve around a construction arc whose center and endpoint fixed its 5 mm radius. The circle center moved to (38, 20) mm and the sketch kept two degrees of freedom. The disc saved and reopened at 100.531 mm³, and editing back to 10 mm restored 2,513.274 mm³. An equal 5 mm radius showed a typed error and kept the draft editable. Hosted checks cover both directions, endpoint roles, and the concentric origin case. |
| UI-03, UI-04, UI-10, SK-01 | In a new native document, the isometric view showed the three origin axes and the clickable Top cube face switched to the XY view. In a pocketed plate, the XZ section at Y = 24 mm showed an open recess and reported 449.016133 mm². Fit framed the plate, the split kept the left pane uncut, and the right cap prevented Sketch on Face and Hole picks. Canceling Pick Sketch Plane restored the front framing, section offset, and divider. Flipping the kept side and choosing Look at Section turned the view to Back with the same area. |
| GEO-03, MOD-03, MOD-07 | The native Boolean Cut rejected a spherical cavity touching the outside of a 50 × 40 × 5 mm plate at one point and withheld Apply. Moving the cutter 0.01 mm inward allowed a closed cavity and committed one Valid 9,966.49 mm³ plate. Hosted and standalone OCCT checks verified the analytic volumes for an inward clearance and an outward overrun. The standalone check also accepted two separate internal cavities. |
| UI-06, MOD-03 | When the native Boolean target changed to the current tool body, the Tool picker returned to Select a tool body. Preview marked that field with the same instruction and withheld Apply. The hosted case exercises changing an operand after a valid preview with hidden cutters. |
| UI-02, FILE-07, XCHG-03 | The native File menu disabled Duplicate while Open STEP awaited partial-import confirmation. Accepting the one valid 200 mm³ plate enabled Duplicate. The untitled copy displayed the same plate with Undo disabled while Undo remained available in the source. Hosted tests covered pending and canceled native Open, a missing package, a fresh document ID and independent history, and retaining the committed source during an in-place STEP import. |
| UI-03, UI-10, HIST-03 | Reversing the base extrusion of the native plate put the proposed result below an XY section retaining Z ≥ 5 mm. Review offered Fit Current Geometry and framed the retained committed plate. Moving the plane to Z = −5 mm and flipping the kept side switched the action to Fit Proposed Geometry, which framed the reverse extrusion and showed its 8,000 mm² section. Cancel restored the normal extrusion at 78,596.239 mm³ and left Undo disabled. Hosted checks verify the exact fit centers in both revisions, no fit when both are fully clipped, and camera restoration on Cancel. |
| GEO-03, MOD-06 | The native Move / Rotate command rejected a Z angle of 90.000001° on the block touching the +100,000 mm bounds. Exactly 90° previewed and reopened as a Valid 10 × 10 × 10 mm block at 1,000 mm³. Hosted checks compare the exact bounds of signed and wrapped axis rotations, combined X/Y/Z rotations followed by translation, and nearby angles moved far enough inward to remain valid. |
| HIST-03, HIST-04, MOD-01, MOD-05 | Moving the Ø6 mm cut profile center from X = 56 mm to X = 58 mm opened the cut onto the plate edge. The native Entrance Chamfer stayed Valid and reopened at 23,747.952 mm³ with its original edge input key. A package authored with the prior rim logic reopened with both chained Chamfers Valid, and standalone replay kept both valid when closing the notch. On the mirrored cut, native review reported a Blocked chamfer when the rim split into two arcs. Keep Edit exposed Replace Reference. Replacing with a listed edge applied a Valid 0.2 mm chamfer at 23,748.031 mm³, and Undo restored Blocked. The hosted test repeats the unique and ambiguous cases. |
| SK-07, SK-08, SK-12, HIST-06 | In the native sketch ledger, Finish Sketch focused malformed center Y and kept the pending X and radius text. A negative radius then left the accepted R3 mm circle on the canvas and kept the editor open. Correcting the inputs and clicking Finish, with no Return presses or row Apply clicks, saved the center at (58, 22) mm and radius at 3.5 mm. Reopen retained all three values and the valid downstream chamfer at 23,675.313 mm³. The hosted check verifies that a rejected batch changes no revision and a successful batch finishes as one undo transaction. |
| XCHG-04, XCHG-05, XCHG-06 | For a native stock plate at X = 90,000 mm with a 0.001 mm slot throat, binary STL reported that coordinate precision would merge boundaries and preserved the existing destination byte for byte. Exporting only the 0.008 mm throat control wrote 64 outward facets with 96 paired edges. STEP exported and reopened the narrow body at 8,399.9 mm³. The hosted check covers overlapping independent export bodies, overwrite preservation, and the restored STEP bounds. |
| SK-05, SK-07, SK-11, MOD-01 | In the native sketch canvas, adding a 19.9999 mm driving distance to a straight two-link profile folded it into a fully constrained triangle. An 8 mm extrusion measured 2.53 mm³. Editing the same distance to 15 mm and then 3 mm kept the tip on the same side of the fixed leg and rebuilt the solid at 396.863 mm³ and 118.642 mm³. Reopen retained the latter result. Hosted checks cover both point selection orders, an impossible distance, and a separate guide constraint that requires switching sides. |
| UI-03, UI-04, UI-06, UI-10 | In the native Chamfer command, selecting Edge 1 enabled Fit Selection and centered the highlighted edge. After changing a Move / Rotate target from Body 1 to Body 2 and previewing a 1,000 mm translation, Fit Selection framed only the moved result. Show Inputs returned to the editable original body and retained the translation. Hosted checks verify exact input and result centers, disable Fit Selection for a fully clipped result, and keep it available when the shaded comparison pane still shows the result. |
| UI-04, UI-09, GEO-05, MOD-10 | In the native Top view, edge-length picking on the 0.2 mm through-hole read 0.628319 mm around the displayed rim. Display sampling uses both angular and linear deflection. The default rim uses 26 chords within 0.00073 mm of the exact circle. Hosted and standalone checks cover tighter deflection, far-translated copies, exact circumference, and preservation of shallow trimmed arc endpoints. |
| HIST-03, HIST-04, HIST-06, MOD-06, MOD-10 | The native legacy document highlighted the top hole's support face and accepted a new center by clicking it. Cancel retained the original center. Reducing stock from 10 to 6 mm made the two bottom drills break through, and Move / Rotate and the top Face Drilling stayed Valid at 14,246.062 mm³. Undo restored the 10 mm stock at 23,795.796 mm³. Redo and reopen retained the thinner part. Hosted coverage verifies the persisted reference through migration, exact legacy viewport placement, sketch support outlines, and cold replay. Standalone replay also verified that splitting the support into two faces blocks the dependent. |
| UI-06, MOD-10 | With blind depth set to zero, Preview marked the depth field and kept all four rectangular shaft and counterbore outlines visible. In the same native command, switching to Circular and picking the orbit center left the seed fixed. Correcting the depth to 5 mm and setting four positions applied one Valid circular Hole at 18,472.024 mm³. The hosted check keeps planar guides through invalid axial dimensions and retains the valid shaft or seed when the entrance or pattern fields are invalid. |
| SK-05, SK-07, SK-08, SK-11, MOD-01 | In the native editor, changing the diagonal of a 40 mm tall rectangle to 40.00000125 mm produced a 0.01 mm width and a Valid 8 mm extrusion at 3.2 mm³. A 40 mm diagonal kept the sketch open with a minimum-side error. Entering 43.86342439892262 mm rebuilt an 18 mm wide solid at 5,760 mm³. Editing back to the thin value saved and reopened a Valid extrusion. Hosted and standalone checks cover mirrored orientations, reversed point selection order, and a 0.001 mm side beside a 5,000 mm dimension. |
| XCHG-01, XCHG-02, XCHG-03 | The native app opened all three named bodies from a STEP assembly with centimeter placements and millimeter definitions at 480 mm³ total. In-place Import STEP refused an otherwise identical file with no assembly placement length unit, named the affected occurrence, and kept the three committed bodies and Undo entry. Hosted checks verify the scaled placements and unchanged leaf units. Standalone checks include nested centimeter/inch placements, rotation-only occurrences, and existing partial imports. |
| UI-04, UI-06, MOD-07, MOD-10 | Picking the front side while placing an existing circular Hole pattern marked its support and kept the picker active. The next pick on the top face cleared the error and moved the orbit center from (29.936474, 20.190578) mm to (28.157745, 19.555317) mm. The seed stayed at (16.85011, 9.899358) mm and the 18,472.024 mm³ preview enabled Apply. The hosted test holds a prior point lookup in OCCT and verifies that a later wrong-face pick cancels it before it can change the draft. |
| GEO-03, UI-06, MOD-04, MOD-05, MOD-07 | The native Fillet and Chamfer editors rejected a 2.1 mm radius and a 1.27 mm bevel crossing an enclosed cavity. They marked each amount and withheld Apply. Correcting the radius to 1.8 mm and the bevel to 1.1 mm produced valid results at 991.916 mm³ and 992.819 mm³ respectively. Hosted checks verify exact tangency, finite clearance, complete removal of the cavity, and a genuine opening produced by finishing before cutting. |
| HIST-04, MOD-05, MOD-06 | Adding the opposite corner to the native upstream Chamfer shortened a retained rear edge from 60 to 59 mm after Move / Rotate. The downstream Rear Top Chamfer remained Valid. Save and reopen preserved its original edge key, and Edit Feature highlighted the corresponding current edge. Hosted replay measures the length through the old key and verifies the editor mapping. Standalone split and merged edges remain Blocked, and the reverse 59→60 mm edit also preserves the unique edge. |
| UI-03, UI-06, HIST-03, MOD-03, MOD-06 | In the native app, changing the consumed pocket tool's lift from 7 to 6.5 mm reported the downstream plate at 21,893.717 mm³ and enabled Fit Selection. Applying the preview and reopening the document retained that volume with the Boolean Pocket and Floor Hole both Valid. Hosted coverage distinguishes the consumed tool, affected plate, and an unrelated distant body, and verifies Undo and preserved body visibility. |
| SK-05, SK-07, SK-08 | The native Constrain menu offered Internal Tangent for two R5 mm circles with centers 2 mm apart and one adjustable radius. The adjustable radius solved to 3 mm and reopened with zero degrees of freedom. Changing the second circle's driving center X from 2 to 8 mm made it the enclosing R13 mm circle while keeping both centers fixed. Save and reopen retained the new radius and the fully constrained status. Hosted checks cover both circles and arcs, and preserve the current branch while it is feasible. |
| XCHG-02, XCHG-03 | The native AP214 import listed Carrier Mount under each of the three placed carriers, alongside three valid embedded bodies. Cancel left the window empty. Import Valid Bodies opened only the three embedded parts at 480 mm³ even though the referenced STEP file existed. A complete embedded inch plate with an attached document opened directly at 508 mm³. Hosted and standalone checks cover repeated occurrences, linked files, and embedded attachments. |
| UI-05, SK-07, SK-12, HIST-06 | Pressing Escape in the native cut profile's center Y restored 22 mm and kept the pending 57.5 mm center X. Scrubbing Y to 24 mm kept the sketch fully constrained. Finish Sketch rebuilt the through cut with its entrance chamfer Valid. Undo restored the original (58, 22) mm center. Redo, Save, and reopening in a fresh process retained both edited coordinates and the 23,648.544 mm³ plate. Hosted checks queue a scrub immediately before a typed edit on the other axis, through both Apply and Finish Sketch. |
| XCHG-03, HIST-06 | In-place native import of an external-only STEP file named the missing sibling and marked it as an external reference. Importing an open-surface-only STEP named Open Surface and marked its geometry unsupported. The cut plate and its chamfer remained valid and Undo still reverted the prior sketch edit. Hosted coverage verifies the unchanged open revision and body handles, long UTF-8 filenames, and the generic error for malformed files. |
| GEO-03, UI-06, MOD-02, MOD-07 | On a profile with an isolated tangent to its construction axis, native Revolve rejected both +360° and −360° and identified the zero-thickness contact. Changing the angle to 270° enabled Apply. The 34.085 mm³ solid reopened Valid in a fresh process. A package carrying the previously accepted full-turn parameter opened with the feature Failed and retained its editable profile. Changing the angle to 180° repaired it at 22.723 mm³. Hosted checks retain valid cone and sphere poles, a torus with 0.000005 mm clearance, and two independent bodies whose boundaries touch. Before the fix, STL from the full-turn semicircle had four disconnected triangle neighborhoods at the contact point. |
| UI-03, UI-04, HIST-01, HIST-03 | In the native First Extrude editor, Fit All framed the 10 × 10 mm Early Profile. A later sketch explicitly made visible reappeared in the 600 mm³ preview, disappeared again on Show Inputs, and kept its visibility after Cancel. The committed solid returned to 500 mm³. Hosted checks verify the history boundary, the later sketch in the preview, and the unchanged document on Cancel. |
| GEO-03, UI-04, UI-09, MOD-07, XCHG-02 | Injecting the descriptor mismatch into the original pinned OCCT bounds path reproduced the null downcast. The patched build returned the exact 3 × 4 × 5 mm box and 60 mm³ volume for the same injection. A separate process-wide alias yielded a typed kernel error before geometry evaluation. The standalone regression preserves genuine trim bounds and reports an incompatible type. The native 100-part STEP import displayed 20,000 mm³. Picking Plate-r4-c5 reported a 200 mm³ body and an exact 100 mm² face. |
| UI-10, GEO-05, MOD-10 | In the native section through four blind counterbores, moving from 5.49999999 to 5.50000001 mm changed the area from 2,321.460184 to 2,198.93807 mm² at the seat. Around the blind floor at Z = 3 mm, the same offsets gave 2,400 and 2,321.460184 mm². The plane above the plate reported no material, and the saved manifest stayed byte-identical. Hosted coverage verifies the exact cap plane above and below the step on a patterned plate, a rotated copy, and its STEP round-trip. |
| UI-10, GEO-05 | At a 90,000 mm world offset, the native XY section displayed 0.000027 mm² just below the high edge of a tilted box and 1.678E-15 mm² just below the high corner of a second box. Both exact tangent planes reported no material. Hosted checks verify the analytic areas, outline, triangle winding, and exact plane coordinates in both directions, and confirm that the original B-rep bytes stay unchanged. |
| UI-06, MOD-07, MOD-10 | Native Hole marked a blind depth of 2.0009 mm as too short and accepted exactly 2.001 mm at 23,941.344 mm³. A 90.01° included angle with a 4.002 mm entrance was rejected because the seat was shallower than 0.001 mm. Restoring 90° previewed the valid through-hole at 23,874.336 mm³. Hosted checks preserve authored dimensions and verify the exact blind floor area and both solid volumes. |
| GEO-03, XCHG-04, AT-05 | MacCad exported the rotated bracket and reopened it as one valid 22,869.027 mm³ solid with the same displayed dimensions. OCCT measured the native STEP output's maximum X at exactly 100,000 mm. Hosted comparison checks the individual face areas and seven faces, and skips an independently authored STEP occurrence just outside the envelope. A standalone sweep reopened all 1,449 valid bracket, torus, and sphere placements tested near the positive and negative X boundaries. |
| GEO-05, UI-09 | Picking the rotated, translated unit spline sphere reported 12.566371 mm² and converted to 0.125664 cm² when the document units changed. Before adaptive integration, the same face read 12.612852 mm². Hosted coverage compares the area with 4π mm² to within 0.00000003 mm² and checks the centroid before and after placement. |
| GEO-05, UI-09, XCHG-02 | The native STEP bracket reported 12 mm from the bore rim in Diameter → Edge and from its wall in Diameter → Face. Switching to inches with the wall still selected reported 0.472441 in. A straight edge and a planar face each produced a prompt for the accepted geometry. The hosted check measures a 10 mm bore and a 6 mm supporting circle on a semicircular notch after STEP round-trip, verifies the face picker can use a mesh ordinal, and confirms Automatic still reports face area. |
| GEO-05, UI-10 | Section through a native revolved sphere at Z = 92,024.9999999 mm reported 0.000016 mm². The opposite pole reported 0.000008 mm² at Z = 91,975.00000005 mm with the kept side reversed. Both tangent planes showed no material. Hosted coverage verifies closed outlines, cap planes, unchanged B-rep bytes, and the inner boundary of a hollow sphere. |
| GEO-03, XCHG-02, XCHG-03, XCHG-04 | Native STEP import retained a scaled plate reaching X = 100,000 mm. The selected body measured 5 × 4 × 1 mm and 20 mm³ after export and reopen. Moving the same occurrence 1 mm beyond the limit prompted a partial import naming Scaled First as the invalid solid and retained Second at 160 mm³. Hosted coverage checks both bounds and volumes after B-rep decode and STEP re-export, separate names and paths at coincident placements, Unicode names, and a numbered label for an unnamed skip. |
| UI-05, SK-12, Lathe pp. 2 and 8 | With the native Solid viewport focused, Tab collapsed and restored the bracket's three-node trail. Selecting Extrude from the restored trail opened its inspector and left Undo disabled. In the sketch editor, clicking the Tangent ledger row highlighted both related circles beside the Tangent glyph. Hover alone and the physical trackpad edge swipe still need native input verification. |
| GEO-03, MOD-07, MOD-08, MOD-10, UI-06 | The native circular counterbore preview accepted a sweep of ±0.00001 rad for two centers 0.00015 mm apart. The plate retained its 60 × 40 × 10 mm bounds and 23,798.931 mm³ volume. The preview footer showed 201.069 mm³ removed. The original negative-sweep preview had offered Apply on a 0.005 mm³ remnant. Undo restored the 60° pattern at 23,597.876 mm³. Redo, Save, and reopen retained the exact negative sweep. Hosted coverage compares the analytic disk-union volume at both sweep signs and at center pitches of 0.00015 and 0.000001 mm. A wider standalone scan still found up to 0.000022 mm³ of undercut at 0.0000005 mm pitch. |
| HIST-04, MOD-05, MOD-10 | In the native legacy package, changing an exactly breakthrough 10 mm Blind Hole to Through All kept Underside Layout and Copied Exit Chamfer Valid, with the finished part at 23,434.128 mm³. The footer showed 565.487 mm³ removed by the Hole before the downstream chamfer. Undo and Redo preserved both dependents. Reopen kept the stock-face input and selected the migrated exit rim in the chamfer editor. Shortening the hole to 6 mm correctly requested review for the lost edge. Cancel retained the saved part. Hosted checks cover both pattern types for all three entrances, exact circumference on reopen, and a genuinely removed rim. |
| HIST-03, HIST-04, UI-06, MOD-10 | The native Hole preview rejected a seed inside an existing opening on Perforated Candidate. The user could change diameter to 5.75 mm, blind depth to 5.25 mm, and column spacing to 13 mm before opening Change Support. Back to Hole restored the same target, fields, and inline error. Choosing Solid Candidate then previewed 318.184 mm³ of removal. Applying the repair, undoing to Blocked, redoing, and reopening preserved the feature ID, selected support, and dimensions. Hosted coverage also checks exact dimension precision, restored camera, and canceling Change Support from a valid preview. |
| HIST-04, MOD-05, MOD-10 | In a legacy native part, changing Left Hole from Blind 6 mm to Through All kept Right Through Hole and Right Exit Chamfer Valid at 23,434.128 mm³. Undo restored the 23,547.225 mm³ part. Redo, Save, and reopen preserved the original right rim key and selected that edge in the 0.2 mm chamfer editor. Hosted coverage repeats the order in both directions with a Move / Rotate between the holes and chamfer, verifies the original key on cold replay, and checks that removing the right exit still blocks the chamfer. |
| UI-03, UI-04, UI-10 | Repeated wheel zoom at the front corner of the plate previously left the Perspective viewport blank. The same native zoom kept the top face under the pointer and available for an exact 2,343.451332 mm² Measure reading. Zoom and picking in the Blueprint pane returned the same area while the shaded pane remained in Perspective. Hosted coverage checks both panes at maximum zoom, reversal, and a distant placement with independently rounded drawable dimensions. |
| UI-04, MOD-05 | In the native Top view, clicking about three points inside the covering plate selected Edge 4 of Target Plate at its exposed continuation. Clicking more than eight points inside the cover selected no edge. An applied 0.2 mm chamfer left Target Plate at 3,998 mm³ and Covering Plate visible. Undo removed the chamfer. Hosted checks cover the eight-point boundary and a sketch curve visible through a narrow gap. |
| GEO-05, UI-10 | A native YZ section at X = 2.9999999 mm through the revolved tube reported 63.987608 mm² with the bore slit open. The previous build reported 64.000001 mm². At X = 4.9999999 mm the thin wall still reported 0.016 mm², and the exact X = 5 mm tangent plane was empty. The translated STEP tube reported the same values at offsets 80,000 mm farther along X. Hosted checks verify area, separate boundary loops, triangle winding, both kept sides, and unchanged B-rep bytes. |
| UI-04, UI-06, MOD-10 | In native Hole placement, clicking about three points inside the covering plate moved the center to the exposed top face at (50, 2.0314) mm. Clicking more than eight points from the exposed face left the center in place. Preview for a Ø2 × 0.5 mm blind hole showed 1.571 mm³ removed. Apply, Undo, Redo, and reopen preserved the intended cut and the independent covering plate. Hosted checks cover a 1 × 1 mm aperture wholly inside a projected triangle, Blueprint section caps, a sloped cover crossing the candidate depth, and a fully covered face. |
| GEO-05, UI-09 | Native Measure reported 48.442241 mm for the angled pin's elliptical rim. The previous build reported 48.505863 mm. The circular base reported 31.415927 mm. Hosted checks verify length and centroid for a full ellipse and an asymmetrically trimmed arc, including both after rotation and translation. |
| GEO-05, UI-09, XCHG-02 | After STEP import, native Measure reported 80.733406 mm for the Bézier rim and 93.703751 mm for the trimmed B-spline rim. The previous build reported 80.664053 mm and 93.693583 mm. Hosted checks verify both lengths and centroids before and after STEP exchange, rotation, and translation, including a trim that crosses a C0 knot. |
| GEO-05, UI-09 | Native Measure reported 68.918955 mm for the parabolic rim on an editable cone cut and 68.773413 mm for the hyperbolic rim on the oblique cut. The earlier bridge reported 67.509606 mm and 68.884300 mm on those same rims. Hosted checks compare both lengths and centroids against the plane–cone intersection, also after rotation and translation. |
| UI-06, MOD-02, HIST-05 | The blocked native Turned Pin Revolve kept its typed 210° sweep after both Cancel Sketch and Finish Sketch. After drawing a new construction line and choosing it in the viewport, preview showed 6,876.908 mm³. Apply repaired the existing feature. Undo returned it to Blocked, and Redo and reopen retained the 210° sweep and solid. A new Revolve started from a sketch with no axis and kept a typed 125° sweep after Cancel Sketch. Hosted checks complete both workflows and verify the original body ID and exact volumes. |
| UI-06, SK-07, SK-08, SK-12, HIST-06 | After scrubbing the width of a native 30–25–25 mm triangle past the two sides' combined length, Finish Sketch kept the editor open with the width marked and 30 mm displayed. The width checkmark cleared the rejection and allowed the 2,400 mm³ stock to finish. On repeating the rejection, typing 20 mm and clicking Finish rebuilt the same extrusion at 1,833.03 mm³. Undo restored 2,400 mm³. Redo, Save, and reopening in a fresh process retained the corrected solid. Hosted checks cover Finish both before and after the rejection arrives, an unrelated staged dimension, and revision and body identity. |
| UI-06, SK-07, SK-08, SK-12, HIST-06 | In the native triangle sketch, applying 26 mm to one side kept the rejected width scrub marked at 30 mm, with Finish Sketch leaving the editor open. A rejected 1 mm value on the other side had its own diagnosis. Applying a valid 20 mm width cleared that field alone, and restoring the remaining side to 25 mm let Finish rebuild the stock at 1,874.245 mm³. Undo restored 2,400 mm³. Redo, Save, and a fresh reopen retained all three dimensions. In a tangent-circle fixture, entering Y = 1 mm and pressing Return again in that field kept the rejected X marked. Correcting X to 9 mm then allowed Finish and Save. Hosted checks also verify queued acceptance and individual correction or dismissal. |
| UI-05, SK-11, SK-12, HIST-07 | The hosted native window received Escape with a width solve held and additional edits queued. The check repeated while Finish Sketch waited for the same queue. In both cases the 60 mm draft stayed open, the queued edits and a late scrub detent were discarded, and the committed revision stayed unchanged. A fresh 66 mm edit solved normally, and draft Undo restored 60 mm. The solver returned typed cancellation when its request was canceled. |
| UI-06, MOD-07, MOD-10, HIST-04 | In the native Edge Hole Pattern, increasing column spacing from 25 to 30 mm moved the second copy into an existing Ø4 mm bore. Preview listed Row 1 · Column 2 as missing stock and showed 101.096 mm³ removed by the seed at the plate edge. Apply kept Existing Opening Chamfer Valid at 23,772.98 mm³. Undo restored 23,647.317 mm³. Redo and Save preserved the original chamfer key. The earlier build had requested review for a blocked chamfer. Two older packages also reopened with their saved reselected rim and blind-floor sketch Valid. Hosted checks cover circular and rectangular replay, a counterbore that cuts a new annulus, and a multi-profile Extrude Cut position where only one profile reaches stock. |

The committed performance fixtures contain 25 valid feature rows, 100 embedded plate occurrences with six planar faces each, and 64 sphere meshes with 119,168 vertices and 238,080 outward triangles. The orbit asset is binary little-endian PLY compressed with gzip. Release timing and clean-Mac qualification belong to Phase 4. The process harness interrupted hosted MacCad processes at staging, immediately before replacement, after replacement, and before recovery catalog publication. Fresh processes opened the prior revision in the first two save cases, the new revision after replacement, and the prior valid snapshot after catalog interruption.

## Draft Faces

On December 9, 2026, the native arm64 Debug app opened a 40 × 25 × 12 mm enclosure blank. Command search opened **Draft Faces**. Picking the top cap showed Face 6 as the neutral face. Clicking a wall in the viewport selected one wall, and **Select All Walls** selected four. Preview showed 11,041.676 mm³ at +6° and 13,009.228 mm³ at −6°, matching the calculated volumes. Apply, Undo, Redo, Save, and Reopen retained the body name. **Edit Feature** recovered Face 6, all four walls, and −6°.

On a Ø12 × 14 mm cylinder, picking the top and the curved wall previewed 1,226.797 mm³ at +6°. Entering 25° kept the 1,226.797 mm³ preview visible and disabled Apply. Returning to 6° allowed Apply. Hosted checks also verify the fixed face's analytic area, a downstream through Hole on the neutral face, changes to a named angle and upstream extrusion height, cancellation while picking walls, persisted references, and the saved manifest.

The final native rerun verified that the angle label stays visible and the collapsed taper prompts for a smaller angle while keeping the valid preview. Xcode ran 375 tests with 372 passes and three opt-in skips. All MacCad test instances exited. The hosted scratch directory was empty, the disposable packages and test logs were removed, and the run left no new MacCad recovery or system temporary files.

### Blueprint draft angle

In the native Draft-Callout part, Blueprint labeled a tapered wall **Draft 6°** at 22,967.224 mm³. Entering 25° disabled Apply and left the same geometry and 6° callout visible. Entering −6° changed the volume to 33,679.447 mm³ and the callout to **Draft −6°**. The Blueprint leader stayed in the orthographic pane under perspective shading. It disappeared when the divider clipped away the wall and returned on selecting the saved Draft Faces feature after reopening. Hosted checks verify the exact tapered face normal, back-face and divider clipping, a rigid move, and a corner cut that trims the same wall.

Xcode recorded 373 passes, three opt-in skips, and zero failures. The native app and test hosts exited. No hosted scratch, new recovery entries, or new MacCad files in the system temporary directories remained.

## Editable sketch splines

In the native Sketch workspace, **Spline** prompted for the start, two controls, and end. Snapping both endpoints to a 40 mm line closed the profile with two coincidence constraints. Selecting the spline revealed its square control handles and tangent guides. Dragging the second handle changed the curve without moving its endpoints. Sketch Undo restored the original curve and Redo restored the drag. An 8 mm extrusion showed 1,849.589 mm³. After Save and Reopen, editing the same control point rebuilt the existing extrusion at 2,248.933 mm³. The saved control coordinates give an analytic volume of 2,248.9326765 mm³.

On another edit of the disposable part, Trim highlighted the portion of the spline beyond a line intersection and identified the endpoint coincidence it would release. **Keep Span** preserved the sketch. Confirming the trim retained the curved portion up to the intersection. Cancel Sketch restored the saved part.

Hosted tests verify analytic extrusion, oblique Extrude to Face, revolution, rejected crossings, constrained control edits, and stable body and face references through Undo, Redo, and reopen. STEP export retained a spline curve and reimported with the same volume. Trim coverage verifies exact retained control points, a tangent intersection, and two intersections with a 0.001 mm circle on an 80,000 mm spline. Xcode recorded 377 passes, three opt-in skips, and zero failures. All test instances exited, and the run left no scratch or new recovery files.

### Trimming two splines

In the native Spline Lens sketch, Trim highlighted the upper spline tail to its first intersection and reported the fixed control point it would release. **Keep Span** left the curves intact. Confirming the operation and trimming the other three tails produced two cubic segments joined by two coincidence constraints. Sketch Undo restored the last tail and Redo restored the closed outline.

An 8 mm extrusion of the closed profile showed 1,935.178 mm³, matching the calculated 1,935.178101807 mm³. The native package reopened with the same solid and both editable spline segments. Hosted checks cover exact retained poles, multiple nearby roots, a tangent contact and a close gap, a crossing with matching tangents and curvature after rotation and translation, shared endpoints, coincident spans, and rejection of a preview after its cutter changes.

Xcode recorded 384 passes, three opt-in skips, and zero failures. All test instances exited, and the run left no scratch, new recovery entries, or new MacCad system temporary files.

### Linked spline edge projection

In the native Linked Layout sketch, Project Edge listed both spline edges of the earlier blank by name. The selected edge previewed four points on the sketch's 12 mm offset plane, including Control 1 at (11.666667, 23) mm. **Look at Projection** framed it from the top. Adding the linked edge gave a dashed construction spline with zero degrees of freedom.

Coincident attached a circle center to Control 1, and the circle extruded as a separate pin. Changing the earlier stock X translation from 5 to 13 mm left both the linked layout and pin valid. After Save and Reopen, both the projected control and circle center reported (19.666667, 23) mm in the sketch. The source still showed as Spline edge 3.

In the reopened layout, choosing a straight replacement left **Replace Edge** disabled. Choosing Spline edge 4 kept the attached circle down to one degree of freedom. **Make Independent** released the eight spline degrees of freedom and retained the circle coincidence. Sketch Undo restored the replacement edge and the one remaining degree of freedom.

Hosted checks verify exact control points after a Boolean trim, rigid placement, oblique projection, and STEP exchange. Editing an upstream spline control rebuilds the dependent solid with the same body identity through Undo, Redo, and reopen. They also check that linked controls resist dragging, Make Independent preserves dependent constraints, and collapsed and multi-span edges are rejected.

Xcode recorded 387 passes, three opt-in skips, and zero failures. All test instances exited, and the run left no hosted scratch, new recovery entries, or new MacCad system temporary files.

### Round Sweep along a spline

In the native Spline Route part, **Sketch Normal to Path** selected the spline's Start endpoint. **Look at Section Plane** aligned the camera with the endpoint tangent. Setting a positioned circle to X = 0, Y = 0 and diameter 6 mm produced a fully constrained section. Sweep selected the source spline automatically and previewed a 1,298.124 mm³ solid. **Hollow** with a 1 mm wall previewed 721.18 mm³. Both matched the circular section area multiplied by the 45.911742988 mm path length. A 3 mm wall disabled Apply and kept the 721.18 mm³ preview visible. Restoring 1 mm allowed Apply and Save.

On reopening the native package, the spline, section, and Sweep were valid. Searching for **Sweep** listed the exact command first, and Return opened it with the spline already selected. **Measure Diameter** reported 6 mm at the outer rim and 4 mm at the open bore. The exported STEP reopened in a fresh document as one valid solid with the same 721.18 mm³ volume and the same reported bounds.

Hosted checks verify both exact end faces and circular rims, the retained bore, tangent joins, and diagnostics for a kink or a bend tighter than the profile. Editing the spline rebuilt the same body and kept a downstream sketch attached to its original end face through Undo, Redo, and reopen. Xcode recorded 390 passes, three opt-in skips, and zero failures. All test instances exited, and the run left no hosted scratch, new recovery entries, or new MacCad system temporary files.

### Eccentric circular Loft

The native Eccentric Reducer had circular sections at 0, 25, and 65 mm, with radii of 20, 14, and 9 mm and different centers. Command search found **Loft** for “eccentric reducer.” A two-section preview showed 22,933.626 mm³. Putting the 65 mm plane before the 25 mm plane showed an order error, kept that preview visible, and disabled Apply. **Sort by Plane** restored the spatial order and displayed the 25 and 65 mm offsets. The three-section preview showed 39,814.451 mm³, matching the sum of the two frustum volumes. Apply created one valid solid.

Changing the outlet circle's X coordinate from 18 to 24 mm widened the solid from 47 to 53 mm while keeping its volume at 39,814.451 mm³. Undo restored 47 mm, Redo restored 53 mm, and the saved native package reopened at 53 mm with Loft still Valid. **Measure Diameter** reported 40, 28, and 18 mm on the three rims. Shaded and Blueprint hid the smooth seams along the loft and kept the intermediate crease visible.

The final build exported the edited reducer to STEP and opened it in a fresh document as one valid solid with the same volume and 53 × 40 × 65 mm bounds. Hosted tests verify a mixed four-station loft, exact round rims, a midpoint section, stable downstream cap references, ascending and descending lists, and STEP exchange. They also verify a 0.01 mm plane separation at a 35,889.274 mm lateral offset and acceptance at the exact modeling envelope.

The extreme shallow loft built, tessellated, and exported in a standalone check. Its STEP read exceeded the separate probe's 20-second limit. Xcode recorded 392 passes, three opt-in skips, and zero failures. All test instances exited, and the run left no hosted scratch, new recovery entries, or new MacCad system temporary files.

#### Shallow loft STEP import

The baseline native build opened and exported a 129.852496 mm³ loft between circles 35,889.274 mm apart laterally on planes 0.01 mm apart. Importing the resulting STEP in a new window was still pending at 22.6 seconds. **Cancel Import** cleared the progress row and left the new window empty.

The final native build opened the same 43,610-byte STEP in a fresh process. It was still busy at the 5.8-second sample and displayed one valid solid by the 8.6-second sample, timed from confirming Open. The display reported 129.852 mm³ and 20,120 × 29,920 × 0.01 mm bounds. **Measure Diameter** returned 200 and 40 mm on the end rims. Saving the imported geometry as a MacCad document and reopening it retained the valid solid, its volume, and its bounds. A standalone bridge check read the same STEP in 5 ms.

The hosted regression reimports the shallow solid and verifies its volume and bounds. Moving and rotating the imported part preserves the analytic volume within 0.000001 mm³. A separate STEP check removes a half-frustum slice between two planes while preserving both end rims, then verifies the remaining volume before and after import.

Xcode recorded 393 passes, three opt-in skips, and zero failures. All native and hosted instances exited. The disposable documents, STEP export, and test results were removed, with no hosted scratch, new recovery entries, or new MacCad system temporary files remaining.

## Sketch Extend

In the native Open Rectangle sketch, clicking the 22 mm line's open end with **Extend** marked the added span and named the affected Length constraint. Escape kept the 22 mm dimension and left Extend active. **Extend and Remove Constraints** joined the endpoint to the next wall. Sketch Undo restored 22 mm and Redo closed the profile again. An 8 mm extrusion previewed and applied one 40 × 25 × 8 mm solid at 8,000 mm³.

In Open Semicircle, selecting **Arc 1 End** in **Entities** and searching for **Extend** with Command-K exposed **Preview Selected Endpoint**. **Extend Endpoint** moved the endpoint to (−15, 0) mm on the chord, preserving the 15 mm radius. The resulting 8 mm extrusion displayed 2,827.433 mm³, matching `π × 15² × 4` mm³. Save and reopen retained the valid sketch and solid.

Hosted checks cover both ends of clockwise arcs, a disjoint arc on the same circle, a spline used as a boundary, and competing finite intersections. Tied boundary endpoints retain the geometric stop without adding an ambiguous coincidence. The checks also reject tangent-only contacts, overlaps, full turns, and stale previews, and verify one-step Undo restores the released driving dimension and formula.

Xcode recorded 399 passes, three opt-in skips, and zero failures. All native and hosted test instances exited. The run left no hosted scratch, new recovery entries, or new MacCad system temporary files.

## Sketch Mirror

In the native Bore Plate, **Mirror Sketch** opened from Command-K with Circle 7 selected. Choosing the nearer construction line placed the copy across the stock edge. Preview named Plate Stock and reported crossing or touching profile loops, with Apply unavailable. Picking the center construction line showed a dashed copy opposite the original. Cancel preserved the single bore in the draft and added no Undo entry.

The toolbar and a canvas pick of the center line opened the valid preview again. **Apply Mirror** created Circle 8 at (46, 20) mm. Both radii showed `bore_radius`, and one Sketch Undo removed the copy. Redo restored it. After Finish Sketch, the same valid extrusion had two bores and measured 18,747.611 mm³. Changing `bore_radius` from 3 to 4 mm through the parameter editor previewed 18,395.752 mm³. Apply, Save, and Reopen retained that volume and the 60 × 40 × 8 mm bounds.

Hosted checks verify exact arc sweep and spline handle reflection, constraint and formula replay with mixed units, and shared parameters driving both bores. They also verify the same body and rim references over a parameter edit, invalid downstream previews, and stable copied identities through Sketch Undo and Redo.

Xcode recorded 404 passes, three opt-in skips, and zero failures. All native and hosted test instances exited. The run left no hosted scratch, new recovery entries, or new MacCad system temporary files.

### Parameter preview on Return

Typing `4` and pressing Return immediately previewed the two-bore plate at 18,395.752 mm³ and enabled Apply. Replacing the expression with `4 mm` and pressing Return again staged the new expression even though the preview volume was identical. Applying and saving produced one new document revision with the exact `4 mm` expression and both bore radii set to 4 mm. The two focused hosted tests passed. All instances exited and no test scratch remained.

## Sketch Offset Outline

In the native Rounded Outline sketch, command search opened **Offset Outline** and a viewport click on one line selected the closed boundary. An inward distance of 9 mm reported a collapsed radius and kept Apply unavailable. Entering 2 mm and pressing Return showed the inner offset. Applying it and extruding 8 mm created one 46 × 16 × 8 mm wall at 1,663.717 mm³, matching the area difference of the two analytic obrounds.

In the native Named Rim part, an inward offset driven by `rim_width` created a second circle with radius `(base_radius) - (rim_width)`. Finishing the sketch rebuilt the existing Circular Stock extrusion. Changing `rim_width` from 2 to 3 mm showed 1,407.434 mm³ in Current and 2,035.752 mm³ in Proposed. Applying, saving, and reopening kept the Circular Stock feature valid at 2,035.752 mm³ and the outer bounds at 30 × 30 × 8 mm.

Hosted checks cover a clockwise concave boundary, exact planar and tangent arc joins, both named circle directions, and a vertical slot whose analytic containment check passes a line–arc seam. The app workflow checks that changing the distance invalidates Apply, rejects a collapsed offset, keeps the original body and a one-step Sketch Undo, and restores the same copied identifiers on Redo.

In the final native build, a 2 mm inset on the vertical slot previewed and applied in Sketch. An 8 mm extrusion of that wall previewed 1,042.124 mm³, matching its analytic area. Xcode recorded 410 passes, three opt-in skips, and zero failures. All test instances exited. The run left no hosted scratch, new recovery entries, or new MacCad system temporary files.

## Independent Shell floor thickness

### Native workflow

On a 40 × 25 × 12 mm enclosure blank, Shell opened the end cap with `wall_gap = 2 mm` and `base_floor = 4 mm`. The preview showed one solid at 5,952 mm³ and retained the exterior dimensions. Setting the floor to 12 mm marked Floor Thickness, disabled Apply, and kept the 5,952 mm³ preview visible. Look at Opening showed the cavity from Top while the invalid floor was still in the editor.

Changing `base_floor` from 4 to 5 mm rebuilt the shell at 6,708 mm³. Undo restored 5,952 mm³ and Redo restored 6,708 mm³. Reopening the saved part showed a valid Shell at 6,708 mm³. Edit Feature restored the end-cap selection and both named fields. The saved manifest retained the original body ID.

### Xcode and cleanup

Hosted tests covered independent named wall and floor edits from both caps, stable floor references, exact rounded geometry, recovery from an invalid floor draft, and the legacy shared thickness. The full suite passed 413 tests in 76.8 seconds with three opt-in skips and zero failures. All MacCad instances exited. The disposable native part and test results were removed, hosted scratch was empty, and the recovery and MacCad system temporary file inventories matched their baselines.

## Editable bolt-circle pitch dimensions

### Native workflow

On a 60 × 40 × 10 mm mounting plate, a seed at (42, 20) mm became a 24 mm pitch circle with a 0° seed angle about (30, 20) mm without moving the hole. Four Ø4 mm through holes with Ø8 mm counterbores 2 mm deep previewed one solid at 23,195.752 mm³. Blueprint labeled a visible rim **PCD 24 mm**. A zero pitch marked Pitch Diameter and disabled Apply while preserving both the cut preview and its 24 mm callout.

One document parameter edit changed `bolt_pcd` from 24 to 28 mm and `bolt_seed` from 0° to 30°. Current and Proposed showed the old and new hole positions at the same volume. Undo and Redo restored the old and new layouts. Changing Orbit Center X from 30 to 32 mm translated all four holes while their dimensions and **PCD 28 mm** stayed fixed. Reopening kept the original body ID and restored the named pitch and angle bindings, the (32, 20) mm orbit center, and the derived seed at (44.124356, 27) mm.

### Xcode and cleanup

The hosted tests checked exact shaft and counterbore positions through a signed partial sweep, a full ring, named orbit and pitch changes, Undo, Redo, and reopening. They also covered Cartesian conversion and legacy replay, viewport seed placement, and field-specific errors. The full suite passed 416 tests in 76.0 seconds with three opt-in skips and zero failures. All app instances exited, hosted scratch was empty, and the temporary file and recovery inventories matched their baselines after cleanup.

## Sketch Fillet

### Native workflow

On a dimensioned 60 × 40 mm rectangle, Sketch Fillet previewed the lower-right corner and listed the 60 mm and 40 mm lengths it would remove. The canvas showed the tangent arc and dashed spans at the corner. The final build labeled the proposed sketch **Preview · 2 DOF remaining** and returned to **Fully constrained · 0 DOF** on Cancel, with the sharp corner and its driving dimensions retained. A 45 mm radius failed at the upper-left corner and left the sketch intact. The named `corner_radius = 5 mm` preview kept both driving lengths. Apply created one tangent arc, and Sketch Undo and Redo removed and restored it in one step each.

Extruding the profile 10 mm produced one solid at 23,946.35 mm³. Changing `corner_radius` to 8 mm rebuilt the part at 23,862.655 mm³. Document Undo and Redo restored the corresponding volumes. The reopened solid retained its one body and valid extrusion. Edit Sketch showed **R8 mm** with the named formula. The saved manifest contained the analytic quarter arc, two directed tangent joins, and the original width and height constraints.

### Xcode and cleanup

Hosted tests checked both selection orders, near-coincident endpoints, branch and collision rejection, consumed spans, the directed tangent branch after a radius edit, retained line and arc identity, and native package replay. The full Xcode suite passed 420 tests in 76.3 seconds with three opt-in skips and zero failures. Every test instance exited. The disposable native fixture and test bundles were removed, hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Linked outline offsets

### Native workflow

The vertical-slot sketch used an 8 mm cap radius, a 30 mm straight span, and `wall_width = 2 mm`. Picking one straight side in **Offset Outline** found the complete boundary. A 9 mm inward distance reported a collapsed radius and kept Apply unavailable. The named inward offset preview showed both outlines and 0 DOF. Apply, Sketch Undo, and Redo each treated the linked loop as one edit. An 8 mm extrusion produced one 16 × 46 × 8 mm solid at 1,663.717 mm³.

Changing `slot_span` to 36 mm and `wall_width` to 3 mm rebuilt the wall at 2,708.177 mm³ and extended the outer depth to 52 mm. Document Undo and Redo restored both volumes. Reopening preserved the 3 mm link and its formula. **Edit Outline Offset** changed it to `wall_width - 0.5 mm` and rebuilt the same body at 2,288.23 mm³. The saved sketch retained the original R8 semicircles and the linked R5.5 semicircles. **Make Independent** released the copied geometry in place. Sketch Undo restored the link and 0 DOF.

### Xcode and cleanup

Hosted tests covered exact linked-slot volume, nested offsets, edited direction and distance, rejection of constraints on generated curves, collapse diagnostics, stable generated and body IDs, detachment, and cold reopening. The full Xcode suite passed 423 tests in 76.7 seconds with three opt-in skips and zero failures. All MacCad test instances exited, hosted scratch was empty, and the recovery and system temporary file inventories matched their baselines after cleanup.

## Blocking dependency trail

### Native workflow

In the Upstream Cause part, **Competing Move** pointed to **Raise Stock**, which had already consumed its chosen body version. Selecting Raise Stock from the explanation did not enable Undo. Suppressing **Stock Profile** opened downstream review with the proposed causes for Stock Extrusion, Raise Stock, Shift Stock, and Competing Move. Switching the viewport to Current kept those proposed causes in the review.

After Keep Edit, filtering the navigator to **Shift Stock** still exposed the trail to Raise Stock, Stock Extrusion, and Stock Profile. Following the suppressed profile opened its inspector and cleared the filter that hid it. Save and reopen reconstructed the same trail. Unsuppress restored Shift Stock, and document Undo and Redo restored the blocked and valid states. **Independent Pad** stayed Valid throughout.

In the final build, the revised review showed the cause name and state on one line. Cancel Change kept the original geometry. **Replace Reference** on Competing Move let the user select the available Main Stock version. Preview reported one 4,800 mm³ solid. Apply made the move Valid, and Undo restored its blocked state and the link to Raise Stock.

### Xcode and cleanup

Hosted tests covered a three-step trail with a suppressed or deleted profile, a consumed body version, a missing edge on a valid producer, candidate isolation, undo and redo, and cold native reopening. Xcode passed 424 tests in 76.4 seconds with three opt-in skips and zero failures. Every test instance exited. Hosted scratch was empty, and recovery and system temporary file inventories matched their baselines after cleanup.

## Move in History

### Native workflow

The destination menu for **Independent Pad** started after its required **Independent Profile**. Moving the pad from the end of the history to before **Stock Extrusion** opened Current and Proposed review. Apply Move kept the pad Valid at 400 mm³ and retained both bodies.

Moving **Competing Move** before **Raise Stock** changed which feature consumed the original stock version. The proposed review identified **Raise Stock** as Blocked by Competing Move and **Shift Stock** as Blocked by Raise Stock. Current still showed the original stock placement. Back to Feature Move retained the chosen position, and Cancel restored the original order. Keeping the reviewed move made Competing Move Valid at 4,800 mm³. One Undo returned it to Blocked without undoing the earlier pad move. Redo restored the new order. Reopening kept the independent pad Valid, the same two body IDs, the original authored references, and the updated blocking trail.

### Xcode and cleanup

Hosted tests covered refused dependency crossings, a retained fillet key and body identity after moving an independent branch, a competing consumer whose blocker changed while its state stayed Blocked, and rejection of a stale candidate. The full Xcode suite passed 427 tests in 76.4 seconds with three opt-in skips and zero failures. All MacCad test instances exited and hosted scratch was empty. Removing one empty native test session lock restored the recovery inventory. The system temporary file inventory matched its baseline.

## Insert Before

### Native workflow

Selecting **Insert Before…** on **Move Stock** exposed the earlier stock and hid the later move from the authoring navigator. On the stock's top face, a 4 mm **Through All** Hole was previewed with **Continue Body History** off. Proposed review reported **Move Stock** as Blocked because **Hole** consumed the target. Current displayed the original, unperforated body at its moved position. **Cancel Insertion** restored the selected **Move Stock** feature and its valid state.

With continuation enabled, review identified **Move Stock** as the continuing feature. Proposed showed the hole on the moved stock, and Current showed stock at the same position without the hole. **Insert Feature** added the Hole before the Move. One Undo restored the original three features and 28,800 mm³ volume. Redo restored both valid features and the 28,649.204 mm³ result. The saved manifest retained the body ID, wired the Move to the Hole output, and kept the Hole's input on the original extrusion.

Reopening kept the Hole and Move valid with the same volume. Reentering insertion framed the whole historical solid without using Fit. A new dimensioned rectangle opened Current and Proposed review from Finish Sketch. Cancel left the saved part intact.

### Xcode and cleanup

Hosted tests covered historical body selection and framing, the full model comparison, continuation across an independent branch, unchanged projected-edge references, and native save and reopen. The full Xcode suite passed 429 tests in 76.6 seconds with three opt-in skips and zero failures. All MacCad test instances exited. Hosted scratch was empty, and the MacCad recovery and system temporary file inventories matched their baselines.

## Rigid moves before edge finishes

### Native workflow

The baseline build marked **Rim Fillet** as Blocked after inserting a **Move / Rotate** that rotated the plate 90° about Z and translated it 120 mm along X. The review reported the selected edge as missing. Cancel restored the original valid fillet and left the fixture unchanged.

The updated build kept **Rim Fillet** valid. **Fit Continued Geometry** framed its original and moved placements at the same scale. Undo restored the 100 × 80 × 10 mm plate, and Redo restored its 80 × 100 × 10 mm orientation. Both reported 78,596.239 mm³. The saved manifest retained the body ID, fillet ID, radius, and exact edge key. Its target and edge inputs named the inserted move as their producer. After reopening, **Edit Feature** showed the original edge selected and offered Preview.

### Xcode and cleanup

Hosted tests additionally checked exact transformed endpoints, planar face lookup and highlighting, and resolution of both older edge keys after a second move. The full suite passed 430 tests in 76.7 seconds with three opt-in skips and zero failures. All MacCad test instances exited. Hosted scratch, recovery, and MacCad system temporary file inventories matched their baselines.

## Live parameter scrubbing

### Native workflow

Clicking the **plate_depth** value focused its exact `stock_width / 2` expression. Dragging the value from 8 to 11 mm opened Proposed automatically and showed 26,400 mm³. The formula became `stock_width / 2 + 3 mm`. Current showed the original 19,200 mm³ in the same view.

Dragging **stock_width** from 16 to 18 mm moved the linked depth to 12 mm. Dragging **plate_depth** again set it to 14 mm with one offset, `stock_width / 2 + 5 mm`. Apply produced 33,600 mm³. One Undo restored 19,200 mm³, and Redo restored 33,600 mm³. The saved manifest and reopened app retained the original body identity, the Extrude's named input, and the adjusted expression.

### Xcode and cleanup

Hosted tests covered a live preview from the first scrub, coalescing, stale Apply rejection, the last valid preview during an invalid draft, authoring units, and formula dependency retention. The full suite passed 432 tests in 76.6 seconds with three opt-in skips and zero failures. All test app instances exited. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Blueprint overall dimensions

### Native workflow

Isometric showed the combined 100 × 40 × 15 mm bounds of **Main Plate** and **Spacer**. Selecting **Main Plate** and choosing **Top** and **Fit Dimensions in Blueprint** showed full X 60 mm and Y 40 mm witness lines. Moving the divider across the plate replaced those lines with the same readout in the remaining pane.

In Front, **Main Plate** showed X 60 mm and Z 8 mm. **Spacer** showed X 20 mm and Z 15 mm. Undo stayed disabled through selection, dimension toggles, orientation changes, and fitting. Hiding the selected spacer cleared its dimensions. Clearing the selection and switching units to centimeters showed X 6 cm and Z 0.8 cm for the remaining plate. Section paused the overlay, and closing Section restored it. The fixture's visibility and unit changes were discarded.

### Xcode and cleanup

Hosted tests checked exact B-rep extents at translated positions, all standard axis orders, witness placement, clipped and isometric behavior, and hidden-body selection. The full suite passed 433 tests in 77.2 seconds with three opt-in skips and zero failures. All test app instances exited. Hosted scratch was empty and recovery and MacCad system temporary file inventories matched their baselines.

## Sketch marquee selection

### Native workflow

In **Select**, a left-to-right box took the rectangle's four lines and left the partly enclosed circle unselected. Dragging the same box right to left selected the circle and all four lines. Command-A then selected all six curves, including the construction axis. With the Rectangle Width field focused, Command-A selected its text and preserved the curve selection.

The four lines from the window selection opened **Mirror Sketch** with the construction axis. Preview offered Apply Mirror, and Cancel returned to the unchanged sketch with Undo still disabled. The native package stayed unchanged.

### Xcode and cleanup

Hosted tests covered real curve contact, including signed arcs and a cubic tangent, whole-curve selection versus control-handle bounds, Command-drag toggle and Escape cancellation in the selection state, and Select All without a document or sketch edit. The full suite passed 436 tests in 77.5 seconds with three opt-in skips and zero failures. All test app instances exited. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Bulk sketch deletion

### Native workflow

Selecting one generated offset circle and one independent circle showed **Removes 3 curves and 2 linked offsets**. Both Delete keys removed those curves in the sketch, leaving the original 60 mm circle. One Undo restored the independent circle and both linked offsets. With Rectangle Width focused, Delete removed its text and the two-curve selection and linked offsets remained.

**Delete Selected Curves** then applied the same removal from the ledger. The surviving circle extruded to 8 mm and produced one valid 22,619.467 mm³ solid. Save and reopen reproduced that volume. The saved sketch kept its identity and original source curve, and contained neither linked offset.

### Xcode and cleanup

Hosted tests verified chained outline deletion, attached constraints and formulas, removal of a projected edge's input, point-only selection, and exact sketch Undo and Redo. The full suite passed 437 tests in 76.6 seconds with three opt-in skips and zero failures. All test app instances exited. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Sketch copy and paste

### Native workflow

Command-A and Command-C copied four curves from the source sketch. Command-V opened **Paste Sketch** in an empty destination sketch, and clicking the canvas placed the preview. Setting the anchor to X = 18 mm and Y = 11 mm showed a fully constrained rectangle before Apply. Command-C and Command-V also copied text between the focused coordinate fields. **Apply Paste** added four curves and 11 constraints. One Sketch Undo restored the empty sketch, and Redo restored the fully constrained rectangle.

The copied rectangle extruded to one valid 60 × 40 × 8 mm OCCT solid with a volume of 19,200 mm³. The saved package kept distinct curve and constraint identities in both sketches. A cold reopen reproduced the same solid and dimensions. Both native test instances were quit.

### Xcode and cleanup

Hosted coverage checks duplicate rejection, constraint and formula remapping, Sketch Undo and Redo, and evaluated dimensions when pasting into a document with different values for the same parameter names. A standalone sketch check also exercised linked and partial outline groups.

The full hosted suite passed 438 tests in 76.8 seconds with three opt-in skips and zero failures. The test host exited and hosted scratch was empty. Recovery and MacCad system temporary file inventories matched their baselines.

## Move Sketch Curves

### Native workflow

Moving one edge of a constrained rectangle reported its Coincident constraint to the remaining curves. Selecting all four edges and entering X = 18 mm and Y = −12 mm produced a fully constrained preview. **Fit** framed both the original and proposed rectangles. Entering 150,000 mm kept the previous drawing visible, reported the coordinate limit, and disabled Apply. One Sketch Undo restored the original anchor at (0, 0) mm, and Redo restored (18, −12) mm.

The translated stock met the original Hole center near its edge, opening a 1 mm circular cap at the side. Before **Apply Move**, MacCad showed the body volume changing from 18,969.967 to 18,984.473 mm³. The extrusion, fillet, and Hole all remained valid. The native package retained the curve and constraint IDs, body ID, and original downstream feature records. A cold reopen reproduced the proposed volume and the 60 × 40 × 8 mm stock dimensions. Every native test instance was quit.

### Xcode and geometry checks

Hosted coverage translates a parameter-driven rectangle and its linked inward offset. It checks shifted fixed-coordinate formulas, retained width and wall formulas, original curve and body identities, and unchanged OCCT volume after Finish Sketch and package replay. The tests exercise a rejected revision, retained previous preview, one Sketch Undo step, and explanations for constraints that reach the origin or unselected curves. A standalone sketch check translates signed arcs and cubic splines, replays chained outline offsets, and rejects projected curves and duplicate destinations.

The downstream Hole regression computes the expected change from the area of a circular cap and checks the reported volumes before Apply. The full hosted suite passed 441 tests in 76.8 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Associative Hole placement

### Native workflow

Switching an existing blind Hole from **Authored Frame** to **Face Centroid** converted the original (30, 25) mm coordinates to (0, 4.25) mm offsets on the filleted plate. **Center Hole on Face** set both offsets to zero. After changing to a circular pattern, **Center Pattern on Face** cleared a 3 mm orbit offset and kept a 20 mm pitch diameter. The guide displayed the four openings and the centroid reference.

The four-hole pattern preview showed 18,366.781 mm³. Translating the stock sketch by (+18, −12) mm left the fillet and Hole valid and produced the same volume. The saved package retained all feature IDs, the Hole support reference, and the body identity. Cold reopening showed the same volume, Face Centroid mode, four instances, and zero orbit offsets. Both native test instances were quit.

### Xcode and geometry checks

The bolt circle regression uses a rectangular plate with an off-center through opening. It derives the trimmed planar face centroid analytically, checks four counterbore rim centers and the exact removed volume, and verifies that the ring follows a stock translation and width change with a named orbit offset. It checks the original body and support references through Undo, Redo, and cold package replay. Separate checks exercise the omitted legacy placement key and the formula-preserving conversion between placement origins.

The full hosted suite passed 443 tests in 77.1 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Stacked Stock Hole

The hosted native workflow uses two plates separated by an air gap, plus a third plate outside the drill path. It selects the entry face in the Metal viewport, adds the lower plate with **Pick Additional Stock**, and checks a 4 mm through bore with an 8 mm × 2 mm counterbore. It checks per-body removal, Escape from stock picking, rejection of the third plate, and both body identities through Apply, Undo, Redo, and a native save and reopen.

The drawing fixture compares the verified 8 mm entrance on the first plate with the 4 mm entrance on the lower plate. The concentric fixture drills round stock and checks that the callout identifies the drilled rim and leaves out the shared blind depth. Geometry coverage also checks separate targets hit by different sketch centers, circular omissions, named depths, lost-stock repair, preserved planar references, and cancellation before any output is published.

The stack removed approximately 125.66 mm³ from the entry plate and 50.27 mm³ from the lower plate. When the distant third plate was added, Preview identified the missed body, disabled Apply, and kept the settled two-plate geometry. The isolated OCCT check measured the pointed side breakout as a 10π/3 mm³ half notch. The same cutter removed 40π mm³ from the front plate. A second case drilled two side notches into one plate and matched the aggregate Common and Cut volumes.

The generated lower-plate PDF contains the Ø4 mm entry callout. Its leader resolves to the visible entry in the Top view. The final full Xcode suite passed 1,010 tests, including 16 new Stacked Stock tests, with three opt-in skips and zero failures in 282.39 seconds. Source checksums matched. No test hosts or managed scratch remained, the 96 recovery paths matched their baseline, and the test-generated macOS window state was removed.

## Sketch Plane Hole and Split Body

In the native app, a two-center XY layout drove two holes in Reverse on selected stock below the plane. The viewport showed the drill direction and selected both bodies by click. Through All removed 24π and 20π mm³. An 11 mm blind cut removed 24π and 8π mm³ measured from the same sketch plane. Switching to Plane Normal identified the missed stock and kept the last valid preview. Apply, Undo, Redo, and save and reopen kept both body identities. The rear plate drawing showed the verified Ø4 mm opening on the stock surface at Z = −9 mm.

The angled split fixture used the same saved plane and offset as its source moved from X + Z = 12 mm to X + Z = 16 mm. Native half volumes changed from 2,100 and 9,900 mm³ to 3,300 and 8,700 mm³. Both half identities and a dependent sketch attached to the cut face survived the edit. The native inspector selected a hidden sketch by name, excluded a later sketch from the choices, and repaired a suppressed source. **Keep Positive** retained the positive body through save and reopen.

All 10 focused tests passed in 0.67 seconds. The full Xcode suite passed 1,034 tests with three opt-in skips and zero failures in 283.76 seconds. Source checksums matched. No test hosts or managed scratch remained, the 96 recovery paths matched their baseline, and the test-generated macOS window state was removed.

## Standalone sketch points

The hosted native workflow placed two points with **Point**, selected both in Sketch, exported their markers to PNG, and picked the finished sketch by clicking a marker over the stock in the Solid viewport. **Hole** drilled two Ø4 mm Reverse Through All holes and removed 48π mm³ from the 6 mm plate. Saving and reopening retained both selected center IDs and the stock body ID.

The parameter fixture moved a point's X coordinate from 12 mm to 18 mm. The original hole and its repeated copy both moved 6 mm, retained their exact opening diameters and spacing, and replayed on reopen. Deleting the point identified the missing center by ID. Reassigning the Hole to another point rebuilt the repeat. A mixed profile retained its exact extrusion and STEP volume, while DXF exported its closed outline.

All 13 focused tests passed. The full Xcode suite passed 1,046 tests with three opt-in skips and zero failures in 288.43 seconds. Source checksums matched. The hosted app exited, managed scratch was empty, the 96 recovery paths matched their baseline, and the test-generated window state was removed.

## Face distance

### Native workflow

Searching Command-K for “wall thickness” opened **Measure Face Distance**, with **Distance → Faces** selected. On the blind-pocket plate, clicking the pocket floor and choosing the stock top in **Subshape Selection** showed **Minimum Face Distance 4 mm** and signed differences of X = 0 mm, Y = 0 mm, and Z = +4 mm. The isometric viewport showed the labeled closest-point span beside the pocket. Switching to **Vertices** cleared the face picks and restored the vertex prompt. Undo stayed disabled and the saved manifest was byte-for-byte unchanged.

### Xcode and geometry checks

Hosted coverage measures 4 mm between opposite faces of one body, 4.690416 mm between the nearest corners of two trimmed faces, and 16 mm between a planar face and a cylindrical wall. It checks ordered witness points, zero at contact, and rejection of duplicate and missing references. The app regression preserves two preselected faces when opening **Measure Face Distance**, checks the face pick filter and inch formatting, and leaves the manifest and undo history intact.

A standalone OCCT check exercised a trimmed oblique gap at a large world offset and two intersecting spherical face interiors. The crossing measured zero with a witness point on the intersection circle.

The full hosted suite passed 445 tests in 77.4 seconds with three opt-in skips and zero failures. The native app and hosted test process exited. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Align Faces

### Native workflow

Command-K opened **Align Faces** for the moving block. Clicking the fixed plate while picking the moving face left the pick active and identified the required body. Selecting one top face from each body with opposing normals, a 3 mm gap, and a 90° twist previewed the block centered above the plate. Preview showed 14 × 20 × 6 mm and the original 1,680 mm³ volume. Canceling a replacement pick restored that preview. After Apply, **Check Interference** independently measured 3 mm of clearance between the two bodies.

The saved package retained both body identities and the two face references. On cold reopen the Move / Rotate feature was valid and the inspector showed the same face roles, dimensions, gap, and twist. Both native test instances were quit.

### Xcode and geometry checks

Hosted coverage aligns an independent block to an oblique planar face with an off-center opening. It compares the exact trimmed centroid, normal, twist, and OCCT bounds with analytic values. It verifies the original body and face references, a sketch on the moved face, and Blueprint placement. The named gap and twist survive an upstream fixed-body move, Undo, Redo, and cold package replay. The regressions also exercise a suppressed fixed support, both normal directions, and the deterministic half turn.

A standalone OCCT and Swift check verified an orthogonal alignment with a 90° twist and 2 mm gap. Changing the fixed stock upstream moved the aligned centroid while retaining the original body and face references.

The full hosted suite passed 447 tests in 77.6 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Two-distance chamfer

### Native workflow

Command-K located **Chamfer** when searching for “two distances.” Selecting a 60 mm edge offered its two adjacent reference faces. Clicking the top face in the viewport selected it as the reference, and setbacks of 3 mm and 1 mm previewed a volume of 19,110 mm³. Entering a 100 mm other-side setback kept the previous solid visible and disabled Apply. Restoring 1 mm recovered the valid preview.

The applied top face measured 2,220 mm². The saved package retained the target body ID and the exact edge and reference face. On cold reopen, the valid Chamfer showed both setbacks and the same 19,110 mm³ volume. Every native test instance was quit.

### Xcode and geometry checks

Hosted coverage checks reference faces for one edge and a pair of edges, rejects a nonadjacent reference, and verifies the exact setback vertices and removed volume. Switching the reference face reverses the setbacks. Changing a named expression preserves the original target body identity, and the updated result replays through Undo, Redo, and package reopen.

The standalone OCCT check cut a 60 × 40 × 8 mm block with 3 mm and 1 mm setbacks along a 60 mm edge. Each reference choice removed 90 mm³. Using the top reference left 2,220 mm² of the top face and 420 mm² of the side. Using the side reference left 2,340 mm² of the top face and 300 mm² of the side.

The full hosted suite passed 448 tests in 77.8 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Distance-and-angle chamfer

### Native workflow

On an oblique wedge, **Distance and Angle** accepted the top reference face, a 3 mm setback, and a 30° bevel. The preview volume was 1,526.951 mm³. A 100° edit was incompatible with the corner, leaving the same preview visible and Apply disabled. Restoring 30° recovered the valid preview. After Apply, **Measure Angle** independently read 30° between the top and bevel faces.

The saved feature retained the body ID and the exact edge and reference face. Cold reopen reproduced the valid 3 mm and 30° chamfer and the same volume. Both native test instances were quit.

### Xcode and geometry checks

Hosted coverage compares the exact setback vertices, bevel normal, and volume on an oblique stock edge against analytic geometry. It drives the angle with a named parameter, changes the adjacent face angle while retaining the edge and reference face, and checks the original body identity through Undo, Redo, and cold package replay. Native decoding rejects a chamfer that specifies both a second distance and a bevel angle.

Standalone OCCT checks also passed for both reference sides on right and oblique edges, including a valid obtuse bevel where the corner supports it.

The full hosted suite passed 449 tests in 77.3 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Thin Wall Extrude

### Native workflow

Command Search opened **Thin Extrude** with the open Curved Rib Path selected and a 2 mm centered wall. At 10 mm extrusion depth, the analytic line and tangent bend previewed as one 714.159 mm³ solid. Entering 30 mm collapsed the inner arc, kept the previous preview visible, and disabled Apply. Restoring 2 mm enabled Apply. The saved feature reopened as Valid with 2 mm wall thickness, 10 mm depth, and the same volume. Both native test instances exited.

### Xcode and geometry checks

Hosted checks rebuilt the curved wall after an upstream path and named thickness edit, preserving the body and a downstream sketch attached to its cap through Undo, Redo, and package reopen. They also verified exact miter and annulus volumes, rejected a branched path and collapsed inner radius, and repeated a thin through-cut with the rectangular pattern. Standalone checks covered closed polygon and arc paths, a 64-segment path at 0.002 mm, and the existing sketch Offset workflow.

The full hosted suite passed 452 tests in 77.4 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Boolean Intersect with a reusable tool

### Native workflow

Command Search found **Boolean** by searching for Intersect. **Intersect** with **Keep Tool Body** enabled showed the isolated 384 mm³ shared solid and 616 mm³ removed from Stock. The unrelated Remote Tool stayed visible. Selecting Remote Tool as the operand reported that Intersect requires shared solid volume. The preceding preview stayed on screen and Apply was disabled.

Restoring Overlap Tool enabled Apply. The saved target retained its body ID and reopened as a Valid 6 × 8 × 8 mm solid. Overlap Tool remained an independently visible body, and the feature inspector retained the operation and Keep Tool Body setting. Both native test instances exited.

### Xcode and geometry checks

Hosted checks covered containment in either operand order, rejection of contact and multiple overlap solids, and reuse of the retained tool in a subsequent Move / Rotate. Reducing the tool depth from 8 to 6 mm changed the intersection from 384 to 288 mm³ and preserved a sketch attached to its tool-derived face through Undo, Redo, and package replay. Changing the Boolean to consume the tool identified the subsequent move in downstream review. Standalone OCCT checks also covered point and edge contact, a 0.001 mm cube, and overlap far from the origin.

The full hosted suite passed 454 tests in 77.9 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Project Face Boundary

### Native workflow

In an XY sketch offset 12 mm, **Project Face Boundary** picked the master plate’s top face in the native viewport. It showed four straight outer edges and the circular opening as five linked Profile curves. **Add Linked Boundary** created a fully constrained sketch with 0 DOF. One Sketch Undo cleared all five links and one Redo restored them.

The projected sketch extruded into an independent 60 × 40 × 3 mm plate at 6,964.381 mm³. The saved package contained five persistent source-edge links. Cold reopen showed the sketch and extrusion as Valid and reproduced the exact displayed volume. Both native test instances exited.

### Xcode and geometry checks

The hosted check rejects perpendicular faces and duplicate links without modifying the sketch. It changes the same linked curves from Construction to Profile, then grows the source width from 60 to 70 mm and the bore radius from 5 to 7 mm. The dependent body keeps its identity and follows both changes through Undo, Redo, and package replay. Standalone OCCT checks enumerated both cap orientations of a plate with two openings, the single rim of a disk, and rejection of a cylindrical face.

The full hosted suite passed 455 tests in 77.6 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Multi-body profile Cut

Selected a second plate with native AppKit pointer events during **Cut → Multiple Bodies → Pick Targets**. Through All removed 400 mm³ and 560 mm³ from the selected plates. A third intersected plate kept its original version. Adding a disjoint target identified its row, disabled Apply, and kept the previous preview. Escape during target picking restored the earlier scope. Apply, Undo, Redo, and save and reopen preserved the intended body versions and target order.

OCCT replay verified reverse Fixed Depth and symmetric Through All. A named slot width edit increased removal on the stacked plates from 280 and 200 mm³ to 420 and 300 mm³. The scope kept each body's authored placement, retargeted both downstream features after historical insertion, and retained a verified drawing hole callout on the second target. A separate OCCT probe completed 64 selected cuts in 0.30 seconds. A disjoint final target in that fixture published none of the preceding 63 feasible cuts.

## Multi-body Revolve Cut

A 90° Revolve Cut used the direction of an exact off-origin B-rep edge. Two disks lost (4\pi) and (8\pi) mm³. Native overlap probes found the cut on the intended side of the axis and stock on the opposite side. Undo, Redo, and a cold reopen retained the ordered targets and the reference edge. Adding a disjoint final target identified its row and published none of the earlier cuts.

Rectangular pattern copies cut separate selected disks. Each disk reported the copy position that missed it. A patterned Extrude Through All also cut at its shifted start plane and reported missed positions by target.

## Capture intersecting targets

The hosted document captured one plate at Fixed Depth and two at Through All, including a hidden plate. It excluded face-only contact and stock added later in the timeline. A captured Revolve scope excluded stock inside the tool's bore and axial face contact. Preview and Apply cut the two selected solids and saved the ordered scope. Canceling a check restored ready Preview, changing the draft discarded the pending result, and a reverse cut with no hits retained the earlier scope and preview.

Native proofs measured 128 mm³ for overlapping and duplicate cutters, counted tangent contact as zero, and reset all outputs on cancellation. The transient Through All cutter spanned ±160,000 mm and verified 125.664 mm³ of overlap with stock 99,500 mm from the origin. The 65-target fixture diagnosed the limit without truncating the selection.

The 19 focused tests passed in 1.40 seconds. The integrated December 11, 2026 Xcode run covered both milestones with 981 passes, three opt-in skips, and zero failures in 281.07 seconds of testing. Source checksums matched. The test host exited, managed scratch was empty, and the recovery inventory matched its baseline. Removed the test-generated macOS window state.

## Connected multi-body profile Join

Capture in the hosted app kept Right Block primary even though it was last in spatial order. The bridging extrusion added 960 mm³ beyond the 3,000 mm³ stock union. Preview produced one 3,960 mm³ solid in the primary's color. Adding Distant Block in the native viewport disabled Apply and kept the ready result visible. Apply absorbed the two selected secondary bodies and kept the primary ID and name. Undo restored the three source bodies. Redo and save and reopen kept the original order. Promoting Left Block in a reopened draft previewed that body as the survivor.

OCCT accepted an explicitly selected face-only connection and a stock connected indirectly through another stock body. Two overlapping solids measured 96 mm³ before the tool and 100 mm³ after it. A contained tool produced a no-material-effect diagnostic. A patterned Revolve Join added (146\pi) mm³ beyond the stock union. The joined body retained a verified drawing hole on absorbed stock. Native face proofs preserved distinct source caps and rejected ambiguous aliases.

Changing the primary on a feature with downstream references flagged a Move and an assembly joint tied to the former output. Explicit reference repair restored the Move. The 23 focused tests passed in 1.67 seconds. The full Xcode suite passed 994 tests with three opt-in skips and zero failures in 285.02 seconds. Source checksums matched, the host exited, managed scratch was empty, and all 97 recovery entries matched the baseline. The test-generated macOS window state was removed.

## Associative Repeat Feature

The hosted MacCad workflow selected an existing through Hole and used the timeline’s **Repeat Feature** action. A 15 mm Linear X pattern added two holes to the same plate and reported 64π mm³ of material removed. A 40 mm step missed stock at the last position and kept the previous preview. The pattern and its source survived Undo, Redo, and reopen. Editing the original diameter from 4 to 6 mm updated the whole pattern and preserved the body ID. The drawing retained the original callout and placed a separate two-hole callout on the verified repeated openings.

The native viewport picked the center of a new circular arrangement in the source plane. A −180° sweep retained the original and produced two new cuts. Geometry tests also exercised a signed YZ pocket pattern, ordered connected joins, source repair, and a Through All Hole repeated after the stock grew from 8 to 18 mm and moved rigidly.

All 14 focused tests passed in 0.75 seconds. The full Xcode suite passed 1,024 tests with three opt-in skips and zero failures in 282.88 seconds. Source checksums matched. No test hosts or managed scratch remained, the 96 recovery paths matched their baseline, and the test-generated macOS window state was removed.

## Direct repeat arrangement

The hosted AppKit canvas received pointer drags on a rotated and translated drill plate displayed in inches. A spacing formula locked the handle until consent. Escape kept the formula and the settled preview. Moving the first copy to a 1 mm step kept the preview and disabled Apply when OCCT rejected the overlap. Moving to −16 mm rebuilt two new Ø4 mm holes and removed 64π mm³. Undo and Redo restored the expected body versions, and changing the source canceled the active drag.

For a circular repeat, a 3 mm horizontal center drag changed only X and retained the arithmetic Y formula. The sweep dragged continuously from −175° to −205° across the angle boundary. The exact world-space openings, named count, arithmetic formula, and body ID survived native save and reopen. A separate test exercised both angle directions and the one-turn limit.

All 17 focused tests passed. The full Xcode suite passed 1,049 tests with three opt-in skips and zero failures in 289.10 seconds. Source checksums matched. The test host exited, managed scratch was empty, all 96 recovery paths matched their baseline, and the test-generated window state was removed.

With a saved formula on the center, withdrawing replacement consent during a viewport pick now ends the pick immediately without editing the formula. The three hosted workflow tests passed. The full Xcode suite again passed 1,049 tests with three opt-in skips and zero failures in 287.91 seconds. Test processes and scratch were cleared, and the recovery inventory matched its baseline.

## Offset start planes for Extrude and Cut

### Native workflow

The **Start** picker switched to **Offset Plane** and displayed a separate amber outline above the spacer sketch. The named parameter `lift` set a 15 mm offset. A 12 mm symmetric extrusion previewed one 60 × 40 × 12 mm solid at 28,800 mm³. Entering 100,001 mm kept the preceding preview visible and disabled Apply. Restoring `lift` enabled Apply. Cold reopen reproduced the valid solid, and **Edit Feature** restored the expression in the offset field. Both native test instances exited.

### Xcode and geometry checks

Hosted checks moved the midpoint of a symmetric extrusion from 5 mm to −7 mm and preserved its body, an end-cap sketch, and a downstream shell floor through Undo, Redo, and reopening. A patterned Reverse Through All cut started inside the stock and retained distinct entry and floor rims. A circular pattern snapped to its center on the shifted plane in an isometric view. Thin Wall To Face used the shifted start and preserved the committed body when an edit placed the start beyond the termination face.

The full hosted suite passed 458 tests in 78.1 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Mass Properties

### Native workflow

**Mass Properties** measured the off-center-bore plate at 18,571.681469 mm³ and 6,494.247780 mm², with its center of mass at (30.507481, 20.338321, 4) mm. A density of 2,700 kg/m³ gave 0.050144 kg, (I_{zz}) of 2.18728 × 10⁻⁵ kg·m², and signed (I_{xy}) of 2.63078 × 10⁻⁷ kg·m². The other off-diagonal values were within 6 × 10⁻²³ kg·m² of zero. Entering a negative density flagged the input and kept the geometric reading. Flipping the section at Y = 20 mm clipped the viewport marker while the full-body reading stayed visible. The native app exited and the saved manifest matched its starting bytes.

### Xcode and geometry checks

Hosted checks compare the computed centroid and signed inertia tensor with analytic results for a rotated box, a Boolean through-bore, and an eccentric circular loft. The box keeps the same tensor after a large translation. A held work request verifies that changing bodies or measurement modes cancels the previous result. Hidden bodies remain measurable through the picker while their center markers stay off screen. Standalone checks also covered a sealed cavity and a far-origin sphere. The calculation integrates B-rep geometry and reports the tensor at the center of mass. [OCCT property integration](https://occt3d.com/dev/doc/refman/html/class_b_rep_g_prop.html) · [OCCT centroidal tensor convention](https://occt3d.com/dev/doc/refman/html/class_g_prop___g_props.html)

The full hosted suite passed 462 tests in 77.8 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Patterned Extrude Join

### Native workflow

**Extrude → Join** showed six placement outlines on Stock Plate for a 3 × 2 grid with a named 15 mm column pitch and a 12 mm row pitch. The preview added 1,017.876 mm³ and reported one 20,217.876 mm³ solid. A 100 mm column step detached the copies, kept the last valid preview visible, and disabled Apply. Restoring `boss_pitch` enabled Apply. The saved part cold-reopened with one Valid stock body, six fused bosses, and the editable pitch expression. The final rebuilt app replayed that package at the same volume. Every native test instance exited.

### Xcode and geometry checks

Hosted checks grew the grid from six to nine bosses and changed the named pitch from 15 to 16.5 mm. A Hole on a non-seed boss followed its cap through the edit, Undo, Redo, and package reopen with the original stock identity. Circular To Face tests verified signed partial-sweep positions, exact added volume, and repeatable rim references as the end plane moved. Separate checks rejected detached and fully buried arrays. Standalone checks covered full turns and coalescing a round profile centered on its own orbit.

At both signs of the minimum 0.000001 rad sweep, the seven nearly coincident bosses matched the expected joined volume within 0.0000001 mm³. Those two cases took 10.4 seconds combined and exercised the fallback for overlapping copies. The full hosted suite passed 465 tests in 88.4 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and MacCad system temporary file inventories matched their baselines.

## Shell on existing solids

### Native workflow

**Model → Shell** listed six openings on a STEP plate, including two 254 mm² faces. With a 0.5 mm wall and a 0.8 mm floor, the preview removed 263.52 mm³ and displayed a 244.48 mm³ solid with the original 25.4 × 10 × 2 mm bounds. Look at Opening showed the cavity rim. A 3 mm floor retained the preview and disabled Apply. Restoring the 0.8 mm floor enabled Apply. A cold reopen showed a Valid Shell, the same volume and bounds, and the saved face, wall, and floor in Edit Feature. Both native instances exited.

### Xcode and geometry checks

Hosted checks cover a rotated STEP blank and a moved cylinder. They verify the outside bounds, stable body and floor references, invalid thickness feedback, Undo, Redo, and save/reopen. A sketch on the cylinder's cavity floor followed an upstream Move edit. Standalone checks opened each eligible face of four rotated STEP solids, covering rectangular, rounded rectangular, circular, and obround sections. They also verified annular stock rejection and replay from a cap reference carried forward through a Boolean.

The full hosted suite passed 467 tests in 89.6 seconds with three opt-in skips and zero failures. Hosted scratch was empty. Removing one empty test recovery lock restored the recovery baseline, and the system temporary file inventories matched their baselines.

## Patterns to a sloped face

### Native workflow

A rectangular **Extrude → Join** used `boss_pitch = 15 mm`, a −1 mm start offset, and the upper face of Angled Stop. The three bosses reached different heights on the same sloped plane and added 466.527 mm³ to Stock Plate. Changing the step to −10 mm flagged Column 2, Row 1, kept the previous preview, and disabled Apply. After restoring the named pitch, the saved part cold-reopened with a valid Join, the linked expression, and a stock volume of 19,666.527 mm³.

A circular **Cut** swept two Ø6 pockets through 90° and ended both on the lower face of Angled Stop. It removed 169.646 mm³ and left one 19,030.354 mm³ stock solid. Moving the pivot from (15, 25) to (15, 35) mm flagged Instance 2 and kept the previous preview. Restoring the pivot enabled Apply, and the Cut committed as Valid. The Cut walkthrough used unsaved changes on the disposable fixture so the Join could be checked on cold reopen. Both native instances exited.

### Xcode and geometry checks

Hosted checks verified the exact angles, areas, and volumes of rectangular ribs and circular pocket floors. Moving the stop rebuilt a downstream sketch on a copied floor with the same reference through Undo, Redo, and reopening. Standalone checks covered coincident circular copies, a reachable copy that missed the stock, and failure beyond the 100,000 mm travel limit. Two nearly coincident circular copies at a 0.000001 rad sweep matched the analytic cut volume within 0.000000001 mm³.

The full Xcode suite passed 469 tests in 89.6 seconds with three opt-in skips and zero failures. Hosted scratch was empty. Removing one empty test recovery lock restored the recovery baseline, and the system temporary file inventories matched their baselines.

## Selected sketch contours

### Native workflow

**Extrude → Selected Contours** offered three closed boundaries on Shared Layout. Clicking its open guide left the selection empty. Picking the rectangle and its inner circle produced a 30 × 24 × 8 mm plate with an open bore and 5,357.876 mm³ of material. Escape during contour picking restored the two choices and the preview. Clearing the selection kept the preview and disabled Apply. The checklist restored both contours for Apply.

A second Extrude used only the detached circle in the same sketch to make a Ø12 × 12 mm solid at 1,357.168 mm³. Changing `bore_radius` from 4 to 5 mm rebuilt the first plate at 5,131.681 mm³ and kept the second volume. Both features reopened as Valid with those volumes. In a separate stock document, **Cut → Selected Contours → Through All** used only the detached circle, removed 904.779 mm³, and left one 19,895.221 mm³ solid. Both native instances exited.

### Xcode and replay checks

Hosted checks compare shared-sketch Extrude and Cut volumes, rebuild a named bore, and verify a downstream sketch retains its cap support through Undo, Redo, and reopening. Deleting a selected circle upstream blocks the extrusion and identifies the source sketch. Choosing the remaining closed outline repairs it with the original body and cap identities. Whole Sketch still reports open geometry on the same layout.

The full Xcode suite passed 471 tests in 90.5 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and system temporary file inventories matched their baselines.

## Selected Revolve contours

### Native workflow

**Revolve → Selected Contours** listed the shaft and groove outlines in Turning Layout. The viewport picker kept Construction Line 1 as the axis while selecting the shaft outline. A 360° turn made a Ø24 × 50 mm blank at 22,619.467 mm³. Reusing the same sketch and axis with **Revolve → Cut** removed 989.602 mm³ from the original body and left 21,629.865 mm³. Changing `groove_width` from 5 to 7 mm rebuilt the part at 21,234.025 mm³. Diameter measurement on the groove wall read 18 mm.

A cold reopen showed both Revolve features as Valid and one body at the saved volume. Edit Feature restored the groove contour, Cut mode, and Construction Line 1. Both native instances exited.

### Xcode and replay checks

The hosted shaft-and-groove check verifies exact volumes, the original body, a downstream sketch on the shaft end, invalid-axis preview retention, and replay through Undo, Redo, and reopening. A standalone check removed a selected groove curve and observed a missing profile reference on the Cut while the stock remained Valid. Removing the construction line instead reported a missing axis reference on the stock.

The full Xcode suite passed 472 tests in 90.5 seconds with three opt-in skips and zero failures. Hosted scratch was empty. Removing one empty test recovery lock restored the recovery baseline, and the system temporary file inventories matched their baselines.

## Multi-section rectangular Loft

### Native workflow

**Model → Loft** joined Inlet, Shoulder, Throat, and Outlet into one 24,520 mm³ rectangular transition. The inspector showed +20, +32, and +50 mm from the inlet. Moving Shoulder after Throat marked Section 3, retained the previous solid, and disabled Apply. Sort by Plane restored the preview. Reverse Order switched the distances to −18, −30, and −50 mm and kept the same volume and 46 × 29 × 50 mm bounds.

Changing `shoulder_height` from 20 to 24 mm rebuilt the Loft at 26,016 mm³. A cold reopen showed one Valid solid at that volume with the reverse order and the shoulder at −26 mm from the outlet. Both native instances exited.

### Xcode and geometry checks

Hosted checks verify the analytic volume and midpoint section areas of a four-station transition with rotated rectangular profiles, exact end caps, stable body and face references, source edit replay, Undo, Redo, native reopen, and STEP round-trip. An eight-station check verifies 30 distinct planar faces even when sketches reuse entity IDs, and checks alignment and order errors against their source stations. A small rotated inlet verifies that Loft can resolve the common side directions when the sketch axes fit only the smallest section within tolerance. The standalone 1 mm to 1,000 mm transition matched the analytic volume within 0.000000002 mm³ in both directions.

The full Xcode suite passed 474 tests in 91.0 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and system temporary file inventories matched their baselines.

## Hollow Loft

### Native workflow

**Hollow Loft** joined the inlet, shoulder, and outlet into an open rectangular duct. `duct_wall = 2 mm` produced one 6,904 mm³ solid with 40 × 24 × 42 mm outside bounds. A 6 mm wall marked Outlet and the thickness field, retained the 6,904 mm³ preview, and disabled Apply. Restoring the expression enabled Apply. Increasing `duct_wall` to 3 mm rebuilt the duct at 9,852 mm³ with the same bounds.

A cold reopen showed the valid Loft and restored all three sections and the linked wall expression in Edit Feature. Measure reported 144 mm² at the outlet rim and 348 mm² at the inlet rim. The openings were visible from Top and Bottom. All native test instances exited.

### Xcode and geometry checks

Hosted checks verify exact material volume and intermediate section areas in an eccentric circular reducer, analytic inner and outer rims after STEP exchange, reversed station order, and distinct inside-wall references. The rectangular replay check follows a named thickness edit and rename through Undo, Redo, and reopening. Both opening faces, the original body and exterior references, and a downstream sketch on the outlet face survive the edit. A collapsed opening identifies the affected section and leaves the last valid preview intact.

The full Xcode suite passed 476 tests in 90.8 seconds with three opt-in skips and zero failures. Hosted scratch was empty, and recovery and system temporary file inventories matched their baselines.

## Variable-radius Fillet

### Native workflow

In **Model → Fillet → Variable Radius**, Edge 4 of the 60 × 40 × 16 mm blank showed separate Start and End labels. Linked radii of 2 and 6 mm previewed at 38,176.814 mm³. Swap Ends moved the wider blend to the opposite side and kept the volume and outside dimensions. Entering −1 mm marked End Radius, retained that preview, and disabled Apply. Restoring the expression enabled Apply. Undo restored 38,400 mm³, and Redo restored the fillet at 38,176.814 mm³.

After a cold reopen, the Fillet was Valid. Edit Feature showed the selected edge, both named radius expressions, and reversed endpoint labels. Blueprint showed **R 2 → 6 mm** on the blend. Both native test instances exited.

### Xcode and geometry checks

A 60 × 40 × 16 mm block with a 2 mm to 6 mm taper along its 60 mm edge measured 38,176.81378 mm³. The analytic volume for a linear change in radius is 38,176.81409 mm³. Sampled section areas in both taper directions differed from the analytic areas by less than 0.000012 mm². OCCT fits the taper from 65 radius samples. The probe also checked persistent endpoint order after a rigid rotation and field-specific errors for an unrelated endpoint and an invalid end radius.

The hosted regression exercises the end faces and quarter-span cross section, stable body and underside references after a stock-height edit, named radii and parameter renaming, Undo, Redo, and package replay. It also checks that an unrelated vertex blocks the feature and identifies the source extrusion for repair.

The full Xcode suite passed 477 tests in 92.0 seconds with three opt-in skips and zero failures. Hosted scratch was empty, no test processes remained, and the recovery and system temporary file inventories matched their baselines.

## Circle-center distance

### Native workflow

Command-K opened **Measure Center Distance** on the eight-hole flange. Picking adjacent rims in Top view measured 16.838071 mm, with differences of 6.443651 mm along X, 15.556349 mm along Y, and zero along Z. Opposite rims measured 44 mm, or 4.4 cm after changing the display units. Both the shaded and Blueprint panes showed the center crosshairs and span. Reversing the picks gave −44 mm along X with the same distance. Measurement added no Undo entry. The test discarded its temporary unit edit, kept the saved manifest byte-identical, and closed the app.

### Xcode and geometry checks

The hosted regression measured 22 mm between a semicircular notch and a rim on a rotated and translated body. The notch center differed from its edge centroid by 6/π mm along X. Reversing the picks reversed the signed (12, 14, 12) mm differences and preserved the distance. The regression exercised persistent and mesh-ordinal lookups, preselected edges from Command Search, straight-edge rejection, centimeter formatting, and unchanged history.

The full Xcode suite passed 478 tests in 92.1 seconds with three opt-in skips and zero failures. Hosted scratch was empty, no test processes remained, and the recovery and system temporary inventories matched their baselines.

## Pitch circle inspection

### Native workflow

Command-K opened **Measure Pitch Circle** on the eight-hole flange. Three top rims gave 44 mm with a center at (0, 0, 14) mm. A fourth hole validated that reading. Adding the center bore identified Rim 5 and cleared the guide. **Remove Rim 5** restored the 44 mm reading and the four-rim guide. An XZ section at zero clipped the circle in the Section pane. Flipping the kept side changed the visible arc there, and the shaded pane retained its full view. All selections left Undo disabled.

### Xcode and geometry checks

A standalone probe recovered a 44 mm pitch circle in a tilted plane centered at (49,000, −83,000, 32,500) mm and used a wider triangle when the first three rims were bunched together. It checked rejection of incompatible picks and read two actual rotated OCCT rims by persistent key and mesh ordinal. The Xcode regressions cover a second tilted pattern, including reversed normals, and a STEP flange whose extra center bore fails validation. Removing the bore restores the 44 mm result. Inspection leaves the part history intact.

The full Xcode suite passed 480 tests in 92.0 seconds with three opt-in skips and zero failures. Both native test instances exited, the native fixture was byte-identical, hosted scratch was empty, and the recovery and system temporary inventories matched their baselines.

## Hole pattern omissions

### Native workflow

On the rectangular plate, clicking Row 2, Column 2 in **Pick Positions** changed the omission count and marked the position with an ×. Escape restored all six positions. Picking that cell again and choosing **Done Picking** produced a five-hole preview at 18,697.345 mm³. Undo restored six holes at 18,596.814 mm³. Redo restored the omitted cell, and the saved manifest kept its row and column.

On the circular flange, unchecking **Instance 2** left solid stock in place of the shaft and countersink. The five-hole preview measured 40,428.109 mm³. A cold reopen preserved the omitted instance and volume. **Restore All** previewed six countersinks at 40,218.669 mm³. Cancel preserved the saved omission.

### Xcode and geometry checks

The rectangular regression omits two cells in a six-hole grid and follows those same addresses through named count changes, Undo, Redo, and a cold reopen. It checks an unchanged rim reference and distinguishes omitted cells from two genuine stock misses when the grid grows. The circular regression omits instance 2 of a clockwise countersink pattern. It measures the restored shaft and countersink material, checks that the seed and an untouched rim retain their identity, and restores the omitted copy after reopening.

The full Xcode suite passed 482 tests in 92.8 seconds with three opt-in skips and zero failures. All native test instances exited, hosted scratch was empty, and the recovery and system temporary inventories matched their baselines.

## Blind holes with drill points

### Native workflow

Changing the Ø8 mm blind bore from **Flat** to **Drill Point** kept the cylindrical depth at 8 mm. The linked `point_angle = 118 deg` gave a depth of 10.403442 mm to the tip and a preview volume of 37,957.606 mm³. The centered XZ section showed the conical tip above the remaining floor and measured 886.38623 mm² of material. An invalid 180° edit disabled Apply and kept the previous preview. Through All hid the bottom controls and opened the bore through the floor. Returning to Blind restored the named angle and the pointed preview.

After applying and saving, a cold reopen restored the same volume, depth, and angle expression. Selecting the feature in Blueprint showed the 118° point angle and total depth on the bore callout.

### Xcode and geometry checks

The OCCT probe checked standard, counterbored, and countersunk entrances on a Ø4 mm blind hole with 5 mm of cylindrical depth and a 1 mm conical point. Sectioning halfway through the point left a π mm² opening, and each tip removed an additional 4π/3 mm³. The mouth and shaft references survived switching from Flat to Drill Point. A circular pattern produced three conical tips with one omitted position.

The hosted regression verified analytic cross sections and material volume for a counterbored grid with one omission, and preserved the mouth reference through a named angle change and a stock thickness edit. The full Xcode suite passed 483 tests in 92.2 seconds with three opt-in skips and zero failures. All native test instances exited, hosted scratch was empty, and the recovery and system temporary inventories matched their baselines.

## Hole termination to a face

### Native workflow

**Hole → Depth → To Face** stopped a counterbored hole on the top face of a separate End Block. Picking the block's vertical side marked End Face and disabled Apply while keeping the 37,771.681 mm³ plate preview. Choosing Face 6 from the named menu restored the valid result. An XZ section through both bodies measured 968 mm².

Increasing the End Block height from 6 to 9 mm reduced the hole depth from 10 to 7 mm. The section measured 1,040 mm², and a cold reopen showed two valid solids at 41,090.478 mm³ total. The target plate measured 37,922.478 mm³. **Replace End Face** reopened the end picker with the entry face retained.

### Xcode and geometry checks

The parallel-face regression changes the height of a separate end body from 6 to 9 mm and checks the moved counterbore floor, original body and rim, retained end body, Undo, Redo, and cold reopen. Suppressing the end body's producer identifies the end reference for repair. A second regression checks the exact areas and centers of two oblique elliptical floors while the intervening hole is omitted. Moving the end plane too close identifies Column 3, Row 1. Omitting that copy recovers the cut.

The standalone OCCT probe checked standard, counterbored, and countersunk cutters, stable shaft and copy references, circular patterns, and the distinction between coincident, omitted, and missed positions.

The full Xcode suite passed 485 tests in 92.4 seconds with three opt-in skips and zero failures. All native test instances exited, hosted scratch was empty, and the recovery and system temporary inventories matched their baselines.

## Sketch through three vertices

### Native walkthrough

In native Command Search, **Sketch Through Three Vertices** opened an ordered corner picker. Two viewport clicks set the origin at (0, 0, 0) and +X toward (60, 0, 16) mm. The coordinate menu selected (0, 40, 0) mm for the +Y side. Repeating the origin in the third slot kept the last valid guide and disabled **Open Sketch**. Restoring the third corner enabled the face-on preview and sketch entry.

A fully constrained 10 × 8 mm rectangle extruded 5 mm to 400 mm³. Raising the parent stock from 16 to 24 mm changed the extrusion's Z span from 7.407801 to 8.35629 mm while retaining its volume and body identity. Undo and Redo restored the 16 and 24 mm stock depths, respectively.

After a cold reopen, the part showed two valid solids at 58,000 mm³. **Edit Plane Vertices** recovered all three slots, including the updated +X corner at (60, 0, 24) mm. The sketch reopened as **Three Vertices** with 0 DOF and retained its 10 mm and 8 mm dimensions.

### Xcode and geometry checks

The full suite passed 488 tests in 92.262 seconds with three opt-in skips. The three new regressions cover the picker and its retained preview, exact oblique replay with a named signed offset and dependent extrusion, and single-slot repair after a producer is suppressed. They also check invalid archive inputs, Undo and Redo, and reopening the native package. The focused tests were rerun after the final offset validation and caption changes.

Both native test instances exited. Hosted scratch was empty and the recovery and system temporary inventories matched their baselines after removal of one empty native test lease.

## Multi-tool Boolean

### Native walkthrough

On a 60 × 40 × 12 mm Target Plate, **Add Tool** selected Pocket Tool by name and **Pick Tools** selected Notch Tool in the viewport. Both tools appeared amber against the blue target. The Cut preview removed 2,784 mm³ and left a 26,016 mm³ target. Starting another viewport pick, removing the notch, and pressing Escape restored both rows and the previous preview. Turning **Keep Tools** on cleared the two-body removal count without changing the target volume.

With **Keep Tools** off, one Apply consumed both tools and left Target Plate and the unrelated 1,440 mm³ Spare Block. Undo restored all four bodies at 36,000 mm³. Redo and cold reopening restored the valid Boolean and two solids totaling 27,456 mm³. **Edit Feature** showed both tool names in the original selection order.

### Xcode and geometry checks

The multi-tool regressions verify a Cut with both operands consumed or retained in one transaction. They also verify replay of the second cutter's exact floor through an upstream edit, Undo, Redo, repair of one suppressed tool, and reopening with the saved tool order and target identity. Union accepts a connected chain of overlapping solids and rejects a disconnected tool. Intersect keeps only the volume shared by every operand. An intermediate two-solid common can resolve to one final solid once all operands are included. The viewport regression verifies that Escape restores both selected tools and the two-tool preview before Apply.

The standalone OCCT probe measured shared volumes of 175 and 210 mm³ before and after a tool edit and retained all six face keys. It also checked full containment and rejected empty and contact-only intersections.

The final full Xcode suite passed 492 tests in 92.571 seconds, with three opt-in skips and zero failures. Both native walkthrough instances exited. Hosted scratch was empty, and the recovery and system temporary inventories matched their baselines.

## Rectangular sketch pattern

### Native walkthrough

In the editable through-cut sketch of a 60 × 40 × 10 mm plate, the sketch toolbar patterned one constrained circle into a 3 × 2 grid. The column count used `grid_columns` and X spacing used `grid_x_step`. A zero X step disabled Apply while keeping the six-circle preview at 0 DOF. Restoring the expression let the pattern apply as one Sketch Undo entry. Undo removed the link and Redo restored it.

Finish Sketch rebuilt the six-hole plate to 22,821.903 mm³. Raising `seed_radius` from 2.5 to 3 mm rebuilt all six holes to 22,303.54 mm³. Cold reopening retained the result and both pattern expressions. Make Independent released the five copies for direct editing and showed 15 DOF. One Undo restored the linked grid at 0 DOF.

### Xcode and geometry checks

The four rectangular pattern regressions verify an exact patterned through Cut, signed spacing, named count and spacing, and stable curve identities as positions shrink and return. They cover source edits and replay of construction splines and linked outlines without extra degrees of freedom, duplicate and dependency rejection, and deletion of the pattern with its source. They also verify local preview retention, Sketch Undo and Redo, document Undo and Redo, and recreation of copies during native package replay.

The full Xcode suite passed 496 tests in 93.179 seconds, with three opt-in skips and zero failures. All four focused tests passed again after the final pattern repair and exact linked-outline crossing checks. Both native test instances exited. Hosted scratch was empty and the recovery and system temporary inventories matched their baselines.

## Circular sketch pattern

### Native walkthrough

With one constrained circle selected in **Radial Cut Layout**, Command Search opened **Circular Sketch Pattern**. The −180° preview placed six instances on a clockwise semicircle. Escape during **Pick Center** kept both named center coordinates. Clicking the source center snapped to (60, 40) mm, and the resulting coincident-copy error disabled Apply while keeping the semicircle preview.

Restoring the named center at (40, 40) mm and the named 360° sweep previewed six evenly spaced circles. Finish Sketch rebuilt the 80 × 80 × 10 mm part to 62,821.903 mm³. Changing `seed_radius` from 2.5 to 3 mm resized the holes and rebuilt the part to 62,303.54 mm³. A cold reopen retained that volume, the valid Profile Cut, and all four named pattern expressions.

### Xcode and geometry checks

Hosted tests verify the last point of a signed partial turn and the spacing of every point in a full turn. They compare rotated lines, arcs, and cubic splines with their exact placements and check mixed rectangular and circular patterns, detachment, and rejection of coincident copies. The command test covers accepting and canceling a center pick and keeping the last valid preview when an edit fails.

The OCCT test verifies the cut's volume and each top rim across named count, center, sweep, and seed-radius changes. Surviving and returning curve identities persist across count changes. Undo, Redo, and reopening replay the result from the links in the saved sketch.

The final full Xcode suite passed 500 tests in 92.947 seconds with three opt-in skips and zero failures. Both native walkthrough instances exited. Hosted scratch was empty and the recovery and system temporary inventories matched their baselines.

## Linked Mirror Sketch

### Native walkthrough

In **Symmetric Cut Layout**, **Link to Source** reflected the constrained circle across Line 2 at X = 30 mm. Choosing Line 3 through the source center rejected the coincident copy, kept the previous preview, and disabled Apply. Restoring Line 2 allowed the two-hole cut to rebuild to 23,607.301 mm³.

Changing `symmetry_x` from 30 to 32 mm and `seed_radius` from 2.5 to 3 mm rebuilt the part to 23,434.513 mm³. **Measure Center Distance** read 40 mm between the bores. A cold reopen retained the valid cut and the editable Line 2 link. Making the copy independent exposed three degrees of freedom, and one Sketch Undo restored the link and 0 DOF.

### Xcode and geometry checks

The linked mirror tests verify exact reflection of lines, circular arcs, and cubic spline controls, with unchanged sketch degrees of freedom. They cover loss or detachment of a link, coexistence with patterns, rejection of generated inputs and coincident copies, and local Undo and Redo. The command test changes to an invalid axis and verifies that the last valid preview stays visible while Apply is disabled.

The OCCT replay test moves the mirror line and changes the seed radius through named expressions. It checks the reflected bore's exact wall geometry using its original persistent face key and verifies the two-hole cut's volume. Document Undo, Redo, and cold archive replay retain the geometry and link IDs.

The full Xcode suite passed 504 tests in 92.859 seconds with three opt-in skips and zero failures. Both native test instances exited, hosted scratch was empty, and the recovery and system temporary inventories matched their baselines.

## Mixed rectangular and circular lofts

### Native walkthrough

**Model → Loft** connected a 60 × 40 mm rectangular inlet to an offset Ø30 mm round outlet 36 mm above it. The solid preview measured 53,642.748 mm³. **Hollow Loft** with `duct_wall = 2 mm` produced one 10,034.868 mm³ solid with the same 60 × 40 × 36 mm outside bounds. **Look at Section** aligned the view to the outlet and showed the open bore.

Entering a 15 mm wall kept the 10,034.868 mm³ preview and disabled Apply. Restoring the expression and reversing the sections kept the volume. The inspector put the inlet 36 mm below the outlet. After Apply, changing `outlet_radius` to 17 mm rebuilt the duct to 10,510.972 mm³. A cold reopen restored the valid body, the reversed order, the Ø34 mm outlet, and the linked wall expression in Edit Feature.

### Xcode and geometry checks

The hosted tests verify the volumes and intermediate section areas, exact circular rims and STEP round-trip, and stable references when reversing the sections. The Hollow Loft replay test checks both open end rings and a downstream sketch attached to the outlet cap through named dimension edits, Undo, Redo, and reopening. A standalone probe also confirmed that a mixed loft with an intermediate rectangular station remains valid and that rotating the rectangular sketch through 45° retains its exterior face keys.

The full Xcode suite executed 509 tests in 93.857 seconds with three opt-in skips and zero failures. Both native test instances exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines.

## Hole placement from sketch centers

### Native walkthrough

**Placement → Sketch Centers** projected the circles from **Mounting Layout** at Z = 18 mm onto the entry face of the 70 × 50 × 14 mm plate. The checklist and viewport guides showed the selected positions. A Ø5 mm Through All shaft with a Ø8 mm counterbore 2.5 mm deep cut three openings, leaving 47,945.603 mm³. Checking the fourth center at X = 77 mm marked that row, kept the previous solid, and disabled Apply. Unchecking it restored Apply.

**Edit Layout** opened the linked sketch. Cancel Sketch restored the three-center preview. After Apply, Blueprint attached a `3× Ø5 mm` callout and the counterbore dimensions to a visible opening. Changing `mount_x` from 13 to 23 mm moved the first bore. **Measure Center Distance** reported 25.179357 mm between the first two bores with offsets of 25 mm in X and 3 mm in Y.

A cold reopen in the final Debug build restored the valid 47,945.603 mm³ solid. Edit Feature showed the updated center at X = 23 mm, the three selected centers, and the Through All counterbore settings.

### Xcode and geometry checks

Hosted tests cover projection from an offset plane, a construction arc center, named coordinate replay, indexed missing and off-face selections, and Blueprint anchoring to an actual entrance rim. Removing the first center retains the surviving rim and floor references and a downstream sketch on that floor. Undo, Redo, and reopening preserve the surviving holes. The standalone OCCT probe verified pointed counterbores and countersinks terminated by an oblique plane, including the position reported for an unreachable end.

The full Xcode suite executed 511 tests in 94.143 seconds with three opt-in skips and zero failures. Both native test instances exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines.

## Sketch Chamfer

### Native walkthrough

On the fully constrained 60 × 40 mm plate sketch, picking the bottom and right sides produced a 2 mm equal-setback preview. **Two Distances** labeled the sides in the canvas and previewed `setback_x = 8 mm` and `setback_y = 5 mm`. A 75 mm setback was rejected. The previous bevel remained visible, and Apply became available again after restoring the expression and previewing.

Apply, Sketch Undo, and Redo each acted on the bevel as one edit. After Finish Sketch the 10 mm extrusion measured 23,800 mm³. Changing `plate_width` to 64 mm and `setback_x` to 12 mm kept the beveled body and rebuilt it to 25,300 mm³. A cold reopen restored that volume, all three named bindings, and a fully constrained sketch with 0 DOF.

### Xcode and geometry checks

The hosted regressions checked both setback modes, ordered selection, retained full-side dimensions, corner and crossing rejection, and the stale preview guard. A downstream Move on the original extrusion was listed for review. Finish Sketch kept the committed document intact until Keep, then published the bevel and marked the Move blocked. The new profile result and all seven face keys survived subsequent named edits, Undo, Redo, and package reopening. A standalone solver check covered adjacent chamfers on an oblique profile and rejected an overrun through their shared side.

The final full Xcode suite executed 515 tests in 94.550 seconds with three opt-in skips and zero failures. Both native test instances exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines.

## Mirror Body Join Source

### Native walkthrough

**Join Source** mirrored the drilled 36 × 26 × 12 mm half across the YZ datum. **Fit Mirror** showed one 72 × 26 × 12 mm body at 21,785.416 mm³, with two bores and a continuous top face. The inspector reported 10,892.708 mm³ of added material. A 3 mm offset produced one overlapping 66 mm wide result at 19,913.416 mm³. A −2 mm offset marked the input, kept that preview, and disabled Apply.

Restoring `mirror_offset` applied the flush join to the original **Machined Half** body. Changing `half_width` from 36 to 40 mm rebuilt it at 24,281.416 mm³ and 80 mm wide. A cold reopen restored the valid solid, YZ datum, Join Source mode, and named offset in Edit Feature.

### Xcode and geometry checks

Hosted tests verify exact volumes, six planar exterior faces, distinct persistent bore rims, and a downstream sketch that continues to resolve the original top face through a named width and offset edit. The mirror keeps an independent support body active. Undo, Redo, native reopen, and STEP round-trip reproduce the joined result. Switching back to New Body restores the earlier mirrored copy with its saved name and visibility. Standalone checks also cover edge-only and point-only contact, a coincident reflection, and the ordinary Join overlap requirement.

The full Xcode suite executed 517 tests in 95.521 seconds with three opt-in skips and zero failures. Both native test instances exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines.

## Body Pattern Join Source

### Native walkthrough

**Body Pattern → Join Source** used `tile_count = 4` and `tile_pitch = 20 mm` to join four face-contact tiles in the XY plane. **Fit Pattern** showed one 80 × 16 × 8 mm strip with four through bores and continuous exterior faces. The inspector measured 9,335.221 mm³ and reported 7,001.416 mm³ of added material. A 22 mm pitch marked Column spacing, retained the valid strip, and disabled Apply.

After restoring the named pitch and applying, changing `tile_pitch` to 18 mm rebuilt the same **Perforated Tile** body at 8,567.221 mm³ and 74 mm long. A cold reopen restored one valid body and the editable Join Source mode, XY datum, named pitch, and named count.

### Xcode and geometry checks

Hosted tests verify analytic rectangular and circular unions, a downstream sketch on the original cap reference, distinct bore keys through pitch edits, and a non-consuming planar support for the circular pattern. They also check stale preview retention, Undo, Redo, native reopening, STEP exchange, and restoration of a named hidden copy after switching back to New Bodies. Standalone OCCT checks rejected disconnected, edge-only, point-only, and coincident placements.

The full Xcode suite executed 520 tests in 95.674 seconds with three opt-in skips and zero failures. Both native test instances exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines.

## Rectangular Sweep

### Native walkthrough

**Sweep** recognized the 10 × 6 mm rectangle and selected the attached path and its first segment. **Connected Path** traced the two straight legs and quarter bend. The solid preview measured 3,504.956 mm³. **Hollow duct** with `duct_wall = 1 mm` measured 1,635.646 mm³, and **Look at Section** faced the rectangular inlet. A 3 mm wall closed the opening, marked the thickness field, retained the previous preview, and disabled Apply.

Restoring the wall expression enabled Apply. Changing `duct_width` to 12 mm and `duct_wall` to 1.5 mm rebuilt the same body at 2,628.717 mm³. A cold reopen restored the valid body, the 12 × 6 mm section, all three path segments, and the named wall expression in Edit Feature.

### Xcode and geometry checks

Hosted tests compare the solid and hollow material volumes, analytic bend rims, and open end-face areas with their expected values. A downstream sketch stays attached to the outlet cap when the path length, section width, and named wall change. Undo, Redo, native reopening, and STEP exchange reproduce the revised duct. A separate test checks a 30° rotated section through a cubic path against the path's analytic length. Standalone probes verify outward cap normals with the section frame reversed and identify a self-crossing path segment.

The final full Xcode suite executed 522 tests in 95.678 seconds with three opt-in skips and zero failures. Both native test instances exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines.

## Variable-radius fillet along an open tangent chain

### Native walkthrough

Choosing the middle arc of a 60 × 40 × 16 mm plate selected a three-edge chain. The Fillet inspector reported three tangent edges, and the Start and End markers appeared at the chain's outside corners. With `lip_start = 2 mm` and `lip_end = 5 mm`, Swap Ends reversed the labels and the preview measured 37,792.115 mm³. Entering −1 mm kept that preview visible and disabled Apply. Restoring the named radius enabled Apply.

Changing the upstream stock thickness to 18 mm and both radii to 3 mm and 4 mm rebuilt the fillet at 42,563.404 mm³. Undo and Redo restored the respective 16 mm and 18 mm versions. A cold reopen displayed the revised solid. Edit Feature restored the three-edge chain, both radius expressions, and the swapped orientation.

### Xcode and geometry checks

The new regression checks both arc and straight seeds, orientation when changing the seed, analytic areas at both ends and three intermediate sections, named parameter replay, Undo and Redo, native reopening, and rejection of closed rims. The full Xcode run executed 523 tests in 96.589 seconds with three opt-in skips and one failure from the earlier test setup, which passed a non-unit section normal. A rebuild with the corrected setup passed both fillet regressions in 1.776 seconds. Both native test instances exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines.

## Wall Thickness

### Native walkthrough

Command Search opened **Measure Wall Thickness**. On the same front face of the rectangular enclosure, a click opposite the cavity measured 2 mm and a click below the cavity measured 40 mm. The cylindrical exterior measured 3 mm. In Top view the rectangular and round cavity floors measured 4 mm and 5 mm. The viewport marked both ends of the 5 mm span. Moving Section from 20 mm to 25 mm clipped that guide and retained the inspector reading. The fixture manifest matched its original SHA-256 after quitting.

### Xcode and geometry checks

The hosted regression verifies inward spans from the outer and inner walls, the cavity floor, rejection of points at or outside trim boundaries, and exact radial thickness from a cylindrical mesh chord. It also checks a rotated and translated cylinder picked by mesh ordinal and two local readings on the same STEP-imported face without changing the part. Standalone OCCT checks covered a grazing ray, a periodic seam, and a reflected cylinder near the coordinate limit.

The full Xcode suite executed 524 tests in 95.823 seconds with three opt-in skips and no failures. Both variable-radius fillet regressions passed in the same run. The native test instance exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines.

## Revolve patterns

### Native walkthrough

Revolve Cut showed a profile and construction-axis guide for every position on the seal plate. A rectangular pattern with three columns and `groove_pitch = 18 mm` removed 376.991 mm³ and left one 18,823.009 mm³ body with three annular grooves. Entering a zero step marked the spacing field, kept the last valid preview, and disabled Apply. Restoring the named pitch re-enabled Apply.

Changing `groove_pitch` to 16 mm moved the two copied grooves without changing the volume. A cold reopen restored all three columns, the original axis, and the spacing expression in Edit Feature. A separate two-position, 180° circular preview removed 314.159 mm³. Cancel preserved the saved rectangular pattern and its 16 mm pitch.

### Xcode and geometry checks

Hosted tests verify exact volumes for rectangular and circular Join and Cut. They check rim directions for a signed circular sweep, distinct groove references through a named pitch edit, target identity, Undo and Redo, native reopen, and compatibility with older Revolve features. The full Xcode suite executed 526 tests in 95.559 seconds with three opt-in skips and no failures. All three native test instances exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines.

## Align Circular Edges

### Native walkthrough

Command Search opened **Align Circular Edges** on the Dowel and Bore fixture. The viewport picked circular rims on the moving dowel and fixed bore. The named menu then selected the 8 mm dowel rim, and the inspector identified the 10 mm bore rim. Both axis arrows were visible. With `axial_offset = 3 mm` and `rim_twist = 30°`, Same Direction previewed the dowel in the bore with its clocking mark visible. Opposed also previewed one 901.7 mm³ moving solid.

The saved Same Direction placement reopened with both bodies visible and the alignment Valid. Edit Feature restored the same two rim references and both named dimension inputs.

### Xcode and geometry checks

Hosted verification checks the exact transformed rim center and axis, the clocking mark, the moving body's volume and identity, the unchanged fixed body, and replay after moving the fixed body. It exercises both directions, signed parameter edits, Undo and Redo, save/reopen, and a missing fixed rim that blocks a dependent sketch. An initial assertion expected the downstream sketch normal to flip with the B-rep face. The corrected check verifies the exact attached plane and the actual face orientation separately. The final Xcode suite executed 527 tests in 96.327 seconds with three opt-in skips and no failures. Both native test instances exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines.

## Closed Sweep

### Native walkthrough

Connected Path traced the gasket spine and reported a six-segment closed loop. The 8 × 6 mm rectangular section produced a solid preview of 6,883.115 mm³. Hollow duct with `gasket_wall = 1.2 mm` measured 3,992.207 mm³. A 3 mm wall closed the opening, flagged the thickness, kept the last valid preview, and disabled Apply.

Restoring the named thickness enabled Apply. The YZ section at X = 17 mm showed two open cross-sections of the enclosed passage and a combined material area of 55.68 mm². Changing the named thickness to 1.5 mm rebuilt the same body at 4,732.141 mm³ and increased the Section area to 66 mm². Cold reopen restored the revised solid. Edit Feature retained the complete loop, Hollow duct, and its named thickness.

### Xcode and geometry checks

Hosted tests verify closed-route tracing in both directions, branch and closing-kink rejection, capless circular and rectangular solid and hollow geometry, analytic volumes and section areas, and stable wall references through upstream route and thickness edits, Undo, Redo, and native reopening. Standalone probes also cover closed cubic spline routes and a STEP round-trip of the hollow rectangular loop. Reimport retained one solid, its volume, and the 55.68 mm² section area.

The full Xcode suite executed 530 tests in 97.305 seconds with three opt-in skips and no failures. Both native test instances exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines.

## Sweep a single circle

### Native walkthrough

Replace Path Reference offered 0°, 90°, 180°, and 270° and moved the existing 8 × 6 mm section from 0° to 90°. Sweep recognized the whole circle as a closed loop. At a 20 mm path radius the solid preview measured 6,031.858 mm³. Hollow duct with `duct_wall = 1 mm` measured 3,015.929 mm³. The YZ cut at X = 0 showed two hollow cross-sections with a combined material area of 48 mm².

Changing `duct_radius` to 24 mm moved the section with the circle and rebuilt one 3,619.115 mm³ body. The document reopened with the revised volume, the 90° reference, the closed circle route, and the editable named wall thickness.

### Xcode and geometry checks

Hosted tests compare volumes and cut areas for solid and hollow circular and rectangular sections, verify the absence of end caps, and check stable wall references, downstream support, Undo, Redo, and native reopening after a named radius edit. They also check an arbitrary on-circle section and reject a section off the circle, inadequate bend clearance, and mixed routes. Standalone STEP round-trips preserved one solid, the volume, and the cut area for both a hollow torus and a hollow rectangular duct.

The full Xcode suite executed 532 tests in 97.676 seconds with three opt-in skips and no failures. Both native test instances exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines.

## Regular Polygon

### Native walkthrough

Command Search opened Regular Polygon in an XY sketch offset 8 mm to the top of a 60 × 40 × 8 mm plate. A flat-bottom hexagon used `hex_flats = 24 mm` and `hex_center_x = 30 mm`, with Y at 20 mm. The sketch reported Fully constrained and 0 DOF. A 3 mm reverse Cut removed 1,496.492 mm³ and left one 17,703.508 mm³ solid.

Changing the named size to 28 mm and center X to 32 mm enlarged and moved the pocket, leaving 17,163.108 mm³. Cold reopen showed the revised Cut as Valid. The sketch editor restored both formula links, the 8 mm plane offset, and zero remaining degrees of freedom.

### Xcode and geometry checks

Hosted tests cover both orientations, equal edges, exact centers and radii, and rejection of invalid placement before a draft changes. The pocket regression checks exact volume and stable face references through a named size and center edit, Undo, Redo, and reopening. Standalone Swift checks also solved both orientations at every supported side count.

The full Xcode suite executed 534 tests in 97.392 seconds with three opt-in skips and no failures. Both native test instances exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines.

## Sweep Join and Cut

### Native walkthrough

Searching for “groove” in Command Search found Sweep. The path-normal section preselected its closed circular route. A Ø4 mm section followed a 15 mm pitch radius on the top of a 60 × 60 × 10 mm plate. The viewport target picker selected Plate. Join preview added 592.176 mm³ and showed a raised rib. Switching the same preview to Cut removed 592.176 mm³ and showed a recessed groove. Apply left one Plate solid at 35,407.824 mm³.

Changing the named route radius from 15 mm to 18 mm moved the groove and rebuilt the plate to 35,289.388 mm³. Undo and Redo restored both volumes. A cold reopen showed the revised Sweep as Valid. Edit Feature restored Cut, Plate, the round section, and the closed route. A final reopen with the updated reference handling confirmed the same saved volume and feature state.

### Hosted Xcode checks

The analytic half-torus regression checks added and removed volume, retention of a valid preview after selecting a disjoint target or a target that completely encloses a Join, and exact resolution of the original bottom face after the operation. It covers a named radius edit, Undo and Redo, package replay, and restoration of the same created body when a Sweep returns to New Body. A codec test checks legacy New Body thickness and the targeted result encoding.

An independent OCCT check reopened the saved Cut and resolved all five untouched face keys on the original plate. The top face was split into two regions and its original key remained unresolved.

The full Xcode suite executed 536 tests in 98.071 seconds with three opt-in skips and no failures. All MacCad and Xcode test processes exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines after cleanup.

## Blueprint finishing callouts

### Native walkthrough

On a 60 × 40 × 8 mm plate, selecting the saved front chamfer showed an amber **Chamfer 2 mm × 30°** leader on the bevel. Edit Feature and Preview showed the same callout. Entering 300° marked the angle field, disabled Apply, and kept the 30° callout on the previous preview. A valid 40° edit rebuilt the plate to 19,099.308 mm³ and updated the callout.

Previewing Two Distances showed **Chamfer 2 × 2 mm** in cyan. Switching to Symmetric showed **Chamfer 2 mm**. A constant-radius Fillet on the right top edge showed **R 1 mm** in the uncommitted preview. Apply left one solid at 19,091.096 mm³. Hiding the body removed its callout. The body was shown again before saving.

After cold reopen, both features were Valid. The **Chamfer 2 mm × 40°** leader followed the same bevel despite the downstream fillet, and selecting Fillet restored its **R 1 mm** callout.

### Hosted Xcode checks

The regression verifies the labels, exact bevel planes and areas, and leader anchor picks across all three chamfer methods. It checks a back-facing bevel, divider clipping, and occlusion, then follows the callout through a rigid move and a subsequent cut.

The full Xcode suite executed 537 tests in 97.686 seconds with three opt-in skips and no failures. All MacCad and Xcode test processes exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines after cleanup.

## Revolve axis sources

### Native walkthrough

The Turning Section sketch contained a closed rectangle with no construction axis. A named 180° angle gave 2,764.602 mm³ about Sketch X and 3,518.584 mm³ about Sketch Y. The selected sketch axis appeared in amber. Choosing Reference Edge retained the previous result with Apply disabled until the viewport picker selected Body 1 · Edge 6 in the profile plane.

The edge-based half-turn preview showed 4,523.893 mm³. Apply kept the stock and created Body 2. Editing the angle to 90° rebuilt Body 2 to 2,261.947 mm³. Undo restored the half-turn and Redo restored the quarter-turn before saving. Cold reopen showed a Valid Revolve at the same volume. Edit Feature restored Reference Edge, Body 1 · Edge 6, and the `turn_angle` expression.

### Hosted Xcode checks

The model regression checks exact half-turn volumes and orientation about both sketch axes. A named edit to the stock moves the reference edge and rebuilds the same turned body through Undo, Redo, and package reopening. Lifting the edge off the sketch plane blocks the feature at Axis. Selecting Sketch Y repairs it with the same body identity and named angle. The codec regression checks all four axis sources and rejects records with conflicting selectors.

The full Xcode suite executed 539 tests in 98.789 seconds with three opt-in skips and no failures. All MacCad and Xcode test processes exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines after cleanup.

## Rounded Rectangle

### Native walkthrough

Command Search opened Rounded Rectangle in an XY sketch. A 21 mm radius on a 60 × 40 mm outline marked the radius field and left the draft empty. Adding the profile with named width, height, and 6 mm radius reported Fully constrained and 0 DOF. Sketch Undo removed the entire profile and Redo restored it in one step.

A 15 mm Extrude produced a 35,536.460 mm³ blank. Shell opened the end cap with named 2 mm walls and a 3 mm floor, leaving one 11,509.274 mm³ enclosure. Changing the named width from 60 to 66 mm and radius from 6 to 9 mm rebuilt the same body at 12,277.779 mm³.

Cold reopen restored the saved enclosure at that volume. A 10 mm radius preview produced 12,187.646 mm³. Entering 25 mm reported the failed sketch and kept the 10 mm preview visible with Apply unavailable. Cancel restored the 9 mm committed enclosure.

### Hosted Xcode checks

The regressions check exact line and arc geometry, quarter-turn tangency, and atomic placement rejection. The enclosure test verifies named dimension edits, analytic volume and floor area, unchanged body and face references, Undo and Redo, and native package replay. A collapsed corner radius in the named-parameter editor disables Apply and retains the last valid prepared enclosure.

Standalone solver checks covered minimum straight spans and edits across large coordinate ranges. An extreme direct resize to 0.0032 mm across showed about 0.000016 mm of accumulated bounds variation per axis. The fresh profile at that size solved within its expected bounds.

The full Xcode suite executed 541 tests in 98.956 seconds with three opt-in skips and no failures. All MacCad and Xcode test processes exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines after cleanup.

## Rounded rectangular Loft

### Native walkthrough

Loft showed the R8, R6, and R5 rounded rectangle stations at 0, +18, and +36 mm. The offset stations produced one 51,953.044 mm³ solid. Hollow Loft with the named 2 mm wall produced 9,863.044 mm³. Entering 5 mm marked the outlet and wall controls, disabled Apply, and kept the 2 mm preview visible.

Reversing the station order retained the 9,863.044 mm³ preview and displayed the signed offsets from the outlet. After Apply, changing the named outlet radius from 5 to 7 mm and wall thickness from 2 to 3 mm rebuilt the same body at 14,362.566 mm³. Undo and Redo restored the two volumes. The bottom view showed through the inlet and outlet. Cold reopen restored the valid body and its volume. Edit Feature restored the reversed order, R7 outlet, and named wall expression.

### Hosted Xcode checks

The regressions compare analytic volumes, exact quarter-arc lengths at each station, continuous walls through the middle station, and both end-face openings. They check the section-specific wall error and retained preview, stable references through order reversal and named edits, a downstream sketch on an end face, Undo and Redo, and saved replay. A second case checks eight stations and indexed rejection of an incompatible rectangular station or a malformed rounded corner.

Standalone OCCT checks covered rotated aligned profiles, antiparallel sketch normals, and reversed curve order and traversal. The eight-station solid retained all 58 face keys and 32 exact quarter-arc rims.

The full Xcode suite executed 543 tests in 99.907 seconds with three opt-in skips and no failures. All MacCad and Xcode test processes exited. Hosted scratch was empty, and recovery and system temporary inventories matched their baselines after cleanup.

## Rounded rectangular Sweep

### Native walkthrough

Sweep identified the section as **Rounded rectangle 6 × 10 mm · R2 mm** and selected its supporting Elbow Route. Connected Path swept the complete line–arc–line route for a solid preview of 3,304.377 mm³. Hollow duct accepted the named `duct_wall` expression at 1 mm and previewed 1,485.212 mm³. A 2 mm wall collapsed the inside corner. The inspector explained the required clearance, kept the 1,485.212 mm³ preview visible, and disabled Apply.

After applying the valid wall, editing `corner_radius` to 2.5 mm and `duct_wall` to 1.25 mm previewed and applied 1,736.484 mm³. Undo restored 1,485.212 mm³ and Redo restored 1,736.484 mm³. Cold reopen restored the valid Sweep and revised volume. Edit Feature retained R2.5, Elbow Route, Connected Path, Hollow duct, and the `duct_wall` formula.

### Hosted Xcode checks

The regressions check rotated and reordered profiles, malformed arcs, exact solid and hollow rim geometry, a downstream sketch attached to the end cap, durable edge and face references, named-parameter replay, invalid-wall handling, Undo and Redo, and native file replay. The closed-stadium regression verifies that the solid and hollow rounded sweeps close without end caps.

Standalone OCCT checks verified valid solid and hollow sweeps along reversed, oblique, circular, and cubic routes. The hollow elbow's diagonal section retained eight exact arcs and matched its analytic area. A dimension edit and authored curve reorder preserved the 50 face, 112 edge, and 64 vertex keys.

The full Xcode suite executed 545 tests in 100.697 seconds with three opt-in skips and no failures. All MacCad and Xcode test processes exited. Hosted scratch was empty, and the recovery and both system temporary inventories matched their baselines after cleanup.

## Center-anchored Sweep sections

### Native walkthrough

With a sketch normal to the start of Elbow Route, **Dimensioned Rectangle** and **Rounded Rectangle** each opened from Command Search with Center selected and X and Y at zero. The 6 × 10 mm sharp profile and the R2 rounded profile were each fully constrained at zero degrees of freedom.

A Hollow duct using the centered rounded section and the named 1 mm wall started at 1,485.212 mm³. Changing only `duct_width` from 6 to 8 mm rebuilt the Sweep at 1,718.876 mm³. Changing only `duct_height` from 10 to 12 mm rebuilt it at 1,952.539 mm³. The feature stayed valid on the original route. Undo restored the width-only geometry, and Redo restored the taller duct.

The final build showed Midpoint X and Y at zero, the two named overall dimensions, and the named corner radius in Driving dimensions. Cold reopen restored the valid 1,952.539 mm³ duct. Edit Feature showed the 8 × 12 mm R2 section, Elbow Route, Connected Path, and the `duct_wall` expression.

### Hosted Xcode checks

The regressions check both placement modes, independent size and center edits, resizing sharp edges down to the 0.001 mm limit and back, and Sweep replay with exact volumes and surviving cap references. They exercise Undo and Redo and reopening the saved native package.

Standalone checks exercised 400 minimum-size transitions, 40 rounded profiles with combined dimension and anchor edits, and copy and paste and Mirror Sketch with a fixed midpoint. Trim, Extend, Fillet, and Chamfer each requested release of a whole-line midpoint when the span changed and kept the fixed opposite endpoint.

The final full Xcode run executed 548 tests in 102.375 seconds with three opt-in skips and no failures. All MacCad and test processes exited. Hosted scratch was empty, and the recovery and temporary directory inventories matched their baselines after cleanup.

## Custom circular path position

### Native walkthrough

Sketch Normal to Path preselected the single circle in Circular Route. The Position control offered the four quarter-turn presets and Custom. Entering 721° left Look at Section Plane available, showed the allowed range, and disabled Open Sketch. Entering `clocking` resolved to 37° and opened a tangent sketch. A centered Ø6 mm section was fully constrained. Sweep recognized the complete circle as a closed loop. With a named 1 mm wall it previewed and applied one 2,467.401 mm³ solid.

Edit Path Position restored the named field. Selecting the 270° preset kept both the section and Sweep valid. Undo restored the 37° expression. Replacing it with `-clocking` opened the same section at −37°. Changing the named angle to 61° updated the section to −61° and kept the Sweep volume. Moving the circle center in X from 4 to 7 mm and increasing its radius from 25 to 28 mm rebuilt the tube at 2,763.489 mm³. Undo and Redo restored the two volumes.

Cold reopen restored the 2,763.489 mm³ Sweep and the `-clocking` formula. Edit Feature reopened the fully constrained sketch at −61° with its named 3 mm radius.

### Hosted Xcode checks

The regressions check exact tangent frames on an oblique circle, signed angles and full turns, and the wire format for both preset and custom stations. A hollow rectangular Sweep follows independent changes to the named angle, route center, and radius while retaining body, face, and edge references and a downstream face sketch. The checks exercise Undo, Redo, native reopening, and a blocked section when its source keeps the same ID but changes from a circle to a line.

Standalone OCCT checks also rebuilt a hollow rounded rectangular Sweep at four positions on a tilted circle and compared B-rep volume with the analytic value. An out-of-range parameter edit left the committed solid intact.

The full Xcode suite executed 551 tests in 101.218 seconds with three opt-in skips and no failures. All MacCad and Xcode test processes exited. Hosted scratch was empty, and the recovery and temporary inventories matched their baselines after cleanup.

## Round-to-rounded Loft

### Native walkthrough

Loft joined a Ø24 mm inlet, a 36 × 26 mm rounded rectangle with R4 corners, and a Ø20 mm outlet on planes at 0, 18, and 42 mm. The solid preview measured 27,041.415 mm³. Turning on Hollow Loft and binding the 2 mm `duct_wall` produced an open transition measuring 7,256.920 mm³. Entering 4 mm displayed the wall error, disabled Apply, and retained the last valid hollow preview.

Reversing the section order kept the volume at 7,256.920 mm³ and placed the middle and inlet planes at −24 and −42 mm from Section 1. After applying, increasing the named corner radius to 6 mm and the wall to 3 mm increased the volume to 10,273.221 mm³. Undo and Redo restored both volumes. A native XY cut at 9 mm reported 255.371670 mm² of material, matching the analytic inset area.

Cold reopen restored the valid 10,273.221 mm³ body. Edit Feature showed the reversed order, R6 corner, and linked `duct_wall`. The inspector showed each profile’s dimensions and signed plane offset in separate columns.

### Hosted Xcode checks

The regressions check adjoining circular and rounded stations, triangular side walls, exact circular quarters, intermediate cut areas, indexed wall collapse, stable body and subshape references through reversal and named edits, a downstream end-face sketch, Undo and Redo, native package replay, and STEP round-trip.

Standalone OCCT checks covered five mixed stations on offset centers, including a 90° swap of one sketch’s local axes. Solid and hollow volumes and section areas matched the analytic values. Minimum wall, opening, side, and plane-spacing cases succeeded, and reversed or resized sections retained their topology keys.

The full Xcode suite executed 552 tests in 106.357 seconds with three opt-in skips and no failures. All MacCad and Xcode test processes exited. Hosted scratch was empty, and the recovery and temporary directory inventories matched their baselines after cleanup.

## Blueprint hole pattern callouts

### Native walkthrough

In Blueprint Top view, the selected bolt circle displayed five Ø4.5 mm through cuts, a Ø9 mm countersink at 90°, PCD Ø56 mm, a +60° step, and six planned positions with one omitted. The leader ended at a visible countersink rim.

Previewing an entrance diameter of 4 mm disabled Apply and kept the previous preview. The callout still showed the displayed Ø9 mm countersink and five cuts. Restoring the omitted position in the checklist previewed six cuts at the same pitch and removed the exclusion line. Cancel left the original test configuration intact.

After reopening, the 77 percent shaded split left a 167-point Blueprint pane. Fitting the flange in that pane wrapped the shaft depth and countersink angle onto clean lines. The pitch, step, and exclusion note remained legible and the entrance rim stayed visible.

### Hosted Xcode checks

The regressions check intersecting diagnostic categories, dormant omissions, inch formatting, clockwise partial spacing, signed grid steps, drill-point and counterbore details, and the To Face depth label. The placement check covers pane corners, a narrow pane, leader contact on the box edge, and wrapping between dimensional groups.

The full Xcode suite executed 555 tests in 104.825 seconds with three opt-in skips and no failures. All MacCad and Xcode test processes exited. Hosted scratch was empty, and the recovery and temporary inventories matched their baselines after cleanup.

## Blueprint hole callouts after machining

### Native walkthrough

Selecting Bolt Holes in the Finished Flange model displayed two Ø4 mm × 6 mm blind holes, Ø8 mm counterbores 1.5 mm deep, and a +50 mm grid step. The leader reached a visible counterbore rim with Remote Pocket active.

Enabling Underside Breakthrough opened a blind floor and left both entry rims visible in Top view. Selecting Bolt Holes no longer displayed the blind-depth callout. Undo restored the suppressed breakthrough and the original callout. The test edits were discarded on quit.

### Hosted Xcode checks

One regression follows the original hole through a remote chamfer, a rigid move, and an independent pocket. It compares the visible rim before and after a cut opens the blind floor and checks that the cavity proof fails for the changed bore. It also checks that a later material addition ends the verified path.

A second regression deepens a pre-existing counterbore at a copied pattern position. The callout survives a remote pocket. An internal groove then changes only the inherited seat wall, and the callout is suppressed even though both entrance rims remain intact.

The full Xcode suite executed 557 tests in 105.661 seconds with 554 passes, three opt-in skips, and zero failures. The native check used the same build. MacCad and the Xcode test processes exited, hosted scratch was empty, and the disposable fixture, result bundle, and inspected empty temporary folders were removed. No new recovery or system temporary entries remained.

## Blueprint diameter

### Native walkthrough

In Bolt Circle Demo, clicking the outside cylindrical wall in Front view and the outer rim in Top view displayed Ø64 mm with the leader on the selected geometry. Opening Measure hid the callout. Undo stayed disabled on the clean document.

In Circular Semicircle Cut, selecting the curved edge displayed Ø8 mm. Selecting the straight span or moving the divider past the arc hid the callout. After switching the document to centimeters and selecting the arc again, the label read Ø0.8 cm. Opening Section hid it. Both disposable package manifests matched their starting SHA-256 digests after quitting, including after discarding the temporary unit change.

### Hosted Xcode checks

The STEP regression checks a Ø10 mm bore rim and cylindrical wall, a Ø6 mm semicircular notch, and the wall of that notch. The leader resolves to the selected subshape in the Blueprint pane. An occluding plate, a narrow pane, and an absent body suppress the rim leader. Straight edges, planar faces, and obsolete body versions yield no diameter callout.

The full Xcode suite executed 557 tests in 105.448 seconds with 554 passes, three opt-in skips, and zero failures. All test instances exited. Hosted scratch was empty, and the recovery and both system and user temporary inventories matched their baselines.

## Pinned Blueprint callouts

### Native walkthrough

In Bolt Circle Demo, pinning the outside diameter and countersunk hole pattern kept Ø64 mm and the six-hole Ø4 mm callout visible after clearing the selection. Both labels paused during Section and returned when it closed. Pinning produced no Undo entry.

Editing the circular pattern from six to five instances updated the pinned callout and its angular step from +60° to +72°. The Ø64 mm label stayed on the outside rim after Apply. Undo restored the six-hole callout. The narrow pane kept both visible labels clear of each other. Removing the rim pin left the hole label visible, and clearing the pins removed it. The disposable package manifest matched its original SHA-256 after discarding the edit and quitting.

### Hosted Xcode checks

The layout regression places competing labels around their exact anchors and verifies that boxes, markers, controls, and accepted leaders remain visible. It checks alternate placements in a narrow pane and omission when there is no clear placement. The reference regression resolves a pinned rim after retessellation and a rigid move. A mesh-only pin expires when the mesh is replaced, even if the numeric ordinal recurs.

The full Xcode suite executed 559 tests in 105.718 seconds with 556 passes, three opt-in skips, and zero failures. All test processes and app instances exited. Hosted scratch was empty, the temporary inventories matched their baselines, and the test recovery directory contained only its zero-byte lock, which was removed.

## Tapered rectangular Shell

### Native walkthrough

Draft Faces tapered all four walls of a 60 × 40 × 20 mm blank by 10°. The blank measured 41,278.560 mm³. Shell offered both parallel end caps and showed a 20 mm stock depth. With 2 mm walls and a 3 mm floor, the larger opening left 11,581.229 mm³ and the smaller opening left 13,106.810 mm³. Both previews kept the original outside bounds and showed a 17 mm cavity depth.

A 20 mm floor marked Floor Thickness, disabled Apply, and kept the previous volume, cavity depth, and visible geometry. Look at Opening faced the selected cap. Applying the smaller opening, then changing the original draft angle to 6°, rebuilt the same enclosure at 13,337.678 mm³. Undo and Redo restored both volumes. A cold reopen restored the valid Draft Faces and Shell features, the final volume, and the 2 mm wall and 3 mm floor settings.

### Hosted Xcode and OCCT checks

The Draft regression checks both openings, exact volume, normal thickness on a sloped wall, readouts, and invalid-preview retention. The eccentric Loft regression independently offsets four unequal slopes and verifies the floor and wall references, a floor-supported sketch and through hole, named upstream changes, Undo, Redo, and native reopening. A standalone OCCT probe also verified both openings after a three-axis rigid move and a STEP round-trip through the persistent import path.

The full Xcode suite executed 561 tests in 107.515 seconds with 558 passes, three opt-in skips, and zero failures. All app and test processes exited. Hosted scratch was empty. The disposable package and result bundle, one empty recovery lock directory, and four empty Xcode temporary directories were removed.

## Conical Shell and wall inspection

### Native walkthrough

Draft Faces tapered a Ø40 × 20 mm blank by 12°, leaving 20,169.114 mm³. With a 2.5 mm wall and 4 mm floor, Shell previewed 7,661.664 mm³ through the wide opening and 8,971.005 mm³ through the narrow opening. Both kept the outside bounds and showed a 16 mm cavity depth. A 20 mm wall disabled Apply and kept the last valid cavity on screen.

Measure Wall Thickness read 2.5 mm on the sloped exterior in Front view and 4 mm at the cavity floor in Top view. Editing the taper to 8° rebuilt the shell at 9,214.141 mm³. Undo and Redo restored the respective volumes. A cold reopen retained the valid Draft Faces and Shell features, the opening, the 2.5 mm wall, and the 4 mm floor.

### Hosted Xcode and OCCT checks

The drafted-round regression checks exact volumes and both conical wall normals, with picks offset from the true surface to simulate viewport tessellation. The moved coaxial Loft regression verifies the floor and a downstream drain through named changes, Undo, Redo, and native reopening, then shells the STEP-imported stock. Standalone OCCT probes also checked both openings after rigid placement and STEP import, and verified the exact wall spans from seam and off-surface picks.

The full Xcode suite executed 563 tests in 108.194 seconds with 560 passes, three opt-in skips, and zero failures. All native and hosted test processes exited. Hosted scratch was empty. The disposable fixture and result bundle, one empty recovery lock directory, and four empty temporary directories were removed.

## Rounded tapered Shell

### Native walkthrough

The visible Select All Walls button in Draft Faces selected the four straight sides and four curved corners of a 60 × 40 × 20 mm blank with R8 corners. An 8° taper produced 41,831.129 mm³. With a 2 mm wall and 3 mm floor, Shell left 11,565.872 mm³ from the wide opening and 12,746.697 mm³ from the narrow opening. Both previews showed 17 mm of cavity depth and the original outside bounds.

A 5.5 mm wall consumed the inner corner radius. The inspector marked the wall field, disabled Apply, and kept the 12,746.697 mm³ preview and its cavity depth. Measure Wall Thickness read 2 mm perpendicular to a highlighted tapered corner in Front view and 3 mm on the cavity floor in Top view.

Changing the draft to 5° rebuilt the applied narrow-opening Shell at 12,888.267 mm³. Undo and Redo restored both volumes. A cold reopen showed both features valid and retained the opening and the independent 2 mm and 3 mm settings.

### Hosted Xcode and OCCT checks

The hosted regression verifies both cap orientations, analytic corner radii and volumes, inner and outer corner normals from off-surface picks, and a floor-supported drain through named radius and taper edits, Undo, Redo, and native reopening. Standalone OCCT probes also verified unequal corner radii, both openings on a fixed-axis rounded Loft after a rigid move and STEP round-trip, and exact wall thickness on all four corners.

The full Xcode suite executed 564 tests in 109.001 seconds with 561 passes, three opt-in skips, and zero failures. All native and hosted test processes exited. Hosted scratch was empty. The disposable fixture and result bundle, empty recovery lock and temporary folders, and the diagnostic from the disposable fixture generator were removed.

## Distance stations on open paths

### Native walkthrough

In Sketch Normal to Path, From Start offered a 30 mm midpoint on the first 60 mm line of a three-segment elbow. Entering 61 mm kept the guide visible, marked the distance field, and disabled Open Sketch. Entering the named length `station` opened the section sketch at 20 mm. Positioned Circle created a fully constrained Ø8 mm section at the sketch origin.

Sweep showed a 20 mm start and three segments in Connected Path. Preview and Apply produced one valid body of 5,097.72 mm³. Editing the position to `station + 10 mm` retained the section and rebuilt Sweep at 4,595.066 mm³. Undo and Redo restored both volumes. After saving and quitting, a fresh launch showed all three features valid and retained the 30 mm expression and rebuilt volume.

### Hosted Xcode and cleanup checks

The four new tests verify physical distance and tangent on lines, clockwise arcs, and cubic splines from both endpoints. They also verify the manifest encoding, reverse Sweep traversal, named edits, stable body and cap references, Undo, Redo, save and reopen, and repair after shortening a source segment.

The full Xcode suite executed 568 tests in 108.500 seconds with 565 passes, three opt-in skips, and zero failures. All MacCad and hosted test processes exited. Hosted scratch was empty. The model, result bundles, three temporary folders, and one empty recovery lock were removed. No new test entries remained in the user or system temporary directories.

## Closed loops from interior Sweep stations

### Native walkthrough

On a 50 × 32 mm route with four R10 corners, Sketch Normal to Path placed a Ø8 mm section at a named distance of 8 mm from the end of the first corner arc. With a 1 mm wall, Single Segment previewed 169.507 mm³. Connected Path showed a closed loop of all eight authored segments and previewed 3,229.001 mm³. After Apply, Section at Y = 0 mm showed two clear bores and reported 43.982297 mm² of material.

Changing the station expression to `bearing_station + 2 mm` moved the section to 10 mm from the end. Sweep retained the same closed-loop volume. A fresh launch showed all three features valid and preserved the expression, the closed route, and the single solid.

### Hosted Xcode and cleanup checks

The regressions verify reverse traversal, exact volumes and cap placement, stable wall and edge references for a closed rectangular duct, named edits, Undo and Redo, and native package reopening. They verify that replay blocks a saved loop when its closing join opens, rejects an off-center section with a station-specific error, and retains the previous geometry for legacy trimmed routes.

The final full Xcode suite executed 570 tests in 109.555 seconds with 567 passes, three opt-in skips, and zero failures. The native and hosted test processes exited. Hosted scratch was empty. The model, result bundles, empty temporary folders, and one empty recovery lock were removed. User and system temporary directories had no new test entries after cleanup.

## Curved sketch redraw during orthographic orbit

In native MacCad, a Ø64 mm outer circle and a Ø18 mm inner circle remained smooth after Look at Section Plane tilted the camera 6.2° from Front. The same profile remained selectable in the Solid viewport. Perspective shading and orthographic Blueprint drew the circles together in the comparison view.

The hosted Metal viewport test drives a 6.2° AppKit drag from Front. Three analytic points remain within 0.5 points of the displayed path, with no new sketch buffer upload. Switching to Perspective refreshes the path. Panning a culled curve into view refreshes it even when the orthographic scale stays fixed.

The full Xcode suite executed 571 tests in 108.754 seconds with 568 passes, three opt-in skips, and zero failures. The native windows and hosted test processes closed. The disposable model and result bundle were removed, and hosted scratch was empty.

## Associative shop drawing

### Native drawing and rendered PDF

The flange drawing showed Top, Front, Right, and a hatched Section A–A, with a numbered leader on the bolt circle and cut-line arrows in Front. A saved 60% section fell at Z = 8.4 mm on the 14 mm stock. The first PDF showed six Ø4 mm through holes, Ø8 mm × 90° countersinks, and a Ø44 mm pitch circle.

With the drawing open, named edits changed the bore to 5 mm and the stock to 18 mm. The updated sheet showed six Ø5 mm holes and the new 18 mm overall height. The section moved to Z = 10.8 mm and retained the six open bores in the hatched view. Both exported PDFs rendered as single A3 landscape pages. The visible lines, leader, cut arrows, hatch, labels, and margins were inspected.

After Save and a fresh launch, the drawing reopened at 60% on the same body and showed the edited geometry. Suppressing the flange’s extrusion displayed the retained layout as unavailable and disabled Export PDF. Undo restored the flange and the Hole feature.

### Hosted Xcode checks and cleanup

The hosted tests confirm the single-page PDF and regenerated text, stale callout rejection, retained layout identity, Undo, Redo, and native package reopening. The full Xcode suite executed 574 tests in 111.245 seconds, with 571 passes, three opt-in skips, and zero failures. All native and hosted test processes exited. The disposable model, PDFs, page renders, and test results were removed, and managed scratch was empty.

## Shop drawing section planes and dimension lines

In MacCad, the 64 × 64 × 14 mm flange displayed its overall dimensions on Top and Right at 1:1. With one bolt position omitted, the XZ plane at 52% cut the asymmetric part at Y = 1.28 mm. Reverse View mirrored the countersunk bore in Section A-A and flipped the arrows in Right while leaving the cut at the same coordinate. The YZ control also resolved its position along X. Both forward and reversed exports rendered as single A3 sheets with legible extension lines, dimensions, callouts, and hatching. A fresh launch restored the saved XZ plane, 52% position, and reverse direction.

The hosted drawing test verifies translated sections normal to X and Y, exact section coordinates and material area, mirrored projection, and dimension labels in the PDF. Package tests verify legacy XY defaults and side-section settings through Undo, Redo, and reopening. The full Xcode suite executed 575 tests in 111.949 seconds with 572 passes, three opt-in skips, and zero failures. All test processes exited and the disposable fixture, exports, renders, and result bundles were removed. Managed scratch was empty.

## Associative hole-center dimensions

On the 64 mm bolt circle flange, the Top view located instance 1 at 54 mm from the left bound and measured 44 mm between instances 1 and 4. Applying a named bolt radius change from 22 to 24 mm updated the two values to 56 and 48 mm and changed the callout to Ø48 mm PCD. Omitting instance 4 left the first dimension resolved and blocked PDF export for the second. Repairing the second dimension to use instance 3 measured 41.569219 mm and enabled export.

The three exported PDFs each rendered as a single A3 landscape sheet. The P1 and P2 center marks, dimension rows, and remaining hole callout stayed legible. In the repaired export, P2 moved to instance 3 and the callout reported five retained holes with one omitted position.

After Save and a fresh launch, the drawing restored the 56 mm location and 41.569219 mm spacing for instances 1 and 3. Omitting instance 3 after another export cleared the prior export confirmation and disabled export for the new drawing. The final hosted Xcode suite executed 577 tests in 113.520 seconds with 574 passes, three opt-in skips, and zero failures. All native and hosted test processes exited. The disposable model, PDFs, renders, and Xcode results were removed, managed scratch was empty, and MacCad recovery returned to its starting state.

## Covered hole openings in shop drawings

In MacCad, the bolt circle drawing showed a 54 mm location for instance 1 and a 22 mm spacing between instances 2 and 3. Enabling the joined roof above instance 1 kept all six countersunk bores in the callout and the 22 mm spacing resolved. The 54 mm location became unavailable and PDF export was disabled. Undo restored the location and export. Redo hid the rim again. Repairing the location to instance 4 gave 10 mm and restored export while the roof remained in place.

Both exported PDFs rendered as single A3 landscape sheets. In the repaired drawing the leader attached to an exposed countersink rim, the center marks stayed on the referenced holes, and the XZ section showed the covered bore and the air gap above it. Hosted cases also confirmed that a partly visible rim stays eligible, a matching foreground circle does not substitute for a covered rim, and pins or flush caps that obstruct a cavity invalidate its callout.

The full Xcode suite executed 578 tests in 111.024 seconds with 575 passes, three opt-in skips, and zero failures. All native and hosted test processes exited. The disposable model, PDFs, renders, Xcode results, and test recovery marker were removed, and managed scratch was empty.

## Face-terminated bores and coordinated PDF export

The native drawing of a reinforced plate showed two Ø4 mm counterbored holes terminating on a sloped face. Its saved seed location was 15 mm from the left edge. Suppressing the underside rib changed the cut profile in Section A–A while retaining both callouts and the location. The hosted case also moved the end plane from Z 7.8 mm to Z 8.3 mm at the seed and verified Undo, Redo, and native package replay.

The native save panel canceled a replacement with the existing PDF's SHA-256 unchanged. Confirming Replace installed the revised drawing and showed its destination in the window. Both PDFs rendered as single A3 landscape sheets and the revised sheet showed the new model revision. Hosted coverage also preserved the existing bytes on an in-progress cancellation, a drawing change, a window close, and an external write during staging. Cancellation after installation retained the new PDF.

The geometry and PDF agents each passed two focused tests in separate temporary DerivedData directories. Their Xcode commands ran from 13:21:07 to 13:22:22 UTC and from 13:21:13 to 13:22:26 UTC, overlapping for 69 seconds. The test cases themselves ran a few seconds apart. Neither build reported a database lock. The integrated Xcode suite used the shared development build and executed 580 tests in 111.523 seconds with 577 passes, three opt-in skips, and zero failures. All test processes exited. Both isolated builds, the fixture, PDF and page renders, results, and the test recovery marker were removed. Managed scratch was empty.

## Minimum edge distance and exact drawing sections

In the native bolt-circle model, **Measure Edge Distance** found a 36 mm gap between the two opposite Ø8 mm countersink rims. The viewport span terminated at the nearest point on each rim. The inspector showed ΔX of 36 mm and zero ΔY and ΔZ. Hosted geometry cases verified finite endpoints and interior crossings, STEP-imported arcs, full circular rims, and distinct coincident occurrences sharing one geometry handle. The inspector case kept compatible preselection and left document history intact.

The same model accepted **World Coordinate** at Z = 7.125 mm. Entering Z = 22 mm on the 14 mm flange kept the last drawing visible, showed the valid range, and disabled export. Editing the named stock height from 14 to 18 mm preserved the exact cut. The single-page A3 PDF showed Z = 7.125 mm and the new 18 mm stock height. Saving and relaunching MacCad restored the coordinate mode and exact cut. Hosted checks verified negative coordinates near a stock boundary, a resized body in inch display units, and a saved plane moved outside its body.

The two isolated warmed test runs overlapped from 13:43:17 to 13:43:55 UTC and passed five focused tests. The shared Xcode suite executed 583 tests in 112.948 seconds with 580 passes, three opt-in skips, and zero failures. The native and hosted instances exited. Both isolated builds and all disposable artifacts were removed, managed scratch was empty, and recovery returned to baseline.

## Split Body keep-side choices and drawing center marks

The native Split Body command defaulted to **Keep Both**. Splitting a 60 × 40 × 8 mm blank at X = 25 mm previewed 8,000 mm³ and 11,200 mm³. Editing to **Keep Positive** left the independent body at 11,200 mm³. Editing to **Keep Negative** restored the named source body at 8,000 mm³. Undo and Redo moved between those results. The saved part retained both body identities. Hosted tests also verified that dependencies on a discarded side became repairable, resumed when restored, and stayed tied to their own side after a named offset edit and package reopen.

The native **Center Marks** toggle added crosses to the visible bolt-circle rims. Instance 1 showed one numbered cross with its 54 mm dimension. Omitting instance 4 removed that rim and its cross while keeping the dimension. Both A3 PDFs were inspected. The saved layout retained the toggle and dimension, and hosted tests verified per-body persistence and omission of marks for unverified or fully covered rims.

The two isolated Xcode warm-ups overlapped for 60 seconds. Both warmed runs passed four selected tests. The integrated Xcode suite executed 587 tests in 118.518 seconds with 584 passes, three opt-in skips, and zero failures. All native and hosted instances exited. Both isolated builds and the disposable fixtures, PDFs, renders, and test results were removed. Managed scratch was empty.

## Edge-to-face clearance and drawing print scale

In the native bolt-circle model, **Measure Edge to Face** reported 14 mm from the top outer rim to the bottom face. The viewport showed the nearest-point witness, and the inspector reported ΔZ = −14 mm with zero ΔX and ΔY. Hosted checks covered finite trims, interior contact, imported arc and cylinder geometry, and preserving compatible preselection and signed pick order.

The same flange exceeded the A3 layout at **2:1**. MacCad showed a **1:1** fit preview and disabled PDF export. At **1:2**, export produced one landscape A3 page with all four views, section hatching, and the six-hole countersink callout. The 64 mm rim measured approximately 32 mm on the rendered page, while its dimensional annotation kept the model value of 64 mm. Saving, closing, and reopening the part restored **1:2**. Hosted PDF scans verified 60 mm and 30 mm vector spans at **1:1** and **1:2** respectively.

The isolated Xcode warm-ups overlapped for 62 seconds, and the warmed focused commands overlapped for three seconds and passed all five selected tests. The shared Xcode suite executed 592 tests in 111.565 seconds with 589 passes, three opt-in skips, and zero failures. All native and hosted instances exited. Both isolated builds and all disposable verification artifacts were removed, managed scratch was empty, and recovery matched its baseline.

## Vertex-to-face clearance and drawing bolt circles

In the native Top view, **Measure Vertex to Face** measured 3.605551 mm from the probe corner to the edge of the stock’s top face. The inspector showed ΔX = −2 mm and ΔZ = −3 mm. Starting from the selected face preserved it and reversed both signs. Undo stayed disabled. Hosted geometry checks verified a point over an opening, contact in the face interior, and the exact side and end rim of a STEP-imported cylinder.

The native **Bolt Circles** checkbox added a dashed centerline through the six visible openings on Top. Other views and the section had no guide. The exported A3 PDF showed Ø44 mm in the hole callout. Editing the Hole seed from X = 22 to X = 25 mm updated the circle and the callout to Ø50 mm. Both one-page PDFs were rendered and inspected. The saved part retained the enabled checkbox. Hosted tests measured 20 mm and 30 mm vector spans after a parameter edit and verified omission when only one opening remained.

The isolated Xcode warm-ups overlapped for 40 seconds. The warmed focused commands overlapped for three seconds and passed all five selected tests without build database locks. The shared suite executed 596 tests in 109.945 seconds with 593 passes, three opt-in skips, and zero failures. All test instances exited, the disposable artifacts were removed, and managed scratch was empty.

## Sketch rotation and A4 shop drawings

In the native Sketch workspace, **Rotate Sketch Curves** snapped the pivot to the 60 mm, 0 mm corner of a fully constrained plate. The 90° preview showed both positions at zero degrees of freedom. Entering 45° identified the horizontal constraint and kept the previous preview visible with Apply unavailable. Applying 90° and finishing the sketch rebuilt the same solid from 60 × 40 × 8 mm to 40 × 60 × 8 mm while preserving its 19,200 mm³ volume. Undo and Redo restored the two orientations. The saved package retained the original body identity. Hosted checks verified analytic arcs and splines, linked sketch geometry, package reopening, and named coordinates that move along the rotated axes after a parameter edit.

The bolt-circle drawing accepted **1:1** on A3. Selecting **A4** kept the requested ratio visible, showed a **1:2** fit preview, and disabled export. Selecting **1:2** allowed export and saved the A4 layout. The rendered one-page 297 × 210 mm PDF showed all views, section hatching, the bolt circle, and its countersink callout. Reopening the drawing restored A4, 1:2, and Bolt Circles. Hosted tests measured 44 mm and 22 mm vector spans on A4 at 1:1 and 1:2, respectively.

The two isolated cold builds overlapped for 95 seconds. The warmed focused runs overlapped for 19 seconds and passed all nine selected checks. The shared Xcode suite executed 602 tests in 112.577 seconds with 599 passes, three opt-in skips, and zero failures. All test instances exited, the disposable artifacts were removed, and managed scratch was empty.

## Bulk assembly visibility and vertex-to-edge clearance

In the native STEP assembly, filtering for **Carrier B** and choosing **Hide Matching Group Bodies** from **Stock Run** hid one of three bodies. Clearing the filter showed **2 of 3 bodies visible**. Hiding the whole group emptied the viewport, and one Undo restored the mixed state. **View → Show All Bodies** restored all three. With Carrier B hidden again, STEP’s **All Visible** scope counted two bodies. Saving and reopening the part preserved that visibility. Hosted tests verified two separate imports, retained solid and mesh identities, no-op actions, and separation from temporary isolation.

In the native clearance fixture, **Measure Vertex to Edge** measured 4.123106 mm from the probe corner to the endpoint of the stock edge. The inspector reported ΔX = −2 mm, ΔY = −2 mm, and ΔZ = −3 mm. Reversing the picks reversed all three signs. Undo stayed disabled. Hosted tests covered finite endpoints and interior points on straight edges, a STEP-imported circular arc, and zero-distance contact.

The isolated builds overlapped for 80 seconds. The warmed focused commands overlapped for two seconds and passed seven tests without build database locks. The shared suite executed 605 tests in 118.721 seconds with 602 passes, three opt-in skips, and zero failures. All test instances exited. The disposable builds, fixtures, and empty recovery lock were removed, and managed scratch was empty.

## Solid rotation pivots and drawing title blocks

In native **Move / Rotate**, a 90° Z rotation about **Body Centroid** showed the pivot at the plate’s center and previewed a 40 × 60 × 8 mm solid at 19,200 mm³. Switching to **World Point** and entering X = 20 mm, Y = 5 mm, and Z = 0 mm moved the same solid around the new pivot. Undo and Redo restored the original and rotated orientations. The saved package retained the custom coordinates. Hosted checks verified named coordinate replay, X–Y–Z rotation order, centroid changes after an upstream stock edit, retained hole callouts and cap references, and exact quarter turns at the modeling envelope.

In the native flange drawing, Cancel discarded the draft part number. Applying Part Number **MC-044**, Drawing Revision **B**, and Material **6061-T6 Aluminum** placed them in the single-page A4 PDF. The rendered page showed all three entries, the separate model revision, and the existing countersink callout. Saving and reopening restored the title block. Hosted checks verified per-body persistence and full text on A3 and A4.

The final warmed focused Xcode runs overlapped for 32 seconds and passed all seven selected checks. The shared suite executed 611 tests in 111.232 seconds with 608 passes, three opt-in skips, and zero failures. All test instances exited. The isolated builds, test documents, and exported artifacts were removed. Managed scratch was empty, and recovery matched its pre-test baseline.

## Loft Join and Cut and shop drawing hidden edges

In the native app, **Loft → Join** previewed a tapered boss between 12 mm and 6 mm square sections. It added 743.333 mm³ to the 60 × 40 × 8 mm plate and produced a single 18 mm tall body. Editing the same Loft to **Cut** removed 264.667 mm³ and left a tapered pocket in the original 8 mm plate. The saved feature kept the target body ID. Hosted checks covered named dimensions, cap replay, Undo and Redo, save and reopen, and a detached loft that kept the last valid preview. An unaffected blind hole retained its verified callout through both modes.

In the native flange drawing, **Hidden Edges** started off. Turning it on added dashed bore walls and floors in Front and Right. The exported single-page A3 PDF was rendered and inspected at 125 dpi. It showed the dashed lines behind the visible outlines, the hatched section, and the 8 mm depth and Ø8 mm countersink callout at 1:1. Saving and reopening the flange restored the setting. Hosted checks verified the blind-floor geometry, dashed PDF vectors, and fixed A4 print scale.

The isolated cold builds overlapped for 82 seconds. The warmed focused runs overlapped for five seconds and passed all eight selected checks. The shared Xcode suite executed 617 tests in 115.068 seconds with 614 passes, three opt-in skips, and zero failures. Its command took 191 seconds including the build. All test instances exited. The disposable builds, documents, PDF, and abandoned Interface Builder pipes were removed. Managed scratch was empty and recovery entries matched the baseline.

## Planar face-edge selection and visual drawing dimensions

In native Chamfer, choosing **Add Face Edges → Outer Perimeter** and clicking the top face of a 60 × 40 × 8 mm plate selected four edges. The 1 mm preview left the bore rim intact and showed 18,473.015 mm³. Choosing **All Boundary Loops** on the same face kept the four edges and added the bore rim. The new preview showed 18,456.260 mm³. Apply and Save kept one body and five persistent edge references. Hosted checks covered constant-radius Fillet, exact edge lengths, Cancel, analytic chamfer volume, Undo and Redo, and unchanged linked sketch projection.

In **Hole Dimensions**, clicking the opposite Top-view centers of instances 4 and 1 drew the numbered endpoints and dashed span. Selecting the first endpoint advanced the picker to the second. The 44 mm dimension was present after reopening the part. The one-page A3 PDF was rendered and inspected, with P1 and P2 on their corresponding openings and the 44 mm row visible. Hosted checks covered projection scale, ambiguous overlaps, and replacing one unavailable endpoint while retaining the other.

The isolated builds overlapped for 67 seconds. The warmed focused runs overlapped for three seconds and passed all six selected checks. The shared Xcode suite ran 620 tests in 116.325 seconds with 617 passes, three opt-in skips, and zero failures. The command took 176 seconds including the build. All test instances exited. The disposable builds, documents, PDF, and abandoned Interface Builder pipes were removed. Managed scratch was empty and recovery entries matched the baseline.

## Solid body appearance presets

In the native flange model, the **Appearance** menu showed Default, Plastic, Steel, and Aluminum. Plastic shaded the flange teal, Steel gave it cool highlights, and Aluminum gave it a brighter finish. Each selection reported the same 40,218.669 mm³ volume. Undo after choosing Default restored Aluminum, and Redo restored Default. On an isolated red STEP instance, Plastic changed the shaded finish and Default restored red. The imported solid stayed at 160 mm³.

After selecting Steel on the flange, changing the upstream Extrude from 14 mm to 16 mm rebuilt the six-hole pattern on the same body. Saving, closing, and reopening the part kept Steel, the 16 mm height, and the 45,992.916 mm³ volume. Hosted tests checked strict decoding, body identity, undoable appearance edits, and preservation of the original STEP color. Metal pixel checks verified distinct finishes, view-dependent Steel highlights, exact Default restoration, and consistent Blueprint rendering. Changing appearance reused the existing Metal mesh buffers.

The isolated builds overlapped for 64 seconds. The warmed focused runs overlapped for two seconds and passed all five selected checks. The shared Xcode suite executed 624 tests in 113.207 seconds with 621 passes, three opt-in skips, and zero failures. The command took 170 seconds including the build. All app instances exited. The disposable builds, fixtures, inactive Interface Builder pipes, and empty recovery lock were removed. Managed scratch was empty and recovery entries matched the baseline.

## Sketch scaling and drawing axis spacing

In native Sketch, **Scale Sketch Curves** snapped the pivot to the (60, 0) mm corner of a 60 × 40 mm rectangle. A factor of 0.5 previewed 4,800 mm³ instead of 19,200 mm³, with zero degrees of freedom. A factor of zero kept the last valid preview and disabled Apply. Applying the half-scale set the driving width and height to 30 mm and 20 mm. Sketch Undo restored 60 × 40 mm and Redo restored 30 × 20 mm. Finishing and saving rebuilt the same 8 mm thick body at 4,800 mm³. Hosted tests covered lines, circles, signed arcs, splines, linked offsets and copies, named formulas, and reopening.

In the bolt-circle drawing, **Horizontal Spacing**, **Vertical Spacing**, and **Center Spacing** reported 11 mm, 19.052559 mm, and 22 mm for the same two Top-view holes. The axis preview drew a perpendicular witness to the second center. Reopening retained all three dimensions for instances 1 and 2. The rendered one-page A3 PDF showed each reading beside the shared P1 and P2 markers. Hosted checks covered named pitch edits, display units, zero spacing, repair, and A4 output.

The isolated builds overlapped for 78 seconds. The final warmed focused runs overlapped for 36 seconds and passed all seven selected checks. The shared Xcode suite executed 629 tests in 113.670 seconds with 626 passes, three opt-in skips, and zero failures. The full command took 174 seconds including the build. All app instances exited. The disposable builds, documents, PDF, and inactive Interface Builder pipes were removed. Managed scratch was empty, and the native walkthrough created no recovery files.

## Scale Body and isometric shop drawing views

In the native app, **Scale Body** previewed an imported 25.4 × 10 × 2 mm STEP plate at half size about its centroid. The preview showed a 12.7 × 5 × 1 mm solid at 63.5 mm³ and marked the pivot. Entering a factor of 1 kept that preview and disabled Apply. Undo after applying the half scale restored the original 508 mm³ plate. Redo and reopening restored the half-size solid and its valid Scale Body feature. The saved feature updated the imported body's original ID. Hosted tests also verified named-factor replay, exact analytic STEP geometry, and downstream face and edge references.

The native bolt-circle drawing opened on A3 at 1:1 with the isometric view off. Enabling it added the labeled **Isometric (NTS)** inset while preserving the 1:1 views. With A4 and Automatic print scale selected, the one-page landscape PDF rendered at 1:2 with the inset, hatched section, orthographic dimensions, and six-hole countersink callout intact. The document reopened on A4 with the inset enabled and recomputed the same 1:2 scale. Hosted checks verified layout persistence, exact vector projection, the orthographic print scale, and the explanation shown when a sheet has insufficient room.

The isolated builds overlapped for 58 seconds. Their final warmed runs overlapped for 67 seconds and passed all seven selected checks. The shared Xcode suite executed 635 tests in 115.298 seconds with 632 passes, three opt-in skips, and zero failures. The full command took 192 seconds including the build. All test app instances exited. The disposable builds, documents, PDF, inactive Interface Builder pipes, and empty test recovery lock were removed. Managed scratch was empty and recovery entries matched the baseline.

## Angled dimensioned slots and drawing preview zoom

In native Sketch, **Command-K → Dimensioned Slot → At Angle** opened the exact input form. A 0° entry was rejected and the sketch stayed empty. With a first center at (10, 20) mm, 25 mm center distance, and 8 mm width, a 35° slot solved with zero degrees of freedom. An 8 mm extrusion produced one 2,002.124 mm³ solid. Editing the sketch's **Angle** to 115° kept the sketch fully constrained and moved the second cap about the first. The extrusion changed from 28.478801 × 22.339411 mm to 18.565457 × 30.657695 mm in plan and kept the same volume. Undo restored the 35° solid and Redo returned to 115°. Save and reopen retained the 115° angle and both valid features. A hosted named-angle edit also verified stable profile and body identities, and a standalone solver probe checked all 210 ordered changes among 15 bearings from 1° to 359°.

The native bolt-circle drawing opened fitted. Three zoom steps brought the preview to 107%, allowing the hole callout and title block to be inspected by scrolling. Toggling **Hidden Edges** removed the dashed lines while retaining 107% and the lower portion of the sheet. **Zoom Out** reduced the reading to 90%, and **Fit Page** restored the whole sheet at 67%. The PDFs exported from the fitted and magnified previews each contained one A3 landscape page at 1:1. Their rendered pages were pixel-identical. The hosted zoom test also preserved manual magnification while replacing an A3 sheet at 1:1 with A4 at 1:2.

The isolated Xcode runs overlapped for 93 seconds and passed all six selected tests. The shared suite executed 637 tests in 161.716 seconds with 634 passes, three opt-in skips, and zero failures. The full command took 221 seconds including the build. All test app and Xcode processes exited. The disposable builds, documents, PDFs, inactive Interface Builder pipes, and empty recovery lock were removed. Managed scratch was empty and recovery entries matched the baseline.

## Two-sided fixed depth and US shop drawing paper

In the native plate example, **Direction → Two Sides** exposed independent **Forward Depth** and **Reverse Depth** fields. The input view showed both end outlines and the offset start. With `plate_thickness` supplying 8 mm forward, 3 mm reverse, and a 2 mm start offset, Preview showed one 60 × 40 × 11 mm solid at 26,400 mm³. A zero reverse depth disabled Apply and kept that preview visible. Undo restored the original 8 mm plate at 19,200 mm³, and Redo and reopening restored the 26,400 mm³ solid. The saved extrusion kept its body identity and named forward expression. Hosted checks covered the exact Z extents, both cap references after independent depth edits, and the removal volume of a patterned Cut.

The bolt-circle drawing exported from the native app as one landscape Letter page at 1:2 and one landscape Tabloid page at 1:1. The PDF media boxes measured exactly 792 × 612 and 1224 × 792 points. The rendered pages showed the three orthographic views, hatched section, full countersink callout, isometric inset, and title block with readable labels. Reopening restored the saved Tabloid size and 1:1 ratio. Hosted checks also verified physical vector spans, saved Letter and Tabloid layouts for separate bodies, the A3 default, and fit feedback when Letter has insufficient room.

The isolated builds overlapped for 80 seconds. Their warmed verification runs overlapped for 36 seconds and passed all eight selected tests. The shared Xcode suite executed 640 tests in 126.868 seconds with 637 passes, three opt-in skips, and zero failures. The full command took 190 seconds including the build. All test app and Xcode processes exited. The disposable builds, documents, PDFs, and inactive Interface Builder pipes were removed. Managed scratch was empty and recovery matched its baseline.

## Modeled threads and connected spline spans

In the native app, **Thread** modeled a right-hand M10 × 1.5 thread over a named 6 mm engagement on a Ø10 × 8 mm shaft and inside a Ø8.5 mm pilot bore in Ø18 × 8 mm stock. Selecting the start rim at Z = 0 left 2 mm of original stock beyond the stop. The shaft preview removed 83.908 mm³ and the bore preview removed 61.342 mm³. **Replace Face** reopened the cylindrical-wall picker, and reopening the shaft restored the named engagement. Both native STEP exports contained one manifold solid with spline surfaces. Hosted OCCT checks reimported threaded STEP geometry, verified the modeled removal and stop, and measured zero common volume over the engaged length of the matching pair.

In native Sketch, continuation started the second cubic at the first span's endpoint. **Tangent Join** aligned the outgoing handle, and Escape ended the chain with both spans in place. A closing line produced an editable profile that extruded to 3,411.778 mm³ at 8 mm depth. Moving the shared-end handle kept the tangent constraint and rebuilt the extrusion to 3,529.234 mm³. Undo and Redo restored the corresponding volumes, and reopening preserved the edited solid and tangent constraint. Hosted checks also covered tangent editing on a sweep path and verified the dependent sweep rebuilt.

The isolated Xcode runs overlapped for 57 seconds and passed all seven focused checks. The shared suite executed 645 tests in 140.698 seconds with 642 passes, three opt-in skips, and zero failures. The full command took 190 seconds including the build. All test app and Xcode processes exited. The disposable builds, documents, STEP files, inactive Interface Builder pipes, and empty test recovery lock were removed. Managed scratch was empty and recovery matched its baseline.

## Tapered Extrude and Cut

In the native app, the **Draft Angle** field linked to `wall_draft` at 0°. Changing that parameter to 10° and `plate_thickness` from 8 to 16 mm rebuilt the 60 × 40 mm stock to 34,055.829 mm³. The circular sketch on the end face remained valid and supplied the next cut. Undo restored the original 19,200 mm³ and Redo restored the taper. The hosted rotated-rectangle check measured both caps, checked the analytic volume, and retained the body, cap, and wall keys across depth and angle edits, including zero.

A reverse 10 mm cut from the Ø10 mm circle removed 498.828 mm³ at 12°. Entering 30° reported a collapsed end profile, disabled Apply, and kept the last valid preview. At −12° the preview removed 1,166.594 mm³. Undo restored the uncut body and Redo restored the wider pocket. The XZ section at Y = 20 mm showed the widened floor and measured 793.604637 mm². Reopening restored a 32,889.235 mm³ solid with all four features valid. The STEP export contained one manifold solid and an analytic conical pocket wall. The hosted checks measured exact rim sizes, retained the floor and wall keys across an angle sign change, and verified rectangular and circular cut patterns.

All three focused Xcode tests passed. The final focused command took 42.506 seconds on its warmed isolated build. The shared Xcode suite executed 648 tests in 124.522 seconds with 645 passes, three opt-in skips, and zero failures. The full command took 163.926 seconds including the build. All test instances and Xcode test processes exited. The isolated build, documents, STEP export, logs, and attributed temporary files were removed. Managed scratch was empty and recovery matched its baseline.

## Blueprint stroke quality

Before-and-after captures on the development Mac's 1× external display showed continuous countersink and enclosure-rim strokes at fit and close zoom. On the flange, the callout followed a visible rim from Isometric to Top and the divider moved from 50% to 45% shaded without adding a model edge. Section still showed the flange's 524 mm² cut and the enclosure's 468 mm² cut. The enclosure retained its hatched cap and uncut left pane.

The hosted Metal checks rendered a 0.8 mm diagonal slot and a Ø2.7 mm pocket at fit and 1.65× magnification using 1× and 2× backing buffers. They verified partial pixel coverage, stable stroke weight, clear space between slot walls, a readable rim, stronger silhouettes, and correct occlusion. Shaded pixels matched the standalone view byte for byte, and the divider added no ink. The native walkthrough used a standard-density display. The 2× check used offscreen Metal.

Both focused Xcode tests passed in 0.288 seconds. The final warmed focused command took 36.806 seconds. The full suite used an isolated checkout of the Blueprint changes while separate MCP edits were in progress. It executed 649 tests in 122.830 seconds with 646 passes, three opt-in skips, and zero failures. The full command took 160.478 seconds including the build. The Blueprint test processes exited, and their disposable documents, build caches, logs, result bundles, and scratch files were removed.

## Blueprint close-up geometry

In the native app on the development Mac's 1× display, the magnified countersink rim stayed continuous and the bore measured exactly 4 mm. The hole callout followed the active rim from Top to Isometric. The rounded enclosure kept its smooth inner lip and outer wall at close zoom. At Fit, its XZ section at Y = 27 mm showed the hatched cap and its exact 468 mm² area. Starting and canceling a Shell edit after zooming returned the valid 34,611.734 mm³ enclosure without an undo entry.

The OCCT cylinder probe reduced the worst packed rim chord error from 0.049460 mm to 0.003115 mm and kept the original face and edge identities. An in-flight canceled refinement returned no mesh. The focused hosted tests also covered a tighter outer rim and bore, shared face and wire boundaries, a persistent pick at the improved silhouette, the exact triangle budget boundary, and reuse of a single refined mesh upload across an orbit. Recomputing the default mesh returned the same positions and indices. The serialized B-rep matched byte for byte.

All three focused tests passed in 0.058 seconds. The final warmed focused command took 39.789 seconds. The full Xcode suite executed 652 tests in 123.556 seconds with 649 passes, three opt-in skips, and zero failures. The full command took 163.797 seconds including the build. All test processes exited, managed scratch was empty, and recovery matched its baseline. The disposable native fixtures, isolated build folders, and test results were removed.

## Blueprint pointer orbit

On the development Mac's 1× external display, a viewport drag left the previous build in Top view. The same drag in the new build orbited the flange to a custom view. At close zoom the countersink leader followed the visible rim. Dragging the divider from 50% to 41% shaded clipped the geometry cleanly. The callout disappeared when the drag exposed the underside and returned on the reverse drag. The rounded enclosure also orbited at fit and close zoom, and Section retained its 468 mm² area. Native playback on a physical Retina display remains open.

The hosted AppKit checks covered position-only drag samples, reported deltas, Shift-pan, and a fresh click after releasing a drag. The orbit reused the refined mesh upload and preserved model history. The Metal check drew the fitted and refined countersink at 2× across six camera steps, verified occlusion from below, and checked rim ink and shaded pixels after moving the divider. The two isolated Xcode commands overlapped for 65.847 seconds and passed all three focused checks.

The full Xcode suite executed 654 tests in 121.718 seconds with 651 passes, three opt-in skips, and zero failures. The full command took 158.312 seconds including the build. The test apps exited, managed scratch was empty, and recovery matched its baseline. The disposable models, isolated builds, result bundles, logs, and two inactive Interface Builder pipe directories were removed.

## Rounded rectangular tapers

In a disposable copy of the Rounded Aluminum Enclosure example, editing Enclosure Blank to an 8° draft rebuilt the downstream Open-Top Shell as part of Preview and Apply. The result kept its 84 × 54 mm footprint and 26 mm height, with visibly tapered outer walls and rounded interior corners. Its volume was 33,593.205 mm³. Undo restored the straight shell at 34,611.734 mm³. Redo and reopening the saved package restored the 8° shell with both features Valid.

During the native preview check, a 22° input would have collapsed the end corner radius. The inspector marked Draft Angle, disabled Apply, and retained the valid 8° preview. Returning to 8° re-enabled Apply.

The hosted tests measured both caps, all eight quarter-circle rim arcs, the four conical walls, and the exact solid and cavity volumes. They verified unchanged cap, wall, and rim references, an end-face sketch, and Shell's floor reference through named depth and angle edits, Undo and Redo, and save and reopen. A two-instance reverse Cut retained both rounded pockets in the last valid preview after a corner collapsed. Seven focused Xcode tests passed in 2.051 seconds.

The full Xcode suite completed in 157.82 seconds with 653 passes, three opt-in skips, and zero failures. Native and hosted test processes exited. Managed scratch was empty and the recovery directory matched its baseline. The disposable enclosure, isolated build, result bundles, logs, and empty temporary directories from the verification were removed.

## Blueprint callouts for tapered extrusions

In a disposable copy of the Rounded Aluminum Enclosure, the native Blueprint pane showed Draft 8° on a visible outer wall during Preview and after Apply. Entering 22° collapsed the end corner radius and left the 8° label on the previous valid preview. Moving the divider to 90% shaded hid the callout and returning to the center restored it. Pinning the label kept it visible when selecting Open-Top Shell. Undo restored straight walls and hid the pin. Redo brought it back.

In the Machining Plate example, editing the Hole 11 Cut to −8° put the leader on the wall of the enlarged opening during Preview and after Apply. The downstream Fillet stayed Valid. The Bottom view hid the callout when the tapered wall was obscured.

The hosted checks traced exact wall references through Shell and rigid motion, verified suppression behind a separate foreground solid, and measured the contributed conical walls of a patterned Cut and Join. All ten isolated pocket close-ups and both boss close-ups hit their respective walls. Three focused tests passed in 0.171 seconds.

Two runs using the standard MacCad bundle identifier stopped after AppKit terminated the test host in different existing tests. The trigger for those quits was unconfirmed. The complete Xcode suite used an isolated build with a temporary bundle identifier and finished in 184.98 seconds with 655 passes, three opt-in skips, and zero failures. All test instances exited, managed scratch was empty, and recovery matched its baseline. The disposable documents, temporary builds, result bundles, logs, and test-owned system artifacts were removed.

## Parameter-linked shop drawing sections

In the native app, the Rounded Aluminum Enclosure's XY section used `enclosure_height - 24 mm` as its World Coordinate. Saving the layout added Drawing section to the parameter's usage list. Committing an enclosure height change from 26 mm to 30 mm regenerated the open drawing at Z = 6 mm from its previous Z = 2 mm, while the formula remained in the field.

Both exported pages rendered as single A3 landscape sheets with matching orthographic views, cut-line arrows, and legible coordinate notes. The 2 mm section hatched the full enclosed floor. The 6 mm section hatched the walls around the open cavity. Committing a 20 mm enclosure height left the model Valid and disabled export because the computed section fell below the part. Undo restored the 6 mm section and export. Saving, quitting, and reopening restored the formula and its evaluated position.

Five focused hosted tests passed in 0.108 seconds. The new tests checked the section mesh and PDF against exact coordinates, the original authoring unit, formula rename, Undo and Redo, and save and reopen. They also checked unavailable formulas, including an otherwise valid model with a missing drawing-only parameter, and backward compatibility with literal world coordinates and percentages.

The full Xcode suite completed in 160.74 seconds with 657 passes, three opt-in skips, and zero failures. All test processes exited, managed scratch was empty, and recovery matched its baseline. The disposable model, PDFs, rendered pages, isolated build, result bundles, and logs were removed.

## End offset for Extrude and Cut to Face

In a native copy of the Machining Plate example, changing Hole 11 from Fixed Depth to To Face let the Cut pick the far face of the 10 mm plate and use `pocket_floor = 2 mm` as End Offset. Preview removed 100.531 mm³ and left the far surface closed over the pocket. An 11 mm offset put the end plane behind the profile. The inspector marked the End Offset and End Face inputs, disabled Apply, and kept the previous preview.

After Apply, native Wall Thickness measured 2 mm across the floor. Changing the named parameter to 3 mm rebuilt the cut and produced a 3 mm measurement at the same point. The Cut and downstream Fillet stayed Valid. Saving and reopening restored the named offset and the rebuilt solid.

Six focused tests passed in 0.878 seconds. They verified positive, negative, and zero offsets, exact perpendicular displacement on an oblique support, cap references after a supporting-body edit, and two equal floors in a reverse Cut pattern. They also covered invalid preview retention, Undo and Redo, saved replay, and legacy and invalid manifest records.

The full Xcode suite completed in 161.99 seconds with 660 passes, three opt-in skips, and zero failures. All test instances exited, managed scratch was empty, and recovery matched its baseline. The disposable model, isolated build, result bundles, logs, and verification temporary directories were removed.

## End offset for patterned holes

In a native copy of the Counterbored Mounting Plate example, Four Counterbored Holes used To Face with the underside as the end face and `hole_floor = 2 mm` as End Offset. Preview retained four Ø10 mm counterbores with their 3 mm seats and left the underside unbroken. An 8 mm offset left too little space for the shaft. The command identified Column 1, Row 1, disabled Apply, and retained the last valid preview.

Wall Thickness measured 2 mm from the underside to the floor of a pocket. Changing the named parameter to 3 mm rebuilt all four counterbores and gave 3 mm at the same point. Blueprint displayed **End offset +3 mm** together with the diameter, depth mode, counterbore and grid details. The exported A3 PDF showed the same note, a leader attached to a visible opening, and a hatched section through two holes at Y = 12 mm. The saved model reopened with the same offset and the Hole feature Valid.

Five focused tests passed in 0.776 seconds. They covered exact floors and volume in a sloped pattern, the original rim and omitted position through named edits and reopening, invalid-preview retention with a copy index, legacy records, and retained hole verification and signed notes in the shop drawing after downstream modeling.

The full Xcode suite completed in 162.62 seconds with 662 passes, three opt-in skips, and zero failures. All test instances exited, managed scratch was empty, and recovery matched its baseline. The disposable model, PDF and rendered page, isolated build, result bundles, logs, and verified temporary artifacts were removed.

## Point on Curve sketch constraint

In the native sketch editor, Shift-selecting a circle center and a horizontal construction segment offered **Point on Curve**. Applying it moved the center onto the guide and reduced the sketch from two degrees of freedom to one. The center slid along the segment and reached its endpoint. A drag beyond the guide kept the previous valid position. Raising the end anchor to Y = 8 mm moved the circle with the guide. The 8 mm extrusion preview showed 402.124 mm³. The saved document reopened with a Valid extrusion, the Point on Curve annotation, and one remaining degree of freedom.

Four focused hosted Xcode tests passed. They covered both selection orders and incompatible choices, signed arc and line limits, circular sliding, branch selection from concentric geometry, rejected edits, Undo/Redo, clipboard remapping, and package replay.

The full Xcode suite finished in 142.19 seconds with 666 passes, three opt-in skips, and zero failures. All test instances exited, managed scratch was empty, and recovery matched its baseline. The disposable model, focused build, result bundles, logs, and temporary build directories were removed.

## Tangent arcs and arc-to-arc joins

In the native sketch editor, Arc snapped to a semicircle endpoint and exposed **Tangent Join**. Clicking the same endpoint again showed an error and kept the start and tangent mode. A free end created the next arc and continued from its endpoint. Snapping a second tangent arc to the semicircle's other endpoint closed the profile and ended placement. Sketch Undo and Redo removed and restored the last arc separately. The closed sketch extruded 8 mm to 2,511.307 mm³ and reopened with a Valid extrusion and both saved tangent joins.

Selecting the two arcs at the closing join offered **Tangent at Join**. Applying it added the third tangent relation and reduced the remaining degrees of freedom from eight to seven. Changing the original arc's driving radius from 10 to 12 mm rebuilt the extrusion at 3,619.115 mm³ with bounds of 24 × 24 × 8 mm.

Six focused hosted Xcode tests passed in 64.26 seconds including the cold build. They covered signed minor and major arcs, manual arc-to-arc tangency and driving radius replay, invalid-end retry, chain closure and document replay, unchanged three-point Arc placement, and both existing spline workflows.

The full hosted Xcode suite finished in 142.61 seconds with 670 passes, three opt-in skips, and zero failures. All verification app instances exited. Managed scratch was empty, recovery matched its baseline, and the temporary document, focused build, result bundles, logs, and temporary directories were removed.

## Associative sketch Trim and Extend

In the native sketch editor, trimming the middle of a horizontal construction rail kept a circle attached to the right-hand fragment with its original Point on Curve constraint ID. The trim attached both new rail ends to the vertical cutters. A proposed trim through the guided circle center named Point on Curve in its removal review. Choosing **Keep Span** preserved the guide. A different trim preview reported that it would keep Point on Curve while removing the endpoint anchor.

Extend highlighted the unique vertical cutter and attached the new endpoint to its interior. Sketch Undo and Redo removed and restored that endpoint and its constraint together. Changing the cutter's fixed X from −7 to −4 mm moved the trimmed rail endpoint to (−4, 0) and the extended line endpoint to (−4, −7). The circle still slid along its surviving rail. Its 8 mm extrusion had a volume of 226.195 mm³ and reopened as Valid.

All 27 focused hosted Xcode tests passed in 66.68 seconds including the cold build. They covered retained line and circular guide spans, signed arcs, ambiguous and unsupported boundary associations, cutter-driven endpoint replay, and existing spline trim and extrusion behavior.

The full Xcode suite finished in 164.05 seconds with 675 passes, three opt-in skips, and zero failures. Verification instances exited, managed scratch was empty, and recovery matched its baseline. The disposable document, focused build, test results, logs, and temporary build directories were removed.

## Blueprint close-up picks and leaders

On the native 1× display, the flange's countersink and bore had separate strokes at Fit and close zoom. Selecting the visible strokes showed Ø8 mm and Ø4 mm. The Ø8 mm leader stayed on the countersink through a pointer orbit. Moving the divider from 50% to 90% shaded clipped the selected rim and hid its callout. Restoring the divider returned the callout. The through bore remained visible from Bottom, while the upper countersink and its leader were hidden.

The rounded enclosure's inner and outer lips stayed distinct at Fit and close zoom. Clicking each stroke showed Ø10 mm and Ø16 mm respectively. The Ø16 mm leader stayed attached during a close pointer orbit. Section showed the exact 468 mm² XZ cut at Y = 27 mm.

Seven focused tests passed across two isolated Xcode runs. The countersink alignment test proved that a rendered chord midpoint more than 0.05 screen points from the analytic sample path returned the correct persistent rim at a 0.05-point pick radius. It checked that the leader anchor lay on a rendered segment at 1× and 2×, including a tilted view and divider clipping. For the enclosure, hosted Metal checks covered both backing scales, both lips at Fit and close zoom, six orbit positions, stable persistent picks, underside occlusion, and identical shaded pixels after moving the divider. The focused runs also covered the narrow slot and reused refinement. The only connected display is 1×. The physical Retina walkthrough remains open.

The full Xcode suite finished in 145.83 seconds with 677 passes, three opt-in skips, and zero failures. The walkthrough app and hosted test instances exited. Managed scratch was empty, recovery matched its baseline, and both disposable models, isolated builds, result bundles, logs, and temporary directories were removed.

## Blueprint close-up occlusion

In a disposable native flange fixture, a 0.002 mm thick cover sat 0.008 mm in front of a countersink. At close zoom, the exposed Ø8 mm rim could be selected and pinned. Showing the cover hid the stroke and the pinned leader. A click at the covered rim selected the plate. Hiding the plate restored the same Ø8 mm leader with the pin still active.

The hosted Metal regression covered an analytic pocket rim with a face 0.009 mm in front of the edge. At 1× and 2×, the covered location rendered paper and gave no rim pick. Removing the cover restored both the ink and the same persistent rim pick. A separate hosted check exercised the Hole and exact-diameter leaders at both scales with a 0.010 mm front-face gap. Eight focused tests passed across the two final runs, including the existing flange, enclosure, and divider cases.

The full Xcode run finished in 155.28 seconds with 679 passes, three opt-in skips, and zero failures. Verification instances exited, managed scratch was empty, and recovery matched its baseline. The disposable fixture, isolated builds, results, logs, and verified temporary directories were removed.

## Signed sketch X and Y dimensions

In the native sketch editor, selecting a construction circle center followed by a profile circle center offered **Horizontal Distance** and **Vertical Distance**. Linking them to `layout_x = 20 mm` and `layout_y = 12 mm` gave separate X and Y witness lines and reduced two remaining degrees of freedom to zero. The 8 mm extrusion measured 402.124 mm³.

Editing the named values to −10 mm and 0 mm moved the profile center from (8, 12) to (−22, 0) mm relative to the sketch origin. The reference center stayed at (−12, 0) mm. The extrusion rebuilt at the same volume. Undo and Redo restored and reapplied the parameter edit together. Saving and reopening showed a Valid extrusion, both named links, and editable X −10 mm and Y 0 mm dimensions in the fully constrained sketch.

All six final focused Xcode tests passed. They checked ordered signed distances, redundant alignment filtering, drag and rejection, document replay through zero, equivalent mirrored and rotated axes, scaled named dimensions, and exact fixed-radius arc endpoint edits at and away from a cardinal extremum.

The full Xcode suite finished in 152.97 seconds with 684 passes, three opt-in skips, and zero failures. All verification instances exited and managed scratch was empty. The disposable document, isolated build, test results, logs, and verified temporary directories were removed. Removing the idle verification session’s empty lock restored the recovery directory to its baseline.

## Sketch point symmetry

In the native editor, selecting the construction line first and then two circle centers offered **Symmetric**. Applying it moved the free center from (12, −1) to (10, 4) mm, reflected from the fixed center at (−10, 4) mm. The sketch became fully constrained. The canvas mark highlighted the axis and both centers. Extruding both profiles 8 mm created two solids with a combined volume of 628.319 mm³.

Changing the named axis from X = 0 to X = 3 mm moved the reflected center to (16, 4) mm while the fixed center stayed at (−10, 4) mm. Undo and Redo restored and reapplied the edit. The saved package reopened with both solids Valid and the same combined volume.

Four focused hosted Xcode tests passed. They checked all six selection orders, malformed references and duplicates, reversed oblique axes, dragging beyond the finite guide and onto the axis, clipboard handling, and named edits preserving both body identities through Undo, Redo, and reopening.

The full Xcode suite finished in 147.94 seconds with 687 passes, three opt-in skips, and zero failures. Verification instances exited and managed scratch was empty. The disposable model, isolated build, results, logs, and attributed temporary directories were removed. The recovery directory matched its baseline after removing the idle walkthrough’s empty session lock.

## Shop drawing offsets from right and top

In the native Hole Dimensions editor, selecting the second patterned countersink in the bolt-circle flange's Top view gave 21 mm **From Right** and 12.947441 mm **From Top**. Each preview drew a dashed witness from the selected center to a ring on the corresponding projected body bound.

Editing Hole Center X from 22 mm to 18 mm changed the bolt circle's pitch diameter from 44 mm to 36 mm. The offsets updated to 23 mm and 16.411543 mm. After saving and reopening the part in MacCad, the editor showed both values for the same pattern instance. The exported single-page A3 landscape PDF identified both sides in its dimension notes, with both notes pointing to the same P1 center. The rendered page showed the complete drawing, including the orthographic and section views, isometric inset, and title block.

Five focused Xcode tests passed in 80.60 seconds. They covered offsets from all four bounds, exact witness endpoints, a rotated solid's Right view, model replay, document save and reopen, PDF labels, and a missing hole reference that prevented export.

The full hosted Xcode suite ran on an isolated source snapshot based on `244aca9` while onboarding edits were in progress. It finished in 198.54 seconds with 688 passes, three opt-in skips, and zero failures. The verification apps exited, managed scratch was empty, and recovery matched its baseline. The disposable part, exported PDF, isolated builds, logs, results, and temporary files from the verification were removed.

## Scrubbing linked sketch dimensions

The native rounded enclosure's ledger initially showed `corner_radius` at 8 mm. Dragging the radius arrows added 2 mm and updated the canvas to R10. One Sketch Undo restored the original expression, and Redo reapplied the adjustment. Finish Sketch rebuilt the extrusion and shell. Changing the document parameter to 9 mm rebuilt the shell again. The saved part reopened with a Valid shell and the linked radius at 11 mm.

In the reopened sketch, a horizontal drag across the expression field itself raised the radius from 11 mm to 13 mm. Undo restored the 11 mm radius and expression. A plain click focused the text for exact editing.

Hosted regression checks exercise the net adjustment across several detents, exact formula restoration when a drag returns to its starting value, and independent linked X and Y coordinates. They also check grouped Undo and Redo, retained geometry and formula after a rejected triangle edit, and parameter-driven solid bounds and volume after reopening.

The full Xcode suite ran on an isolated snapshot based on `4fd83c2` during separate onboarding work. It finished in 172.63 seconds with 690 passes, three opt-in skips, and zero failures. The verification apps exited, managed scratch was empty, and recovery matched its baseline. The disposable part, isolated build, results, logs, and test temporary files were removed.

## Scrubbing linked solid modeling inputs

In the native First Plate example, dragging Distance in the committed feature inspector started a 10 mm preview at 24,000 mm³ with `plate_thickness + 2 mm` in the active command. Cancel restored the 8 mm plate at 19,200 mm³. Clicking the inspector value opened the exact expression. Scrubbing the active Extrude command from 8 mm to 11 mm retained `plate_thickness + 3 mm` and showed 26,400 mm³. Apply, Undo, and Redo produced 11 mm, 8 mm, and 11 mm respectively. Changing `plate_thickness` from 8 mm to 9 mm then rebuilt the plate to 12 mm and 28,800 mm³. The saved part reopened with the same dimensions and expression.

The hosted regressions check expression authoring units, consecutive detents, return to the original expression, retained geometry after an invalid input, and replay after reopening. They also check that a patterned Hole retains both a linked diameter and a linked integer column count.

The full Xcode suite ran on an isolated snapshot based on `4cdc9be` during separate onboarding work. It finished in 190.86 seconds with 692 passes, three opt-in skips, and zero failures. The verification apps exited, managed scratch was empty, and recovery matched its baseline. The disposable model, isolated build, results, logs, and test temporary files were removed.

## Scrubbing linked sketch placement

The native split transition duct's outlet started at 64 mm. Dragging the plane offset to 67 mm kept `outlet_height + 3 mm` and moved the white draft outline above the original outlet in Solid view. Finishing the sketch rebuilt the hollow loft and the split as Valid. The saved document reopened with the 67 mm offset and the complete expression visible. A further drag to 69 mm was restored to 67 mm by one Sketch Undo.

In the native hollow elbow, the first line was 24 mm long. **Edit Path Position** set the section to **From Start** with `tube_wall` at 1.5 mm. Dragging the distance moved the guide and left `tube_wall + 2 mm`. The saved section was 3.5 mm from the start, and the sweep rebuilt as Valid.

Hosted checks cover signed offset edits and Undo/Redo, a preserved hinge guide at an invalid angle, and a station beyond its finite segment. They verify that returning to the start restores the exact source formula and that the retained expressions drive an extrusion and a sweep after save and reopen.

The final hosted Xcode suite ran on an isolated snapshot based on `39cc9b3` during separate onboarding work. It finished in 128.20 seconds with 694 passes, three opt-in skips, and zero failures. The verification apps exited, managed scratch was empty, and recovery matched its baseline. The disposable documents, isolated build, results, logs, and test temporary files were removed.

## In-view hole dimension guides

In the native bolt-circle flange drawing, an existing layout opened with **Hole Dimension Guides** off. Enabling it showed D1 and D2 beside their right and top bound witnesses and D3 on a horizontal spacing span with a thinner witness to its second center. The numbered centers, hole callout, overall dimensions, and section arrows remained legible.

Moving Hole Center X from 22 mm to 18 mm changed the pitch circle from 44 mm to 36 mm. The three guide values changed from 21 mm, 12.947441 mm, and 33 mm to 23 mm, 16.411543 mm, and 27 mm. The exported A3 landscape PDF rendered as one page. The Top view badges corresponded to the three notes, and the page retained its isometric inset, title block, and 1:1 print scale. The saved flange reopened with the guides enabled. Turning them off left PDF export available.

Hosted checks cover the enabled and default-off drawing layouts, wire validation and layout persistence, placement of D labels in the view and notes, missing hole references, and export eligibility in crowded views.

The full Xcode suite ran on an isolated snapshot based on `682b49a` during separate onboarding work. It finished in 187.66 seconds with 694 passes, three opt-in skips, and zero failures. The verification apps exited, managed scratch was empty, and recovery matched its baseline. The disposable model, PDF, rendered preview, isolated build, results, logs, and test temporary files were removed.

## Associative thread callouts

The native metric thread pair initially showed 4.5 mm of engagement on both sheets. The stud showed an external right-hand M10 × 1.5 from X 0, Y 0, Z 0 mm. The nut showed the internal form from X 26, Y 0, Z 0 mm. Changing the shared `engagement` parameter to 6 mm kept both features Valid and updated both notes. The saved stud drawing reopened at 6 mm with the XZ section through Y 0 mm.

The exported stud PDF rendered as a single A3 landscape sheet. The Front and Right views aligned with each other and with the overall Z dimension. The axial section showed the thread profile and the callout retained the metric designation and exact start position. The footer identified the sampled vector linework.

Process samples during development located a stall in OCCT's exact hidden-line pass on both the native 6 mm stud and the hosted rotated fixture. The bounded sampled path made both views available. Hosted regressions verified the orthographic bounds of the translated and rotated result, an unchanged threaded region after a disjoint pocket, blocked stale dimensions after trimming through the thread, note removal on suppression, and the metric designation on an inch drawing.

The full Xcode suite ran on an isolated snapshot based on `9c91eab` during separate onboarding work. It finished in 151.09 seconds with 696 passes, three opt-in skips, and zero failures. The verification apps exited, managed test scratch was empty, and recovery matched its baseline. The disposable model, PDF, rendered preview, isolated build, results, and diagnostics were removed.

## Drawings of complex spline surfaces

In the native app, the stud from the metric thread pair was exported alone to STEP and opened as a new document. Its shop drawing became exportable within the first observation, 0.64 seconds after the open action. The XZ section through Y 0 mm, hidden edges, and isometric inset could all be enabled. The exported A3 landscape PDF rendered as one page with 10 × 10 × 9 mm overall dimensions, the hatched axial thread profile, dashed hidden edges, and the sampled-linework footer. The imported part supplied geometry without an authored Thread callout.

The three focused hosted tests passed. The translated body-pattern copy used sampled projection without inheriting the authored note. A STEP round-trip of the 6 mm engagement fixture produced the section, hidden lines, and isometric linework. The analytic blind-hole fixture retained the exact 8 mm hidden-floor span.

The full Xcode suite ran on an isolated snapshot based on `4ec47bb` during separate onboarding work. It finished in 133.03 seconds with 696 passes, three opt-in skips, and zero failures. All verification apps exited, test scratch was empty, and recovery returned to its baseline. The disposable model, STEP file, PDF, rendered preview, isolated build, results, and Xcode scratch were removed.

## Revolve axis picking and compact sketch dimensions

Two reverse extrusions shared one rectangular sketch. Their top edges at Z 0 and Z 16 mm carried the same reference key. In the native Revolve tool, clicking the offset edge in Right view left the Reference Edge picker active. The in-plane edge appeared as Body 1 · Edge 6. A full turn preview showed 9,047.787 mm³ and applied as a Valid Revolve. The hosted replay check covered occlusion from Top, the exact half-turn volume, a source width edit, Undo, Redo, package reopening, and repair after moving the stock plane.

In a 920-point-wide native window, the sketch tools occupied two rows. Zooming a circle brought its R18 mm annotation into the top-right navigation footprint. The label moved below the controls, and clicking it focused and selected the 18 mm radius value. The focused sketch suite also placed a label around the wrapped bottom strip and covered fixed-point markers, unchanged unobstructed labels, and witness lines.

The two focused Xcode builds overlapped in separate DerivedData folders. The sketch checks passed on the initial run. The Revolve check passed in the warmed build after switching the fixture to two extrusions that actually shared an edge key.

The full Xcode suite ran on an isolated snapshot based on `c1a2fef` during separate onboarding work. It finished in 190.86 seconds with 697 passes, three opt-in skips, and zero failures. Every verification app exited. Managed test scratch was empty, recovery matched its baseline, and the temporary CAD files, build folders, results, and Xcode scratch were removed.

## Face distance across coincident occurrences

The native fixture contained two named bodies, Stock A and Stock B, at the same placement, sharing one imported plate payload. In **Measure Face Distance**, selecting Face 1 on Stock A, then browsing Stock B and selecting its Face 1, gave 0 mm and zero signed deltas. Switching the subshape list back to Stock A preserved the reading and showed its selected Face 1. Document Undo remained disabled.

Hosted checks verified the shared decoded handle, coincident witnesses, and STEP export and reimport of both occurrences. The exact trim and same-face rejection checks passed, along with existing Angle, Circle Centers, and Pitch Circle checks.

## Blueprint callouts and viewport controls

In the native bolt-circle example, zooming the preferred rim under the expanded feature trail removed the obscured leader. Collapsing the trail restored the six-hole callout without changing the camera or model. The compact X and Y readout each showed 64 mm. **Fit Dimensions in Blueprint** showed both 64 mm axis captions beside the flange and kept the hole callout readable.

The focused tests covered label and leader clearance, picking a different exposed point on a round rim, and existing pinned-label placement. The Blueprint and inspection focused xcodebuild processes overlapped in separate DerivedData folders. Both completed without a build lock.

The full Xcode suite ran on an isolated snapshot based on `8ecba7b` during separate onboarding work. It finished in 189.80 seconds with 699 passes, three opt-in skips, and zero failures. All test instances exited, managed scratch was empty, and recovery matched its baseline. The disposable fixtures, focused and integrated build folders, results, and Xcode scratch were removed.

## Hole placement beside a step

The native stepped stock had a seat at Z 5 mm and a raised face at Z 15 mm. In Top view, starting a Hole on the seat and clicking half a viewport point inside the step moved the seed to X 19.954294 mm, Y 14.954294 mm on the seat. Preview removed 98.175 mm³. Apply produced a Valid Hole and the saved package contained that center.

The hosted regression confirmed the raised face wins the unrestricted depth tie at that cursor. Filtering by the active entry face instead gave the exact point on the seat and moved the draft center without changing the committed manifest. In an oblique view the raised step still hid the seat. The three accompanying checks covered the trim on shifted stock, placement after rotation, and To Face with a separate end body.

## Keyboard entry in precision sketch forms

In a native empty sketch, Command-K opened Rounded Rectangle and selected the initial X coordinate. Return with `unknown_length` reported the unknown parameter, kept the field selected, and left the sketch empty. Replacing it with `0 mm - 40 mm` and pressing Return created one fully constrained 60 × 40 mm rounded profile with a 6 mm radius. Sketch Undo removed the profile and Redo restored it in one step. An 8 mm Extrude from the finished sketch applied as Valid with volume 18,952.779 mm³.

The native walk also opened Dimensioned Rectangle, Dimensioned Slot, and Regular Polygon from Command Search. Each focused its own first X field. Entering `5 mm + 2 mm` and pressing Return added a fully constrained profile. One Sketch Undo restored the empty draft in each case. The keyboard checks used real native input because the hosted runner's document window could not become key during the search sheet transition.

The full Xcode suite ran on an isolated snapshot based on `1c34aff` during separate onboarding work. It finished in 189.55 seconds with 700 passes, three opt-in skips, and zero failures. All verification apps exited, managed scratch was empty, and recovery matched its baseline. The disposable fixtures, focused and integrated build folders, results, and Xcode scratch were removed.

## Analytic Angle and Diameter picking

In the native rounded enclosure in Top view, **Straight Edges** accepted the straight side when clicked within reach from its adjoining arc. **Diameter → Edge** accepted the rounded corner from beside the straight side and reported 16 mm. Document Undo remained disabled. Hosted checks verified both competing edge picks, the cap and wall filters on a cylinder, and exact measurements on rotated bodies and imported STEP geometry.

### Angle preselection

On the native counterbored plate, entering **Planar Faces** with a selected cylindrical bore wall started the measurement with an empty selection. Picking the top and side read 90° with a 90° supplement. Entering the remembered **Straight Edges** mode with a selected circular rim also started empty. Two perpendicular stock edges then read 90°.

Both focused hosted angle tests passed. They checked retaining compatible imported STEP faces and edges in pick order, changing source, diagnostics for explicit invalid inputs, and unchanged document history. The integrated 222.32-second Xcode suite finished with 771 passes, three opt-in skips, and zero failures. Verification instances closed and the scratch directories were cleaned up.

## Hole preview after changing support

In the native two-plate fixture, a valid blind Hole on Support Plate removed 98.175 mm³. **Change Support → Back to Hole** restored the 19,101.825 mm³ preview and enabled Apply. Changing support to Drilled Plate, whose aperture contained the seed, produced the center error while retaining the same preview volume and disabling Apply. Choosing Support Plate again restored a valid preview, and the command applied as a Valid Hole. Hosted coverage checked the solid instance identity, failed and in-flight previews, and the unchanged committed manifest until Apply.

## Compact Solid controls

On the native bolt-circle flange, the 1050 × 722 point window showed the Blueprint controls on one row. At 790 × 460 points, Blueprint, Section, Dimensions, Fit, Callouts, and the orientation cube were visible across two rows. Fit ran, Callouts opened, and the orientation cube switched to Top. In Section the panel stayed above the feature trail. Scrolling revealed **Look at Cut** after selecting the flange in **Body areas**. The action faced the XZ cut and preserved its 524 mm² section reading.

The focused analytic-picking and Hole support runs overlapped in separate DerivedData folders. Each passed three tests.

The full Xcode suite ran on an isolated snapshot based on `8f13ee8` with the changes in this batch during separate onboarding work. It finished in 190.99 seconds with 701 passes, three opt-in skips, and zero failures. All verification apps exited. Managed scratch was empty, recovery had no new entries, and the temporary builds, fixtures, result bundles, and Xcode scratch were removed.

## Edit both mixed Distance endpoints

In a native Top view of First Plate, **Measure Vertex to Edge** read 40 mm from a corner to the opposite edge. Shift-clicking a corner on that same edge replaced the first pick and changed the reading to 0 mm. Shift-clicking the corner again removed it and left the edge selected, with the prompt to pick a vertex. Hosted viewport tests also replaced and removed endpoints in Vertex and Face and Edge and Face, checked face-first order, and verified that inspection leaves the manifest and Undo unchanged.

## Move in History reports recovered features

In a native plate with two moves targeting the same extrusion, moving Second Move ahead of First Move showed Second Move as Valid with “Now consumes Plate in the proposed order.” First Move was Blocked with Second Move identified as its cause. Current and Proposed were both available. **Keep Move** changed the active consumer, and one Undo restored the previous order and states. In a separate copy-pattern fixture, the proposed order recovered Plate Copies without blocking another feature. The review listed the recovered pattern and offered **Apply Move**. Cancel left the original order intact.

## Responsive shop drawing regeneration

In the native Steel Threaded Stud drawing, enabled Hidden Edges and Isometric View, then changed the paper to Tabloid. Export produced a single 1224 × 792 pt PDF. A raster inspection confirmed the Tabloid header, sampled Top, Front, Right, and isometric views, hatched Section A–A, and the external M10 × 1.5 callout with a 4.5 mm threaded length. The focused hosted test held a PDF render worker while the main actor canceled it and checked that the superseded result could not publish. Other focused checks covered preview zoom, sampled thread geometry, and coordinated PDF replacement.

The focused measurement, history, and drawing runs used separate temporary DerivedData folders. The runs overlapped, and all eleven focused checks passed.

The first integrated run found that the synthetic orbit event inherited Shift from the preceding native walkthrough. The orbit test now supplies an unmodified event from a private input source. It passed a focused run while the session still reported Shift. Shift was released before the full rerun. The full Xcode suite ran on a stable snapshot based on `996edd8` with this batch’s changes during separate onboarding work. It finished in 132.26 seconds with 704 passes, three opt-in skips, and zero failures. All test apps exited. Managed scratch was empty, recovery had no new entries, and the temporary builds, fixtures, results, and attributable Xcode scratch were removed. One system temporary directory of unknown origin was preserved.

## Reject coincident projected face boundaries

In the native app, projected the top face of a 110 × 75 mm fixture base with twelve through holes. The preview contained 16 curves. After adding the links, chose the bottom face using the Bottom view. MacCad identified a coincident projected edge and disabled **Add Linked Boundary**. Cancel returned to the existing sketch. One Sketch Undo cleared the whole sketch, and Redo restored it to fully constrained. Finishing the sketch and extruding 8 mm in reverse produced a valid second solid of 57,844.928 mm³. The part saved to the disposable package. Hosted tests also accepted a disjoint face after rejecting a duplicate and verified the exact total volume of the resulting solids.

## Revalidate exports after the last installation check

The original code reproduced two failures in isolated hosted tests. Canceling during final validation still replaced the previous file, and an external file published during validation was overwritten. With the fix, both validations stopped installation and preserved the last file. Six focused checks passed, including STEP and STL replacement, canceled STL, coordinated PDF validation, and successful replacement when cancellation arrives after installation. The baseline export run and the four projection checks overlapped in separate DerivedData folders.

## Render MCP shop drawings in the background

The local MCP harness ran against the native development build and exported a revision-matched sampled threaded PDF on Tabloid with hidden edges and an isometric inset. A repeat request without explicit overwrite permission preserved its existing bytes. The same run exercised native save and reopen, STEP exchange, and exact B-rep inspection. It finished in 2.80 seconds and closed its windows before exiting. A separate subprocess check atomically replaced the destination during three in-flight PDF exports. All three reported the changed destination, preserved the newer bytes, and removed their staging directories. That check completed in 2.50 seconds and closed its windows before exiting.

The final full Xcode suite ran on an isolated snapshot based on `1b760f5` during separate onboarding work. It finished in 135.35 seconds with 707 passes, three opt-in skips, and zero failures. No test app or Xcode helper stayed active. Managed test scratch was empty, recovery had no new entries, and the temporary builds, results, artifacts, and attributable system scratch were removed. Two system temporary directories of unknown origin were preserved.

## Coordinated STEP reads and cancellation

A separate process held coordinated access to a disposable STEP fixture. Opening it in native MacCad showed **Importing STEP…** and **Cancel Import**. Cancel returned the new window to its empty state while the writer still held the file. When the writer released access, the canceled import still had no feature or Undo entry. Reopening imported six named solids totaling 720 mm³. One document Undo removed the entire import and Redo restored it. Hosted tests also rejected a same-length in-place edit, an atomic replacement that retained the original length and modification time, and a removed source. A hosted import canceled while the file presenter still held permission.

## Drag the selected coincident sketch handle

In a native sketch of two independent lines, **Line 1 End** and **Line 2 Start** both started at X 18 mm, Y 16 mm. Selected **Line 2 Start** in Entities and dragged it to approximately X 14.729 mm, Y 17.799 mm. The ledger showed the other three endpoints in their original locations and eight degrees of freedom. One Sketch Undo restored the coincident endpoints, and Redo restored the drag. The finished, saved sketch kept both entity IDs and all unchanged endpoints within solver precision. Hosted checks also covered a locked overlapping handle, origin, and the nearer handle outside the tie group.

Five focused STEP tests and four focused sketch tests passed in separate temporary DerivedData folders.

The MCP walkthrough exercised native document and STEP exchange through the public commands in 2.16 seconds. The full Xcode suite ran on a stable snapshot based on `32df63b` during separate onboarding work. It finished in 191.88 seconds with 711 passes, three opt-in skips, and zero failures. All test apps and the coordinated writer exited. Managed scratch was empty. The temporary builds, fixtures, results, attributable Xcode files, and one empty recovery lease were removed. Recovery returned to its baseline entries. One system temporary directory of unknown origin was preserved.

## Sample Wall Thickness at the pointer

In native Top view, sampled a 4 mm stock plate behind an 8 mm raised block. Two viewport clicks two points apart straddled the projected foreground edge. The first read 4 mm from the exposed plate. The second read 8 mm from the raised block. Undo remained disabled. Hosted checks also verified the exact sampled point, conical face acceptance, a spherical face occluding the plate, and the existing planar and cylindrical thickness witnesses.

## Retain Thread previews while replacing references

Previewed an M10 × 1.5 external thread, 6 mm long, on a native Ø10 hollow shaft. The valid preview had 707.774 mm³ of material. Entering **Pick Rim** exposed the input stock, and **Cancel Pick** restored the preview and enabled Apply. Changed to the internal Ø4 wall and selected its top rim. Validation requested a matching pilot bore, the 707.774 mm³ preview stayed visible, and Apply was disabled. Restoring the external wall and original top rim re-enabled Apply. Applying produced a Valid Thread, and Undo reverted it. Hosted checks also covered target picking and cancellation, named dimensions, and replay through STEP.

## Place seven hole leaders without crossings

Exported the same 120 × 80 × 10 mm plate before and after the change. The former A3 sheet contained seven Ø4 Through All notes and three leaders. The new PDF from the native drawing window contained all seven numbered leaders in Top, with distinct readable badges and no crossings. Raster inspection also confirmed the overall dimensions, three orthographic views, and hatched A–A section. The focused PDF-vector regression checks that each leader starts on its own verified rim, ends at a different badge, and crosses none of the other six. Existing visibility, hole spacing, print scale, and Thread callout checks passed.

Eleven focused checks passed across the wall sampling, Thread reference, and final drawing streams in separate temporary DerivedData folders.

The full Xcode suite ran on an isolated snapshot based on `c3a15e1` during separate onboarding work. It finished in 191.45 seconds with 714 passes, three opt-in skips, and zero failures. All native and hosted test instances exited. Managed scratch was empty, recovery gained no entries, and the temporary builds, fixtures, PDFs, results, and attributable system files were removed. Two system temporary directories of unknown origin were preserved.

## Keep pattern previews during viewport placement

In the native app, previewed a four-instance Circular Body Pattern with **Join Source** using an 8 × 8 × 4 mm square. The centered result was one 16 × 16 × 4 mm solid of 1,024 mm³. Picking a center approximately 10.12 mm along X and 9.32 mm along Y disconnected the copies. The prior 1,024 mm³ preview stayed visible, the inspector explained the disconnected result, and Apply was disabled. Picking the datum origin restored validity. Escape from center picking restored the applicable preview, and one Undo reverted the applied pattern. Hosted tests checked original solid identity, circular Hole center changes, invalid rectangular Hole pitch, valid pitch recovery, and the existing Cut picker.

## Preserve the open drawing layout during model edits

Opened a native drawing with the saved section expression `plate_thickness / 2`. Enabled Hidden Edges and selected Tabloid without saving the layout. Renamed the model parameter to `stock_thickness` and committed the edit in the model window. The open drawing showed `stock_thickness / 2` and Section Z 4 mm with Hidden Edges still enabled and Tabloid still selected. **Save Layout**, document Save, and reopening restored all three settings. Hosted tests also covered Undo and Redo, body changes, and pending coordinate text while its interpretation stays the same.

## Consume handled Sketch input once

The hosted AppKit baseline showed that right-button pan events were handled by the sketch and then forwarded to the window. With the fix, the mouse-down, drag, and mouse-up events used for panning were consumed, while an outside click reached the window. In the native sketch ledger, Delete removed one selected line and one Sketch Undo restored all four lines. With the Width field focused, Backspace changed `42` to `4` and kept the selected line and all four curves. The disposable sketch was canceled.

The final focused runs passed eleven checks across Sketch input, pattern placement, and drawing layout in separate temporary DerivedData folders.

The full Xcode suite ran on an isolated snapshot based on `e8368d3` during separate onboarding work. It finished in 192.37 seconds with 718 passes, three opt-in skips, and zero failures. All native and hosted test instances exited. Managed scratch was empty, recovery gained no entries, and the temporary builds, fixtures, results, and attributable system files were removed. Two system temporary directories of unknown origin were preserved.

## Pick visible hole pattern positions

In MacCad, edited a four-position rectangular Hole and clicked the center just beside a raised cover. Its omission was recorded. A center beneath the cover stayed included, both in the solid view and behind the XY Section cap at Z = 11 mm in Blueprint. The position beyond the stock remained selectable. Escape restored zero omissions. A hosted AppKit test reproduced both former picking failures and passed after the fix, alongside the Section and circular Hole omission checks.

## Repair the end plane of a Hole

In MacCad, selected a blocked Hole and chose **Replace Reference**. The end-face picker opened with the target and entry face intact. Selecting the entry face at zero offset reported that the end plane must lie ahead of the opening. An End Offset of −3 mm previewed three Ø2 mm blind holes at a solid volume of 7,651.726 mm³. Returning to zero kept that preview visible with Apply disabled. After restoring −3 mm, Apply, Save, and reopening showed the same valid volume and saved face references. Hosted tests covered independent end-reference repair, retained preview identity, Undo and Redo, and upstream thickening that moved the bore floor from Z = 7 to 11 mm.

## Keep an open hole dimension through drawing regeneration

In the native **Hole Dimensions** editor, picked the first center of a Horizontal Spacing dimension. Changed the linked bore diameter from 5.2 to 5.4 mm in the model and returned to the open editor, which retained the pick. The same form retained its two references after omitting one selected opening. It marked the first center unavailable, kept the second, and disabled Add. Choosing a surviving first center restored the 56 mm value, which was added as D1. Hosted checks also verified a linked spacing change from 32 to 42 mm and the first-center repair target.

The three focused Xcode runs passed ten checks in separate temporary DerivedData folders.

The full Xcode suite ran on an isolated snapshot based on `c24dcd1` during separate onboarding work. It finished in 169.44 seconds with 720 passes, three opt-in skips, and zero failures. All native and hosted test instances exited. Managed scratch was empty after cleanup, and MacCad's system temporary and recovery locations matched their starting inventories. The temporary builds, model copies, logs, and result bundles were removed.

## Pan Solid and Sketch from position-only mouse events

In the native bolt-circle part, sent a right drag 64 points right and 35 down. Both sides of the Top-view comparison moved by that amount. A middle drag 44 points left and 28 up moved both panes back by the same amount, with the divider at 50% and the viewport scale unchanged. In the native Sketch canvas, a right drag 49 points left and 32 down moved the grid, line, and spline by that amount. The driver delivered the pointer positions with zero event deltas. The hosted Solid baseline reproduced both failed pans and an unintended move from a late drag after mouse-up. Focused checks verified the repaired gestures, selection, cached geometry, orbit, and cursor-anchored zoom.

## Extend an editable endpoint beside a locked or unsupported curve

In MacCad, clicked the line endpoint beside a spline endpoint about 0.005 mm away. Extend previewed the line to the vertical construction boundary at local X = 10 mm. Applying added a Point on Curve constraint and kept the spline in place. One Sketch Undo restored the original line and its degrees of freedom. The hosted baseline picked an adjacent projected endpoint and refused to extend it. The fix also passed the cases for a genuine tie between an editable line and arc, explicit endpoint selection, and reopening.

## Fit a pitch circle after clustered picks

In the native Pitch Circle tool, selected top edges 22, 23, and 24 from the body list, then added edges 21 and 20 farther around the part. The five rims measured Ø44 mm with the world center at (0, 0, 6) mm. Adding edge 19 identified Rim 6 as outside the circle. Removing it restored the Ø44 mm reading. The same real OCCT plate reproduced a false Rim 4 error before the fix. Hosted checks also passed the tilted circle and placed STEP flange cases.

The focused Xcode runs passed eleven checks in separate temporary DerivedData folders.

The first integrated run exposed an older orbit test that sent a drag without a mouse-down. The test now sends a complete gesture and still checks angle, path reuse, and exact picks. Both focused orbit checks passed. The final full Xcode suite ran on an isolated snapshot based on `7509533` during separate onboarding work. It finished in 135.87 seconds with 722 passes, three opt-in skips, and zero failures. All native and hosted test instances exited. Managed scratch was empty, system temporary and recovery inventories matched their starting state, and the temporary builds, fixtures, results, and pointer driver were removed.

## Finish an interrupted recovery discard

Started MacCad with a marked bolt-circle snapshot and an independent plate snapshot. Startup removed the discarded catalog, package and marker. Recover opened the independent plate with one valid 60 × 40 × 8 mm solid at 19,200 mm³. The hosted baseline left the obsolete packages on disk. Focused Xcode checks verified retry after a held lease, cleanup after the catalog had already been removed, retention of a newer same-session snapshot and an independent snapshot, and existing save conflict and malformed-marker cases.

## Keep an Extrude or Cut preview while replacing its end face

Edited a selected-contour Cut on a 30 × 20 × 10 mm plate. Preview showed 5,928 mm³ with a 2 mm floor. **Pick End Face** showed the input stock, and Escape restored the applicable preview. Picking a vertical face produced an end-plane error, kept the 5,928 mm³ result visible, and disabled Apply. Re-selecting the bottom face and increasing the offset to 3 mm produced 5,937 mm³, which applied successfully. Hosted checks verified that Escape and reselecting the same face reuse the settled geometry, and covered Extrude and Hole reference repair.

## Hatch small section regions at a fixed print scale

Reopened the channel’s saved A3 1:10 shop drawing with its XZ section at world Y = 16 mm. Inspected the one-page native PDF at full page and at 1,800 dpi in the section detail. Each 8 × 8 mm material region contained one diagonal hatch stroke, and the gap remained clear. The sheet retained the 1:10 scale and A3 media box. The hosted regression measured the 2.27-point outlines and verified a hatch through each region. Existing print-scale, section orientation, and dashed hidden-edge checks passed.

The focused Xcode runs passed thirteen checks in separate temporary DerivedData folders.

The full Xcode suite ran on an isolated snapshot based on `92a7f0e` during separate onboarding work. It finished in 169.14 seconds with 725 passes, three opt-in skips and zero failures. All native and hosted test instances exited. Managed scratch was empty, the system temporary and recovery inventories matched their starting state, and the temporary builds, fixtures, PDF, renders and results were removed.

## Restore the extrusion preview after canceling Edit Profile

In MacCad, edited a 60 × 40 mm plate and previewed an extrusion at 10 mm and 24,000 mm³. **Edit Profile → Cancel Sketch** returned the ready preview. A zero distance then showed the distance error, retained the 24,000 mm³ preview, and disabled Apply. Canceling **Edit Profile** again restored the error and the same previous result. Correcting the distance to 11 mm restored Apply at 26,400 mm³. The hosted baseline rebuilt a ready preview and dropped it after returning to the invalid draft. The focused tests verified identical solid identity on cancel and a fresh evaluation after committing a real profile edit, including the existing downstream review and Revolve repair workflows.

## Reject an exact half-turn sketch duplicate

Opened a centered 200 mm construction line in Sketch. With two instances and a 90° sweep, Circular Sketch Pattern previewed the perpendicular copy. At 180°, the inspector identified instance 2 as coincident, kept the perpendicular preview visible, and disabled Apply Pattern. A −90° sweep restored Apply, and one Sketch Undo removed the pattern. The hosted baseline showed displacement from the half-turn calculation and accepted the duplicate. The fixed checks covered both half-turn signs, exact preview retention, copy identity through Undo and Redo, and a named pattern that drives a through Cut.

## Report an unresolved solid in a partial STEP product

Opened a STEP product containing a 10 × 10 × 2 mm plate and a named stud with a missing shell. MacCad reported **1 valid · 1 skipped** and named **Plate / Broken Stud (unresolved geometry)**. Cancel left the window empty. Reopening and choosing **Import Valid Bodies** produced only the 200 mm³ plate, and one Undo removed it. The hosted baseline imported the plate without asking. The revised checks verified Cancel preserves an existing document, confirm adds one undoable import, and each of three repeated placements names the skipped solid under its own assembly path. The failed-only product still reports one empty shape and publishes no body.

The focused Xcode runs passed fifteen checks in separate temporary DerivedData folders.

The full Xcode suite ran on an isolated snapshot based on `f6be593` during separate onboarding work. It finished in 170.13 seconds with 727 passes, three opt-in skips and zero failures. All native and hosted test instances exited. Managed scratch was empty, the system temporary and recovery inventories matched their starting state, and the temporary builds, fixtures and results were removed.

## Keep planar-operation previews while replacing references

In MacCad, Split Body previewed two 9,600 mm³ halves of a 60 × 40 × 8 mm plate. **Pick Planar Face** showed the input plate. Escape returned to the ready preview. Selecting the exterior right face with the prior positive offset failed because the plane did not cross the stock. Both 9,600 mm³ halves stayed visible with Apply disabled. An offset of −20 mm recovered the preview at 12,800 mm³ and 6,400 mm³. Apply published two solids and one Undo restored the original plate. The hosted baseline rebuilt the same cut on Escape and dropped both preview solids after the rejected pick. The fixed tests checked exact solid reuse after canceling a split or an alignment pick and after picking the same alignment reference.

## Repair an ineligible downstream Draft wall

Reopened a plate where **First Draft** had changed the wall used by **Draft to Repair**. The latter was Blocked and showed First Draft as the upstream cause. **Replace Reference** kept Neutral Face 5 and identified Draft wall 1 as ineligible. Removing that unavailable wall and choosing Face 4 previewed 6,884.437 mm³. Apply made the feature Valid. Undo restored the blocked state, Redo restored the repaired solid, and save and reopen retained the repair and volume. The hosted baseline classified the feature as Failed without the exact input index. The fixed checks verified the wall index, repair, and independent model results.

## Keep adjacent hole center marks clear of numbered badges

Reopened the A3 1:1 drawing with **Center Marks** enabled and exported its native PDF. The full-page render retained the two-hole callout and D1 at 20 mm from the left bound. In the detail render, P1 sat clear of the neighboring hole and both crosses were legible. In the hosted baseline, P1 covered the adjacent standalone center mark. The fixed test verifies that the badge clears the cross and that turning Center Marks off retains the original badge position.

The focused Xcode runs passed fifteen checks in separate temporary DerivedData folders.

The full Xcode suite ran on an isolated snapshot based on `a02f225` during separate onboarding work. It finished in 171.30 seconds with 731 passes, three opt-in skips and zero failures. All native and hosted test instances exited. Managed scratch was empty, system temporary and recovery inventories matched their starting state, and the temporary builds, fixtures, PDF, renders and results were removed.

## Keep Fillet and Revolve previews while picking references

In MacCad, a 5 mm Fillet on the top perimeter of a 60 × 40 × 8 mm plate previewed 18,174.926 mm³. **Add Face Edges** showed the input plate and Escape restored the preview. Adding the bottom perimeter caused a topology validation error. The previous volume stayed visible with Apply disabled. Reducing the radius to 2 mm previewed 18,862.773 mm³. Apply produced a valid Fillet and Undo restored the plate.

A 90° Revolve around the stock edge at X = 0 previewed 197.392 mm³. Escape restored the result after opening the axis picker. The opposite stock edge crossed the profile and made Apply unavailable. The 197.392 mm³ solid remained visible. Picking the original edge and applying produced a valid Revolve. Both new hosted tests failed on the baseline and passed on the fix, which reused the same solid after canceling the pick or rejecting a replacement.

## Compare original and replacement references

The native Metal render showed the suppressed support at Z = 5 mm in dashed magenta and the replacement at Z = 14 mm in cyan. **Preview Repair** rebuilt the dependent 144 mm³ extrusion from Z = 16 to 19 mm, including the existing 2 mm sketch offset. Changing the face retired its proof. Apply preserved sketch constraints, feature and body IDs, and the repaired result through Undo, Redo, and native reopening. A support that broke the dependent Join left Apply unavailable and the document unchanged.

Reducing a pocketed stock's height recovered the lost circular Fillet edge from recent Undo geometry. Inspecting a different edge drew the cyan replacement before assignment. Preview and Apply rebuilt the Fillet as one edit. After reopening the blocked package, MacCad showed no original edge without a matching Undo snapshot.

All nine focused Xcode checks passed. The December 12, 2026 full suite reported 1,221 passes, three opt-in skips, and zero failures in 323.22 seconds of testing. Source, recovery, and MacCad `/tmp` inventories matched. All test instances exited, managed scratch was empty, and the temporary AppKit state was removed.

### Repair through local MCP

The stdio harness discovered the repair tool, paged choices from the feature's earlier history, and opened the same native repair editor. The face repair rebuilt the 144 mm³ body at Z = 14–17 mm. Applying committed one edit and kept the sketch, feature, and body IDs. Undo restored the blocked sketch, and Redo and native reopening restored the repaired body. The Fillet fixture repaired a lost pocket-floor rim with a top stock edge and rebuilt 11,432.453 mm³. Stale revisions, repair IDs, and proof IDs were rejected. Cancel preserved the committed manifest.

The hosted app rendered the stdio-driven preview and confirmed that closing the native editor retired its proof. A manual edge pick updated the open MCP repair, and changing the Fillet radius made the earlier proof unavailable. All four focused Xcode checks and the complete stdio harness passed. The December 12, 2026 full Xcode suite reported 1,222 passes, three opt-in skips, and zero failures in 314.30 seconds of testing. Source, recovery, and MacCad `/tmp` inventories matched. All test instances exited, managed scratch was empty, and the temporary AppKit state was removed.

## Preserve the shoulder of an oblique counterbore

In MacCad, editing a rectangular pair of To Face holes with Ø8 mm shafts and Ø12 × 2 mm counterbores to an end offset of 0.178438225 mm produced a 37,243.844 mm³ plate. An offset of 0.179332652 mm identified the clipped shoulder at Column 1, Row 1, kept the previous volume visible, and disabled Apply. Restoring the valid offset, applying, saving, and reopening kept the Hole and the sketch attached to its floor valid at the same volume.

The hosted run verified an upstream end-plane edit, exact cut volume, Undo and Redo, and persistence of the floor reference. A probe through the geometry bridge confirmed that the baseline rejected a shoulder with 0.0005 mm of clearance and 1.0005 mm of shaft beyond the entrance. The fixed bridge also rejected a clipped shoulder and a shaft below its minimum depth.

## Fit the visible part of a sectioned spline

In MacCad, **Fit Selection** framed the visible tip of a cubic spline at an XZ section offset of 119.99 mm. At 125 mm, the entire spline was clipped and Fit Selection was disabled. Opening Blueprint at the same offset restored Fit Selection through the uncut pane. The hosted tests checked the curve's bounds and its intersections with the cut, including a tangent section and a surviving tip between the old sample points. Both new tests failed on the baseline and passed on the fix.

The three focused Xcode runs passed eleven checks in separate temporary DerivedData folders.

The full hosted Xcode suite ran on a snapshot of `1b22549` with these changes during separate onboarding work. It finished in 172.07 seconds with 736 passes, three opt-in skips and zero failures. All native and hosted test instances exited. The project scratch folders were empty, and the system temporary and recovery folders had no new entries after cleanup. The disposable documents, isolated build and test results were removed.

## Keep Draft Faces and Boolean previews while revising selections

In MacCad, a 5° taper on the wall of a Ø12 × 18 mm cylinder previewed 1,548.183 mm³. **Pick Walls** showed the input cylinder. Toggling off the wall and pressing Escape restored the wall, preview and enabled Apply. Toggling it off and choosing **Done Picking Walls** kept the 1,548.183 mm³ taper, disabled Apply and displayed **Choose at least one wall to taper**. Selecting the wall again recovered the preview. Changing to 6° produced 1,461.32 mm³, and Apply and Undo both kept the Draft Faces feature valid.

A 10 × 10 × 10 mm stock body and two cutters previewed a 924 mm³ Boolean Cut. With **Pick Tools** open, removing one tool and pressing Escape restored both tool rows and the ready 924 mm³ preview. Apply left one target body.

The two hosted regressions failed on the baseline because canceling or completing the restored selections started another preview or dropped the previous solid. The four focused checks passed with the fix. They verified exact solid reuse for unchanged selections and a fresh preview when the angle changes during wall picking. They also checked existing Draft wall repair and multi-tool Boolean replay.

The full hosted suite ran on a snapshot of `6a5260f` with these changes during separate onboarding work. It finished in 137.19 seconds with 736 passes, three opt-in skips and zero failures. All native and hosted test instances exited. The test scratch folders were empty, the system temporary and recovery inventories matched the baseline, and the disposable fixtures and results were removed.

## Keep the last valid preview when changing target bodies

In MacCad, cutting an 8 mm deep Ø6 mm pocket through a 40 × 30 × 8 mm plate previewed 9,373.805 mm³. The target picker showed both input plates. Escape returned to the ready preview. Clicking the separate plate outside the profile reported that the cut removed no measurable volume, left the 9,373.805 mm³ result visible, and disabled Apply. Selecting the original plate recovered the Cut. Apply produced a valid feature and Undo restored the stock.

An existing 4 mm Fillet previewed 9,462.655 mm³. Changing the target to a 3 mm plate left the new plate visible with its first missing edge slot active. Picking the new front top edge retained the 9,462.655 mm³ preview and reported the invalid radius. Changing the radius to 1 mm made Apply available and applied the Fillet to the thinner plate. Undo restored the original result.

Both new checks failed on the baseline. An initial test fixture used the original body twice and stopped the hosted test. The corrected fixture reproduced the preview loss. The first full run exposed a stale repair marker after all legacy tangent edges had been replaced. The final focused run passed eight checks, including legacy Fillet and Chamfer repair, exact reuse of the Cut solid after Escape and reselecting the same target, Thread selection, Sweep replay, and Boolean target and tool handling.

The final full Xcode suite ran on a snapshot of `59556c8` with these changes during separate onboarding work. It finished in 138.21 seconds with 738 passes, three opt-in skips and zero failures. All native and hosted test instances exited, project scratch was empty, and the system temporary and recovery inventories matched the baseline. The disposable models, test results, and the test fixture's crash report were removed.

## Verify scaled holes in Blueprint and shop drawings

MacCad reopened a plate with three countersunk holes, one omitted bolt-circle position, two Scale Body features, and a Move / Rotate between them. Blueprint placed its leader on a visible rim and reported three Ø6 mm through holes, Ø12 mm countersinks at 90°, and a Ø36 mm pitch circle. The saved drawing reported center dimensions of 45 mm from the left edge and 36 mm between the selected openings.

Changing the named scale factor from 2 to 3 refreshed the open drawing to three Ø9 mm through holes, Ø18 mm countersinks, a Ø54 mm pitch circle, and 67.5 mm and 54 mm center dimensions. Save and reopen retained the second version and its layout. Both native exports produced one A3 page. The rendered pages showed a leader touching a visible rim, the pitch centerline through the three centers, and a hatched section. PDFKit confirmed the callout and dimension text in both files.

The focused tests checked two cumulative scales, rotation and translation between them, stable saved dimension references, Blueprint rim picking, the PDF, and Undo, Redo and reopen. A separate focused hosted run verified a scaled oblique To Face counterbore pair. A rib below the stop plane and a clear roof preserved verification. A flush pin suspended from the roof invalidated the cavity even though the original bore walls survived. Disabling only the scaling of the inspection cutters in that isolated build failed the pin assertion.

The full Xcode suite ran on a snapshot of `0ee921e` with these changes during separate onboarding work. It finished in 155.85 seconds with 740 passes, three opt-in skips and zero failures. All native and hosted test instances exited, project scratch was empty, and system temporary and recovery folders had no new entries after cleanup. The disposable models, PDFs, rendered pages, isolated build and test results were removed.

## Verify inherited holes on independent body copies

In MacCad, isolating a rotated copy of a mirrored plate put the original **Mounting Holes** Blueprint callout on the copy’s visible rim. Its sheet showed three Ø4 mm through holes, Ø8 mm countersinks, a Ø20 mm pitch circle, a −90° step and a −180° sweep. The location from the bottom edge measured 26 mm and the spacing measured 20 mm. The original plate received a separate Hole after the copy features, at a later position in the history.

Changing the named source diameter to 6 mm refreshed the open sheet for the copy. Its native one-page A3 export showed the Ø6 mm callout, the two dimensions, the reflected pitch centerline, and a hatched section. The updated drawing and its center mark and bolt-circle settings survived a cold reopen. Opening a disposable copy with a later cut through an entrance exposed a cavity error for **Mounting Holes** and disabled PDF export.

The hosted tests verified circular and rectangular copy placement, mirror parity, later source edits, saved dimension IDs and reopen. A roof held clear of a reflected entrance preserved verification. Adding a flush pin suspended from the roof blocked the Hole even though the pin touched none of the bore walls. A scratch-only geometry probe that omitted reflection of the inspection solids failed to detect that obstruction. The first app test run also found a target lookup that skipped Cut commands with a profile before the target. The focused rerun passed after the lookup was corrected.

The full Xcode suite ran on a snapshot of `77dda06` with these changes during separate onboarding work. It finished in 156.23 seconds with 741 passes, three opt-in skips and zero failures. The native and hosted test instances exited. Test scratch was empty and the system temporary and recovery folders had no new entries after cleanup. The disposable models, PDF, render, source snapshots, isolated build and result bundles were removed.

## Hole callouts on joined body copies

In MacCad, a joined Mirror Body followed by a joined rectangular Body Pattern produced a single plate with four Ø4 mm through holes and Ø6 mm counterbores 1 mm deep. The saved drawing placed a separate numbered leader at each opening. Changing `tile_pitch` from 40 to 38 mm updated the saved center spacing to 38 mm and the plate width from 80 to 78 mm. A cold reopen retained the updated values. The rendered one-page A3 PDF showed four leaders and counterbore rows, two numbered dimension endpoints, and the hatched section. PDFKit confirmed the new spacing, width, and four counterbore notes.

A disposable copy with a cut through one rim kept the three verified callouts. The drawing identified **Mounting Hole · Row 1, column 2**, marked the affected center spacing unavailable, and disabled **Export PDF**. The hosted checks also verified that a 25 mm pattern pitch filled two openings while leaving the other two verifiable, and that the saved dimension kept its source and copy identities through an edit and reopen. Native OCCT probes verified cavity witnesses with rectangular and circular patterns and a mirror, including rejection of a filled bore.

The full hosted Xcode suite ran on `9e572a6` plus this milestone in an isolated source snapshot during separate onboarding work. Wall time was 157.09 seconds with 743 passes, three opt-in skips, and zero failures. All native and hosted test instances exited. Project scratch was empty, and the system temporary and recovery inventories matched their baselines after cleanup. The disposable models, PDF, render, source snapshot, and Xcode results were removed.

## Blueprint callouts on joined body copies

On a single joined plate with two mirrored bolt circles, selecting **Mounting Bolt Circle** showed three Ø4 mm through holes, Ø8 mm countersinks at 90°, and a Ø12 mm pitch circle with a +90° step and +180° sweep. The callout stayed when selection cleared after pinning it. Changing `bore_diameter` to 5 mm updated the pinned text and the plate.

On a disposable copy with a cut through an original rim, Blueprint showed no Hole callout while its pane contained only the original openings. Widening the pane to reveal the reflected set placed the leader on an intact rim. The label read **Reflected copy** and showed −90° step and −180° sweep. Suppressing the cut restored the +90° step and +180° sweep on the original rim.

Five focused hosted tests passed. They verified the joined rim and angular sign, occlusion of one or both groups, an invalid original cavity, named dimension replay, Undo, Redo, and persistence. The same run checked existing Blueprint cavity validation and leaders, and shop drawings of scaled and joined copies.

The full hosted Xcode suite ran on an isolated snapshot of `ec9375f` with this milestone during separate onboarding work. It finished in 157.64 seconds with 744 passes, three opt-in skips, and zero failures. The native and hosted apps exited. Project scratch was empty and the system temporary and recovery inventories matched their baselines after cleanup. The disposable documents, source snapshot, and Xcode results were removed.

## Blueprint draft and finish callouts on body copies

MacCad displayed three surviving tapered pockets on a 144 × 24 × 12 mm joined strip after the original pocket was filled. In the top Blueprint pane, selecting **Draft Pocket** placed its 10° leader on the remaining patterned pocket. After pinning the callout, framing a reflected pocket moved the leader onto its wall. Applying `pocket_taper = 14 deg` updated the pinned label to **Draft 14°** in the same close-up view.

A second document had a source body, a mirror, and a patterned copy scaled by two. With the scaled copy in Blueprint, selecting **Fillet** marked its curved face **R 3 mm**, and selecting **Chamfer** marked the opposite bevel **Chamfer 4 mm**. The original feature inputs were 1.5 mm and 2 mm.

Seven focused hosted checks passed. They included the four exact drafted wall centroids on a nested joined pattern and mirror, rejection of a filled pocket, a named taper edit and reopening, and the two scaled finish labels on the correct faces. A native OCCT probe also checked independent translations and reflections, rejected an internal mirror seam and a mismatched copy scope, and verified that cutting off one end removed only that copy's face reference.

The full hosted Xcode suite ran on an isolated snapshot of `18bb9f7` plus this milestone during separate onboarding work. It finished in 151.26 seconds with 746 passes, three opt-in skips, and zero failures. All native and hosted test instances exited. Project scratch was empty and the temporary and recovery inventories matched their baselines. The disposable models, source snapshot, and Xcode results were removed.

## Shop-drawing thread callouts on body copies

MacCad opened a plate with two mirrored pairs of internal M10 × 1.5 threads. The drawing attached four separate leaders and reported two right-hand and two left-hand threads, each 4.5 mm long. Applying `tile_pitch = 38 mm` moved the copied start coordinates from X 50 and 30 mm to X 48 and 28 mm. The plate width changed from 80 to 78 mm. The native one-page A3 PDF showed all four updated leaders, both handedness labels, the hatched section, and the sampled linework note. PDFKit verified the handedness counts and new start coordinates.

On a disposable part with 0.5 mm removed from the top of one patterned tile, the drawing identified **Insert Thread · Row 1, column 2**, omitted the stale specification, and disabled **Export PDF**. The other three notes and leaders stayed visible.

Four focused Xcode tests passed. They checked the copied start coordinates and entry arcs, handedness, named pitch replay and reopening, diameter, pitch, and length after scaling, and the damaged-occurrence export block. Nine standalone OCCT checks exercised disjoint and overlapping joins, reflection, scaling, and machining near and away from the thread. A copied thread survived remote machining even when the operation changed a surrounding cap, and was rejected when machining cut through the thread or a join filled it.

The full hosted Xcode suite ran on an isolated snapshot of `555bf67` plus this milestone during separate onboarding work. It finished in 169.82 seconds with 747 passes, three opt-in skips, and zero failures. All test instances exited. Project scratch was empty, the temporary and recovery inventories matched their baselines, and the disposable documents, PDF, render, source snapshot, and Xcode results were removed.

## Shop-drawing thread callouts after Split Body

In MacCad, splitting the mirrored thread plate at `parting_line = 0 mm` produced two 20 × 16 × 8 mm halves. **Negative Half** showed one left-hand M10 × 1.5 thread at X −10 mm, and **Positive Half** showed one right-hand thread at X 10 mm. Both notes reported a 4.5 mm threaded length. The two native A3 exports each rendered as one page with one matching leader, and PDFKit confirmed the expected handedness and start coordinate on each sheet.

Moving `parting_line` to 12 mm cut through the original thread. Both drawings identified **Split Thread Tiles** as crossing the threaded region, dropped that thread's specification, and disabled **Export PDF**. The negative half continued to show its intact left-hand thread. Undo restored export eligibility.

The focused hosted checks covered Keep Both, Keep Positive, Keep Negative, Undo and Redo, cold reopening, and an axial split that leaves both threads entirely in the upper half. The regression also checked the cached split plane in a history prefix and the two thread start coordinates after a downstream move. Eighteen standalone OCCT checks verified retained, discarded, and intersecting cases, including oblique and scaled threads, contact with the inspection envelope, and actual split solids.

The full hosted Xcode suite ran on an isolated snapshot of `a76b966` with this milestone during separate onboarding work. It finished in 173.92 seconds with 748 passes, three opt-in skips, and zero failures. All native and hosted test instances exited. The temporary and recovery inventories matched their baselines after cleanup, project scratch was empty, and the disposable models, PDFs, rendered sheets, source snapshot, and test results were removed.

## Shop-drawing patterned hole callouts after Split Body

MacCad split an 80 × 30 × 8 mm plate with four Ø4 mm through holes and Ø8 mm counterbores. At X 40 mm, each half reported two verified holes from the source grid. The negative half kept its saved 20 mm center spacing. Moving the split to X 45 mm changed the positive half's saved edge-to-center dimension from 10 to 5 mm and kept its 20 mm center spacing. Both native one-page A3 exports rendered with the retained count, center marks, dimensions, and hatched section. PDFKit confirmed the printed quantities and dimensions.

At X 51 mm, both sides named **Mounting Holes · Row 1, column 3** as changed and disabled **Export PDF**. The two intact holes on the left and one intact hole on the right kept their specifications. The right half's dimensions that used column 3 were unavailable. Undo restored its 5 mm and 20 mm dimensions and enabled export.

The hosted regression checks that a split past column 3 removes the cavity warning from the right half while leaving its missing dimension endpoint available for repair. It also verifies original position identities through partial patterns, an authored omission, and save and reopen. Fourteen standalone OCCT checks covered intact neighboring holes, a bisected counterbore, an axial cut, a pointed blind bore, oblique To Face guards, and split verification after moving, reflecting, and scaling.

The full hosted Xcode suite ran on an isolated snapshot of `1471b51` with this milestone during separate onboarding work. It finished in 175.20 seconds with 749 passes, three opt-in skips, and zero failures. Test app instances exited and project scratch was empty. The system temporary and recovery inventories matched their baselines after the disposable models, PDFs, rendered sheets, source snapshot, and test results were removed.

## Blueprint hole callouts after Split Body

In the native Top view, Blueprint showed two verified holes on the right half of an 80 × 30 × 8 mm plate split at X 40 mm. The callout showed Ø4 mm through holes, Ø8 mm counterbores 1 mm deep, and the original 20 mm grid spacing. After pinning the callout and clearing the feature selection, dragging the divider moved its leader to a visible hole on the left half. Moving `parting_line` to 51 mm and returning the divider to the center reduced the right half's verified count to one. Undo restored the two-hole callout.

Five focused hosted tests passed. The close-up regression found the visible arc of the bisected counterbore and verified that the callout anchored only to the intact hole on that half. The same regression checked both halves at the original split and verified Undo and Redo.

The full hosted Xcode suite ran on an isolated snapshot of `77b0daf` with this milestone during separate onboarding work. It finished in 174.32 seconds with 750 passes, three opt-in skips, and zero failures. The native and hosted test instances exited, test scratch was empty, and the system temporary and recovery inventories had no new entries after cleanup.

## Blueprint finish and draft callouts after Split Body

In native MacCad, the pinned **Chamfer 1.5 mm** callout moved from the right half to the left as the divider exposed the left half. Selecting Front Fillet showed **R 2 mm** alongside it. Editing Split Plate to **Keep Positive** moved both leaders onto the remaining body. In Left view only the cut cap faced the camera and both labels disappeared. Undo restored both halves and their callouts in Top view.

Seven focused hosted checks passed. They verified the picked fillet and chamfer faces and their exact areas, the distinct cut cap, Keep Positive, Undo, and save and reopen. They also checked that Draft Faces and tapered Extrude leaders pick the original sloped wall on either half. With the divider at the split, the face leader stayed inside the drawable Blueprint pane.

The full hosted Xcode suite ran on an isolated snapshot of `2575428` with this milestone during separate onboarding work. It finished in 167.96 seconds with 752 passes, three opt-in skips, and zero failures. All test app instances exited, project scratch was empty, and the system temporary and recovery inventories had no new entries after cleanup.

## Blueprint face leaders at close zoom

In native MacCad, selecting the cylindrical wall of a 64 mm disk showed its exact diameter in Blueprint. The pinned **Ø64 mm** leader stayed on the wall at close zoom and through a pointer orbit after selection was cleared. The label disappeared in Top view, where the wall is edge-on, and returned in Isometric.

Seven focused hosted checks passed. The new regression isolates a piece of cylindrical wall beyond the coarse mesh silhouette and verifies that the diameter leader picks the same face on the refined mesh at 1× and 2×. A thin covering solid blocks the leader at both scales. The focused checks also covered orbit mesh reuse, countersink visibility, and the end-on Split Body cap.

The full hosted Xcode suite ran on an isolated snapshot of `ac0c571` with this milestone during separate onboarding work. It finished in 165.72 seconds with 753 passes, three opt-in skips, and zero failures. All test app instances exited, project scratch was empty, and the system temporary and recovery inventories had no new entries after cleanup.

## Reversing a linked dimension drag at its limit

In native MacCad, dragging the Extrude draft angle from `wall_angle = 28 deg` past its upper limit held the Blueprint preview at **30°**. Returning the pointer to its starting position restored **28°**, the exact `wall_angle` expression, and the original 15,990.06 mm³ volume. A separate one-step drag previewed **29°** and applied normally. Undo and Redo restored **28°** and **29°**, respectively.

Eight focused hosted checks passed. They exercised both draft limits, the uncommitted geometry during reversal, and coarse and fine steps within the same drag. The checks also covered linked Hole dimensions, sketch dimensions, and parameter previews.

The full hosted Xcode suite ran on an isolated snapshot of `27662ea` with this milestone during separate onboarding work. It finished in 190.01 seconds with 755 passes, three opt-in skips, and zero failures. All test app instances exited, project scratch was empty, and the system temporary and recovery inventories had no new entries after cleanup.

## Review when a blocked feature's cause changes

In native MacCad, Pocket Floor Fillet initially identified Pocket Cut as the producer of its missing edge. Retargeting Raise Workpiece from Transfer Block to Pocket Plate kept the fillet Blocked and opened **Downstream Features**. The review named Raise Workpiece as the operation consuming the target body version. **Current** and **Proposed** showed the two workpiece placements before committing. **Cancel Change** retained the missing-edge cause. **Keep Edit** published the new cause, which Undo and Redo switched along with the target. After saving and reopening, previewing the reverse target change opened the review with Pocket Cut and the missing edge as the proposed cause.

Eight initial focused hosted checks passed. Four final focused checks confirmed that retargeting requires confirmation, that an unrelated adjustment leaves the existing issue out of review, and that changing a feature's name or switching between Join and Cut can keep the same blocking reference without requiring another confirmation. Save and reopen retained the new blocker. The initial focused suite also covered feature history moves and insertions, separate reference repair, and parameter previews.

The final hosted Xcode suite ran on an isolated snapshot of `ff49474` with this milestone during separate onboarding work. It finished in 157.00 seconds with 756 passes, three opt-in skips, and zero failures. All test app instances exited, project scratch was empty, and the system temporary and recovery inventories had no new entries after cleanup.

## Applying an unchanged preview preserves history

In native MacCad, applying an unchanged **8 mm** linked extrusion closed the editor with Undo still disabled. Applying a scrub to **11 mm** committed the expression `plate_height + 3 mm`. After Undo restored **8 mm**, applying another unchanged preview kept Redo available. Redo restored the **11 mm**, **2,200 mm³** solid. The saved package contained revision 6 and the linked expression, accounting for the original revision 3, the change, Undo, and Redo. The final build repeated the sequence from **11 mm** to **14 mm** and saved the expected revision 9.

The hosted regression also returned a live scrub to the original expression and verified that Apply preserved the revision, the committed solid, and the Redo branch. Five final focused checks passed, including Finish Sketch after a rejected width edit and the existing tests for obsolete previews and downstream review.

The final hosted Xcode suite ran on an isolated snapshot of `f392ce7` with this milestone during separate onboarding work. It finished in 156.07 seconds with 757 passes, three opt-in skips, and zero failures. All test app instances exited, project scratch was empty, and the system temporary and recovery inventories had no new entries after cleanup.

## Shop Drawing follows a body inspector request

With Lower Duct open on its saved A4 layout, choosing **Shop Drawing…** from Upper Duct's inspector switched the existing companion window to Upper Duct. A native PDF export produced one A3 landscape page titled **Upper Duct - Shop Drawing**. Switching back restored Lower Duct's A4 layout. Reopening the same body kept its unsaved Hidden Edges choice.

The Upper Duct sheet stayed listed as unavailable after suppressing **Split Duct at Assembly Joint** and disabled PDF export. Undo restored the upper half, refreshed its sheet, and enabled export. Six focused hosted checks passed, covering body-specific layouts, preview zoom, split-body verification, and coordinated PDF replacement.

The full hosted Xcode suite ran on an isolated snapshot of `d655f05` with this milestone during separate onboarding work. It finished in 156.49 seconds with 757 passes, three opt-in skips, and zero failures. All test app instances exited, project scratch was empty, and the system temporary and recovery inventories had no new entries after cleanup.

## Unsaved shop drawing layouts follow their bodies

In the native split-duct example, switching bodies originally reset Lower Duct from Letter with Hidden Edges to its saved layout. With the fix, Lower Duct kept Letter and Hidden Edges after choosing Upper Duct in the companion and returning through the solid inspector. Its unfinished `23.5 mm + ` section expression returned to the field and disabled PDF export. Setting the position to 24 mm enabled export. Upper Duct retained its own Tabloid layout and Center Marks when selected again.

Six focused hosted checks passed. They covered independent body drafts, merging untouched saved settings, retaining pending section text across display-unit changes, dropping it when the authoring units or section axis change, document identity, and existing drawing preview and export behavior.

The full hosted Xcode suite ran on an isolated snapshot of `6ca137b` with this milestone during separate onboarding work. It finished in 156.87 seconds with 758 passes, three opt-in skips, and zero failures. All test app instances exited. Project scratch was empty, and the system temporary and recovery inventories had no new entries after cleanup.

## Command Search quick insert and exact matches

In the native bolt-circle flange example, searching for **Hole** with no face selected put the unavailable command first and showed **Select one planar face**. Return kept the palette open. Down Arrow and Return selected **Measure Center Distance** and opened Circle Centers. In Solid, `add fillet` opened the Fillet inspector. In Sketch, the same phrase found **Sketch Fillet** and kept the palette open with the connected-line prerequisite. Escape returned to the draft.

Three focused hosted tests passed. They exercised a Hole quick-insert after selecting a planar face, phrase and keyword matching, the Sketch context, and an exact measurement command with preselection.

The full hosted Xcode suite ran on an isolated snapshot of `14bd84a` with the Command Search changes, excluding concurrent onboarding edits. It finished in 156.11 seconds with 759 passes, three opt-in skips, and zero failures. All test app instances exited. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Replace a missing thread start rim

Opened a disposable metric thread pair with the stud's start rim unavailable. **Replace Reference** kept Cylindrical Wall Face 1 selected and activated the rim picker with a viewport prompt. Clicking the lower rim selected Rim 2. Preview and Apply restored the external M10 × 1.5 thread at 643.928 mm³. Undo returned it to Blocked, and Redo restored the repaired result. After saving and reopening, both threads were Valid. The stud kept the original body ID, wall, and 4.5 mm threaded length linked to `engagement`.

Two focused hosted tests passed. The repair test exercised a missing rim, a persistent rim from the wrong wall, and a wall that was no longer eligible. It checked each blocking input and picker, Undo, Redo, and native package reopen. The other check verified named-length replay on the same shaft, a rejected length retaining the valid preview, and STEP round-trip.

The full hosted Xcode suite ran on an isolated snapshot of `e4b7e0a` with the thread changes, excluding concurrent onboarding edits. It finished in 159.19 seconds with 760 passes, three opt-in skips, and zero failures. All test app instances exited. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Find and edit parameters in a large ledger

Opened a disposable enclosure with 77 named parameters. Searching for **Enclosure height** and **wall thick** found `enclosure_height` and `wall_thickness` below the 72 auxiliary entries. Return in the filter did not start Preview. Each edit survived changing the search. Following **lid_clearance** from **Uses of enclosure_height** cleared the filter, scrolled to the dependent row, and showed its updated 24.5 mm value. **Add Parameter** remained visible with no search results, and Return in its rename popover named the new draft.

With every edited row filtered out, Preview and Apply increased the enclosure height from 26 to 28 mm and the wall from 3 to 3.5 mm, producing 39,030.92 mm³. One Undo restored the original 34,611.734 mm³ solid and Redo restored the changes. After reopening, the enclosure was Valid and the new `inspection_gap` still evaluated `lid_clearance / 2` as 12.25 mm. Five focused hosted tests passed, covering name matching, links and rename, preview and scrub transactions, and native package replay.

The full hosted Xcode suite ran on an isolated snapshot of `09c64b8` with the parameter editor changes, excluding concurrent onboarding edits. It finished in 159.12 seconds with 760 passes, three opt-in skips, and zero failures. All test app instances exited. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Keep historical command inputs in view

On a disposable bolt-circle flange with a downstream 1,000 mm Move, **Edit Feature** had opened the original Hole inputs offscreen. The fixed app framed the earlier flange and its six placement guides. Preview returned to the moved, drilled result. **Show Inputs** returned to the earlier flange, and **Cancel** restored the committed view without adding an undo step.

Changing the shaft diameter from 4 to 5 mm rebuilt the moved flange at 39,698.736 mm³. Undo restored the 40,218.669 mm³ solid, and Redo and save and reopen retained the larger holes and the Valid Move. Hosted checks cover preserving an existing close-up, the perspective camera, moving between the historical inputs and replayed solid, and canceling back to the committed view after framing a moved preview.

In the final native build, a new 1,000 mm Move preview was fitted explicitly. **Show Inputs** and **Cancel** kept the committed flange visible, left its volume at 39,698.736 mm³, and left Undo disabled.

The final hosted Xcode suite ran on an isolated snapshot of `7a68aeb` with the framing changes, excluding concurrent onboarding edits. The build and suite finished in 214.21 seconds with 761 passes, three opt-in skips, and zero failures. All test app instances exited. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## See which Hole pattern positions cut

In the native counterbore grid, Preview showed 3 of 8 cut positions. Row 2, Column 2 was marked Omitted, and the four included positions beyond the plate were marked Misses stock. Entering an invalid 1 mm entrance diameter retained the 42,847.161 mm³ preview, kept the omission marked, and withheld the evaluated outcomes with Apply disabled. Restoring the entrance diameter and rechecking Row 2, Column 2 changed the count to 4 of 8 and the volume to 42,462.882 mm³. Undo and Redo restored the respective volumes.

In the zero-radius circular fixture, the seed cut, instances 2 and 4 coincided with it, and instance 3 stayed omitted. The inspector showed 1 of 4 cut positions. Four focused hosted tests passed, covering exact geometry outcomes, stale preview rejection, stable rectangular and circular omissions, and verified shop-drawing callout replay.

The restored rectangular grid reopened in a fresh MacCad process as Valid at 42,462.882 mm³. Preview again showed 4 of 8 cut positions and zero omissions. The full hosted Xcode suite ran on an isolated snapshot of `e6e3d57` with the Hole changes, excluding concurrent onboarding edits. The build and suite finished in 160.21 seconds with 761 passes, three opt-in skips, and zero failures. All test instances exited. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Keep the last valid Sketch Outline preview

In the native 60 × 40 mm First Plate sketch, a 2 mm inward offset produced a valid linked preview. Entering 21 mm reported that the outline collapsed. The inner outline stayed visible as a muted **Previous preview**, and **Preview** replaced **Apply Offset**. Entering 3 mm produced an applicable preview. Sketch Undo and Redo removed and restored the linked outline in one step, and Finish Sketch rebuilt the 60 × 40 × 8 mm wall at 4,512 mm³.

Editing that linked offset produced a valid 4 mm preview. A subsequent rejected 21 mm edit kept it visible, and Cancel returned to the accepted 3 mm link. Four focused hosted tests passed, covering retained preview geometry and IDs, Apply gating and boundary changes, linked replay, and exact outline validation.

The part reopened in a fresh native process with the 3 mm link and the Valid 4,512 mm³ extrusion. The full hosted Xcode suite ran on an isolated snapshot of `6164d8c` with the outline changes, excluding concurrent onboarding edits. It finished in 158.50 seconds with 761 passes, three opt-in skips, and zero failures. All test instances closed. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Repair Selected Contours without clearing the valid loops

In the native plate fixture, **Replace Reference** showed one selected curve missing from the sketch. **Remove Unavailable Curves** left the outer rectangle checked and a replacement circle unchecked. Selecting the circle and applying rebuilt the 60 × 40 × 8 mm plate at 18,571.681 mm³. Undo restored Blocked, and Redo restored the repaired extrusion with the same body identity.

In a second fixture, turning one rectangle edge into construction made that edge and the other three rectangle edges unavailable as an incomplete contour. The details listed Line 1 as Construction and Lines 2–4 as Incomplete contour. Removing those references kept the separately selected circle and previewed a 628.319 mm³ cylinder. Cancel left the document blocked. Three focused hosted tests passed, covering missing and incomplete contours, preserving selections while a sketch is suppressed, persistent cap repair, and extrusion and revolve replay.

The saved plate reopened in a fresh native process with both contours checked and the Valid 18,571.681 mm³ solid. The full hosted Xcode suite ran on an isolated snapshot of `e047239` with the repair changes, excluding concurrent onboarding edits. It finished in 159.34 seconds with 761 passes, three opt-in skips, and zero failures. All test app instances closed. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Review selected export bodies outside a filter

In the native 100-plate assembly, **Choose Bodies** started with Plate-r0-c0 checked. Filtering for Plate-r0-c1 and using **Select Shown** displayed one row and reported one selected body outside the filter. **Review Selection** cleared search, showed both plates checked, and kept the 400 mm³ total. Unchecking Plate-r0-c0 exported only Plate-r0-c1 to STEP. The exported file opened as one named 10 × 10 × 2 mm solid at 200 mm³.

The same review in STL kept both plates checked. The binary file contained 24 outward triangles, with 200 mm³ per plate and X spans of 0–10 mm and 15–25 mm. The source still selected Plate-r0-c0 and had Undo disabled. Four focused hosted tests passed, covering review without changing body IDs, hidden and isolated bodies, native package assembly paths, and frozen selections through STEP and STL export.

The full hosted Xcode suite ran on an isolated snapshot of `614d327` with the checklist changes, excluding concurrent onboarding edits. It finished in 160.32 seconds with 761 passes, three opt-in skips, and zero failures. All test app instances closed. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Choose a repeated STEP part for a shop drawing

The native Body chooser showed four distinct Stock Child labels and the assembly path to each carrier. A search for an absent carrier displayed an empty result, and Return kept the current body. Typing Carrier D and pressing Return selected Stock Child (4 of 4). Its YZ section read X 54 mm. After saving that layout, the arrow keys selected Carrier C, which showed its own default XY section at Z 5 mm. Filtering for Saved layout and pressing Return restored Carrier D and its YZ section. The package manifest stored the layout against Carrier D’s body ID, and the package reopened in a fresh process with the same body and section.

Four focused hosted checks passed. They covered duplicate names and repeated assembly branches, saved layouts remaining listed after their shapes were suppressed, and unsaved layout choices surviving switches between bodies.

The full hosted Xcode suite ran on an isolated snapshot of `f40ae97` with the drawing changes, excluding concurrent onboarding edits. It finished in 159.36 seconds with 761 passes, three opt-in skips, and zero failures. All test app instances closed. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Repair a failed solid profile after reopening

The native walkthrough opened a disposable plate package with a missing side, an out-of-order three-curve profile, and the source sketch saved as hidden. Selecting **Plate Extrusion** and invoking **Fit Selection** revealed the sketch and framed the two curves ending at the gap. Both appeared in red. The middle curve retained its normal color. **Edit Feature** marked the Profile field immediately. **Edit Profile** carried the same error and highlights into Sketch.

Drawing the missing side snapped to the flagged ends and cleared the diagnostic. **Finish Sketch** returned to the original Extrude with its `plate_thickness` expression. Preview reported a 60 × 40 × 8 mm solid at 19,200 mm³. Undo restored the failed feature and its highlights. Redo restored the plate. A fresh app process reopened the saved solid at the same dimensions and volume, with the source sketch still hidden.

Four focused hosted checks passed, covering the unordered profile, saved-failure diagnostics, sketch repair and cancellation, downstream review, and contour repair. Replacing the deleted line gave the rebuilt solid a new outer-loop provenance key. Undo restored the failed history, and Redo and reopening retained the repaired output identity.

The full hosted Xcode suite ran on an isolated snapshot of `1f51105` with the repair changes, excluding concurrent onboarding edits. It finished in 158.85 seconds with 762 passes, three opt-in skips, and zero failures. All test app instances closed. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

### Guided closing edge

The hosted MacCad app reopened the broken plate and opened its source sketch through **Edit Profile**. It marked both open endpoints and showed the dashed candidate between them. **Preview** verified the closure without changing the sketch or committing a model edit. Cancel discarded the candidate. One **Add Missing Closing Edge** added the line and its two endpoint joins. One Sketch Undo restored the open profile, and Redo restored the same repair.

**Finish Sketch** rebuilt the original extrusion feature as a 60 × 40 × 8 mm solid at 19,200 mm³. Saving and reopening retained the repaired geometry and the sketch's hidden visibility. Native STL retained its world bounds and signed volume of +19,200 mm³.

Escape canceled the standalone sketch's preview while OCCT was held. A fresh check closed the triangle to 150 mm², and Finish Sketch saved it as editable geometry. Focused solver tests accepted unordered lines and arcs, preserved the existing geometry and constraints, enforced the 256-curve limit, and rejected branched, disconnected, crossing, and stale proposals. The two Thin Wall regressions passed on the shared path code.

All six focused tests passed. The full hosted Xcode suite passed 1,203 tests with three opt-in skips and zero failures in 312.50 seconds of testing. The hosted app exited. Build-input and recovery inventories matched, managed scratch and MacCad entries in `/tmp` were empty, and the temporary AppKit window state was removed.

## Locate a failed profile during downstream review

In a disposable 60 × 40 × 8 mm plate, deleting one sketch side and choosing **Finish Sketch** opened **Downstream Features** with Plate Extrusion marked Failed. **Current** showed the original solid. **Fit Profile Issue** switched to **Proposed**, revealed the hidden sketch, and framed the two red curves ending at the gap. Switching to Current and back displayed the same diagnosis. **Back to Sketch** reopened the draft with the same highlights and the open-profile message. Canceling the draft restored the original solid and left the saved manifest byte-for-byte unchanged.

Four focused hosted checks passed. They covered the proposed-only diagnostic, switching comparison views, the handoff to the edited sketch, a section that clips away the issue, and cancellation with an independent solid still present. Existing checks also verified that the review can still fit the current solid and that a canceled review restores the camera.

The full hosted Xcode suite ran on an isolated snapshot of `27019f1` with the review changes, excluding concurrent onboarding edits. It finished in 158.39 seconds with 763 passes, three opt-in skips, and zero failures. All test app instances closed. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Replace one invalid Hole sketch center

A disposable 80 × 55 × 10 mm mounting plate opened with Layout Counterbores failed because its second center was at X 105 mm, Y 21 mm. **Edit Feature** flagged only that row before Preview. **Replace Center** offered the unused circle at X 44 mm, Y 31 mm. After selection, the original first and third circles stayed checked. Preview showed three through counterbores and 1,152.839 mm³ of removed material.

Undo restored the failed center and the 44,000 mm³ blank. Redo restored the holes. The saved manifest kept the replacement in slot two and retained the original body, Hole feature, layout sketch, `bore_diameter` expression, and counterbore dimensions. A fresh MacCad process reopened the plate with three counterbores and a volume of 42,847.161 mm³.

Four focused hosted checks passed. They covered failed and blocked center selection after reopening, the warning after keeping an edit to the layout sketch, rejection of duplicate and noncircular replacements, preserved rim references on the untouched holes, and replay through Undo, Redo, and save/reopen.

The full hosted Xcode suite ran on an isolated snapshot of `9112b1c` with the Hole repair changes, excluding concurrent onboarding edits. It finished in 159.22 seconds with 764 passes, three opt-in skips, and zero failures. All test app instances closed. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Repair a drawing dimension after a part rotation

In a disposable mounting plate rotated 90° about Y, the saved Top dimension D1 reported an unavailable rim and blocked PDF export. **Hole Dimensions → Repair** named the original row 2, column 2 and row 1, column 1 centers. **Use Right View** displayed the same ordered endpoints with a 31 mm horizontal spacing. Cancel left D1 on Top. Repeating the repair and choosing **Update Dimension** restored PDF export. D1’s saved record changed its view and kept its ID, kind, and ordered center references.

The exported and rendered A3 landscape PDF showed D1 in the Right view with P1 and P2 at the chosen rims and a matching 31 mm note. A fresh app process reopened the saved layout and displayed the same drawing. Four focused hosted checks passed. They exercised the exact-view suggestion, the retained references while trying an unavailable view, refusal to substitute for a missing center, Undo and Redo of layout changes, and the print eligibility of the repaired dimension.

The full hosted Xcode suite ran on an isolated snapshot of `87be40b` with the view repair changes, excluding concurrent onboarding edits. It finished in 159.16 seconds with 765 passes, three opt-in skips, and zero failures. All test app instances closed. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Keep the drawing usable when its section is out of range

A disposable 80 × 55 × 10 mm mounting plate opened with the saved `section_level` formula evaluating to Z = 50 mm. The native sheet showed the allowed 0–10 mm bounds, current Top, Front, and Right views, four verified counterbores, and the 56 mm D1 guide. The Section A–A panel reported an unavailable position without drawing a cut line. PDF export was disabled, and **Hole Dimensions** still opened with the same 56 mm reading.

**Use Midpoint** replaced the section expression with a fixed world coordinate at Z = 5 mm. It restored the cut line, hatched section with four clear voids, and PDF export. The rendered one-page A3 PDF displayed the restored section and the original D1 guide and note. The saved package kept the D1 record and the `section_level` document parameter. A fresh MacCad process reopened the same layout and fixed section.

Four focused hosted tests passed, covering literal and formula coordinates outside the part, a missing formula parameter, current orthographic geometry and verified dimensions in an incomplete sheet, and normal section rendering.

The full hosted Xcode suite ran on an isolated snapshot of `854e496` with the section recovery changes, excluding concurrent onboarding edits. It finished in 159.61 seconds with 765 passes, three opt-in skips, and zero failures. All test app instances closed. Project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Fit an exact reading in the Solid viewport

In a disposable copy of the Rounded Aluminum Enclosure, sampling the inside wall in **Wall Thickness** gave a 3 mm reading. **Fit Reading** enlarged the line between its entry and exit markers without changing the reading or the isometric orientation. Opening **Blueprint** and fitting again put both markers and the 3 mm label inside the shaded pane. **Fit** restored the whole enclosure.

Two focused hosted checks passed. The wall thickness check framed the exact OCCT points in perspective, fit only the visible part of the span after a Section cut, left the camera alone when the span was completely clipped, and recovered the full span in the shaded split pane. The witness projection check verified that a Section intersection did not add a measurement marker.

The full hosted Xcode suite took 158.94 seconds on an isolated snapshot with the Fit Reading changes and the previously committed app. It passed 765 tests with three opt-in skips and zero failures. The test app exited, project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Pick only visible sketch curves at the canvas edge

In a disposable First Plate sketch, panning 56 points left moved its vertical side about 4 points beyond the canvas. Clicking just inside the canvas left the selection empty. Dragging from the same spot drew a window marquee. Clicking the visible top span near the border selected that line. **Trim** at the empty location prompted for a curve, and the saved package still contained the original sketch and extrusion.

Four focused hosted tests passed. They checked clipped lines, circles, signed arcs, and cubic splines, the eight-point pick radius, existing marquee and point-drag behavior, and high-zoom curve rendering.

The full hosted Xcode suite took 158.61 seconds on an isolated snapshot of the committed app and these sketch changes. It passed 766 tests with three opt-in skips and zero failures. The test app closed, project scratch was empty, and cleanup restored both system temporary directories and the recovery directory to their pre-test inventories.

## Replace one segment in a connected Sweep

A disposable Hollow Tube Elbow had a redrawn middle arc and an extra branch at the first joint. **Replace Reference** highlighted route position 2. Choosing the branch from that row's menu failed Preview with a tangent-join error. The row's **Pick in Viewport** option highlighted the unused arc. Selecting it rebuilt the 3,862.105 mm³ elbow with the original first and last segments. Apply kept the body identity and the named 1.5 mm `tube_wall` thickness.

Undo returned to the blocked route. Redo restored the solid. Saving and opening the document in a fresh process reproduced the repaired elbow. The saved records retained the body ID, section, other route positions, and wall formula.

Three focused hosted tests passed. They covered ambiguous retracing, a preview rejected for a wrong replacement, cancellation of a viewport pick, exact route order, volume, Undo, Redo, and reopening.

The full hosted Xcode suite took 159.55 seconds on an isolated snapshot of the committed app and this Sweep repair. It passed 766 tests with three opt-in skips and zero failures. All test instances closed, project scratch was empty, and cleanup left no new entries in the system temporary or recovery directories.

## Inspect a failed Loft section over the last valid preview

In a disposable Split Transition Duct, previewing the named 2.5 mm wall succeeded. Entering 6 mm collapsed the R6 corners of Section 3, leaving the previous solid visible and Apply disabled. **Inspect Section 3** focused the rounded 54 × 39 mm source sketch at +36 mm, rotated face-on, and drew its red outline over the retained solid. **Hide Outline** removed the trace. Restoring `duct_wall` restored the 15,101.599 mm³ Lower Duct preview and enabled Apply. Cancel left the saved package byte-for-byte unchanged.

Three focused hosted tests passed. They covered framing the authored section, preserving the exact settled solid and projection across inspection, clearing the outline by changing focus or applying, section ordering, and rejection of malformed profiles.

The full hosted Xcode suite took 159.42 seconds on an isolated snapshot of the committed app and the Loft inspection changes. It passed 766 tests with three opt-in skips and zero failures. All test instances closed, project scratch was empty, and the system temporary and recovery directories returned to their pre-test inventories.

## Save a partly repaired shop drawing

A disposable bolt-circle flange opened with D1 and D2 referencing omitted hole positions and `section_level` placing the cut at Z = 50 mm, outside the 0–14 mm body. In **Hole Dimensions**, replacing D1's second center with Instance 3 kept Instance 1 and produced 38.105118 mm. **Save Layout** committed that repair while the editor still reported D2 and the section as unavailable. The saved package retained both dimension IDs and the original section expression.

A fresh MacCad process opened the same 38.105118 mm D1 with D2 and the section still blocking PDF export. **Use Midpoint** placed the cut at Z = 7 mm. Repairing D2 with Instance 1 gave 54 mm from the left bound. The completed sheet showed both values and opened the native PDF save panel. The test dismissed the panel and closed both app instances.

Three focused hosted tests passed. They covered partial repairs through Undo, Redo, and save/reopen, retaining a missing section expression when changing paper, and leaving PDF export blocked while a saved definition remains unresolved.

The full hosted Xcode suite took 159.45 seconds on an isolated snapshot of the committed app and these drawing changes. It passed 766 tests with three opt-in skips and zero failures. The test app exited, project scratch was empty, and cleanup left no new entries in the temporary or recovery directories.

## Refresh the drawing section without rebuilding the other views

The native Bolt-Circle Flange drawing opened with an XZ section at Y = 0 mm. Switching to XY left the previous sheet visible with **Updating drawing…** and disabled PDF export until the new cut appeared at Z = 7 mm. A reversed YZ cut then showed the section at X = 0 mm, with the cut line in Front. Hidden Edges switched off and on without changing the section or six-hole callout. Saving the layout raised the sheet header from model revision 0 to 1. The saved package changed only the drawing settings and revision.

Four focused hosted tests passed. They checked exact section area and direction on reused linework, unchanged orthographic and isometric outlines and verified rim centers, cut-mesh reuse across a layout-only save, the refreshed PDF header, and cache invalidation on a unit change even with the same solid mesh. The tests also covered canceled preview work and coordinated PDF replacement.

The full hosted Xcode suite took 159.85 seconds with 766 passes, three opt-in skips, and zero failures. The test app exited, project scratch was empty, and the system temporary and recovery directories returned to their pre-test inventories.

## Repair a Revolve axis before a later stock move

A disposable part opened with Turned Profile blocked because its saved stock edge had left the sketch plane. A later Move / Rotate still placed the stock 500 mm along X and 20 mm along Z from its earlier position. **Replace Reference** began picking on the earlier stock. **Fit Axis Choices** framed its eligible edges, and a click from Bottom replaced Edge 6 with Edge 7. The preview rebuilt the 4,523.893 mm³ Revolve with the linked 180° `turn_angle`.

Apply preserved the Revolve body identity and later move. Undo restored the blocked reference, Redo restored the repaired solid, and a fresh native process reopened the part with the new edge. The saved manifest retained the earlier body version, the selected profile, and the angle formula.

Three focused hosted tests passed. They covered matching pick eligibility to the historical viewport, dismissing the picker without changing the reference, applying the replacement through the viewport, preserving the previous preview for an axis that crosses the profile, and save/reopen.

The full hosted Xcode suite took 193.89 seconds with 767 passes, three opt-in skips, and zero failures. All test instances closed, project scratch was empty, and the system temporary and recovery directories returned to their pre-test inventories.

## Pick an end face on hidden Cut stock

The disposable part opened with both bodies hidden. Editing **Pocket To Face** and choosing **Pick End Face** displayed the historical target stock. **Fit End Face Bodies** framed that stock without bringing the second hidden body into view. Clicking a side face produced the direction error and retained the pocket preview with Apply disabled. From Bottom, clicking the original stop face restored Apply.

Changing the End Offset from 2 mm to 3 mm reduced the removed material from 72 mm³ to 63 mm³. The native app saved and reopened the Cut with a 5,937 mm³ result on the original target. The saved package kept both bodies hidden.

Four focused hosted tests passed. They exercised viewport selection on hidden stock, preview retention on cancel and rejection, an unchanged end-face pick, repair with an independent planar stop, a Hole that terminates relative to its entry plane, and target identity for face-terminated Join and Cut.

The full hosted Xcode suite took 193.40 seconds with 767 passes, three opt-in skips, and zero failures. All test instances closed and the project scratch, system temporary, and recovery directories returned to their pre-test state.

## Inspect hidden Boolean operands

The disposable document opened with all four bodies hidden. Editing **Cut Two Openings** showed the blue stock and both amber cutters at their positions before a later Move. **Preview** showed only the two-opening result at 8,640 mm³. **Show Inputs** restored the three operands, and **Fit Operands** framed them. The unrelated fixture stayed hidden.

Clicking Left Cutter during **Pick Tools** removed it. Escape restored both tools and the ready two-opening preview. Repeating the pick and choosing **Done Picking** produced one opening at 9,120 mm³. Undo restored 8,640 mm³. Redo and reopening restored 9,120 mm³. The saved edit retained the original target, Keep Tools, the later Move, and all four hidden flags.

Five focused hosted tests passed. They covered historical operand visibility, exact viewport selection, Escape restoring the ready preview, body roles and names, and replay and repair of a multi-tool Cut.

The full hosted Xcode suite took 194.00 seconds with 768 passes, three opt-in skips, and zero failures. All test instances closed and the project scratch, system temporary, and recovery directories returned to their pre-test state.

## Repair a fixed rim on a hidden alignment fixture

The disposable part opened with **Align Shaft and Bore** blocked and both bodies hidden. **Replace Reference** started picking the fixed rim on the fixture at its earlier position. In Top view, **Fit Reference Bodies** framed the fixture, and a click on the bore selected Edge 14 at Ø 10 mm. The moving Edge 3 at Ø 8 mm stayed assigned. The preview placed the shaft at the selected bore and reported its original 901.7 mm³ volume.

Apply rebuilt the alignment. Undo restored the blocked reference, and Redo and reopening restored the valid alignment. The saved feature kept the named axial offset and twist, the shaft identity, the fixture's later 500 mm move, and both hidden flags.

Four focused hosted tests passed. They covered body-qualified rim choices, exact viewport selection on the historical fixture, downstream support replay, named planar and circular alignment, and restoring the ready preview when the reference is unchanged.

The full hosted Xcode suite took 195.02 seconds with 768 passes, three opt-in skips, and zero failures. All test instances closed and the project scratch, system temporary, and recovery directories returned to their pre-test state.

## Recover from a failed first save or failed copy

In an untitled duplicate of First Plate, changing `plate_thickness` from 8 mm to 12 mm increased the committed volume from 19,200 mm³ to 28,800 mm³. An injected out-of-space error after confirming the first Save panel offered **Save a Copy** and **Cancel**. Cancel left the plate open, and Undo and Redo returned to the 8 mm and 12 mm solids.

The next first-save attempt hit an injected permission error. **Save a Copy** reopened the destination panel. A second failed destination offered the same recovery choices, and retrying to a writable location saved the 12 mm plate. A separate, explicit **Save a Copy** permission failure also offered both choices. Cancel preserved the saved package byte for byte. Neither rejected destination was created, and the original example was intact. A fresh process reopened the saved 28,800 mm³ plate.

Seven focused hosted tests passed. A real read-only folder checked that failed first saves and copies preserve the committed revision, preview, original file binding, and Undo. Other checks exercised conflict handling, same-location rejection, save destination claims, an interrupted staged write, and Reload. The injected native failures were limited to two disposable paths and removed before full verification.

The full hosted Xcode suite took 161.56 seconds with 769 passes, three opt-in skips, and zero failures. All test instances closed. Project scratch, `/private/tmp`, and recovery returned to their pre-test inventories. The system temporary `.LINKS` directory continued to gain empty entries after the suite exited and was left in place.

## Verify counterbore callouts after Boolean Intersect

Intersect trimmed 4 mm from the 80 mm mounting plate, removing 2,200 mm³ while preserving all four bores. In the native app, Blueprint showed the four Ø5.2 mm through holes and the Ø10 mm counterbores at 3 mm deep. The exported single-page A3 drawing retained the callout and the saved 8 mm rim-center dimension from the new right edge.

Moving the named clipping boundary to bisect the right bores reduced the plate width to 68 mm. The native drawing identified the changed cavity, omitted its machining note, marked the saved hole dimension unavailable, and disabled PDF export. Undo restored the four-hole callout and the saved dimension. Three focused hosted tests passed, including exact rim picking, save and reopen, and the adjacent Join and Split workflows.

The isolated drawing and angle test builds overlapped with separate DerivedData paths. The integrated full hosted Xcode suite took 222.32 seconds with 771 passes, three opt-in skips, and zero failures. All test instances closed and the project scratch, system temporary, and recovery directories returned to their pre-test inventories.

## Keep a consumed Union tool’s verified hole callouts

The mounting plate was the consumed tool in a Union with an overlapping pad. The native target retained its own body identity and measured 90 × 55 × 10 mm. Blueprint anchored the four-hole callout to a surviving rim. The exported single-page drawing identified the Mounting Plate tool, showed four Ø5.2 mm through holes with Ø10 mm counterbores 3 mm deep, and retained the saved 22 mm center location from the joined body's left edge.

Changing the pad's named position moved it into both left counterbore seats. The native drawing identified the changed cavity, withheld the machining note and saved center value, and disabled export. Undo, save, and reopening restored the carried-over callout and dimension.

The focused hosted checks covered the exact joined and partially filled volumes, tool reordering, independent drawings when Keep Tools is enabled, and replay through Undo, Redo, and reopening. A repeated Union with the same retained tool left one machining note and kept its original center references. The adjacent Split, Intersect, body-copy, and existing Join checks also passed.

The full hosted Xcode suite took 161.60 seconds with 772 passes, three opt-in skips, and zero failures. All test instances closed and the project scratch, system temporary, and recovery directories returned to their pre-test inventories.

## Keep a consumed Union tool’s verified thread callout

In the native app, a Boolean Union consumed the threaded shaft into its mount. The drawing for the resulting body and the exported single-page PDF showed the M10 × 1.5 external right-hand thread, 6 mm threaded length, and a start 8 mm above the world XY plane. The T1 leader pointed to the visible start rim. The PDF identified the sampled view linework.

Raising the named mount height from 3 mm to 6 mm filled part of the grooves while leaving the start rim visible. The drawing named the affected Thread, withheld its machining specification, and made PDF export unavailable. Undo restored the specification. Saving and reopening preserved it and restored the export control.

The hosted regression also checked the actual fused volume, Redo, replay of the changed cavity after reopening, and the healthy result with the shaft and mount exchanged as Union target and tool.

The full hosted Xcode run took 186.23 seconds with 773 passes, three opt-in skips, and zero failures. The native walkthrough and hosted test processes exited. The repository scratch directory was empty and the system temporary and recovery directories had no new entries after cleanup.

## Keep surviving patterned hole callouts after Boolean Intersect

In the native app, Boolean Intersect kept 57 mm of an 80 mm mounting plate and removed both right-hand counterbores. The single-page A3 PDF showed two Ø5.2 mm through holes with Ø10 mm counterbores 3 mm deep. Its leader touched an intact rim, the note identified the source grid, and the saved dimension from the new right edge to the original left center measured 45 mm.

Changing `trim_x` from −23 mm to −12 mm moved the cut through both right-hand bores. The drawing kept the specifications for the two intact holes and identified the changed cavities in rows 1 and 2 of column 2. PDF export became unavailable. Undo, Save, and reopening restored the 45 mm dimension and export eligibility.

Hosted regression coverage includes exact Blueprint rim picking, removal of all pattern positions, Undo and Redo, reopening, and a missing saved center that blocks export. An oblique intersection also verifies that a position can be absent even when its cavity guard overlaps the retained body's bounding box.

The full hosted Xcode suite took 187.06 seconds with 774 passes, three opt-in skips, and zero failures. The native and hosted test processes exited. The disposable model, exported PDF, source snapshot, and Xcode results were removed. Project scratch was empty and the temporary and recovery directories had no new entries.

## Verify separate blind holes on the same axis

The fixture had a Ø3 mm recess from the lower face and a Ø5 mm recess from the upper face of a 40 × 30 × 10 mm plate. Both were 2 mm deep and shared a centerline. Boolean Intersect kept the upper 5 mm, removing the lower recess through solid material between the two. The committed baseline called the intact upper cavity changed and withheld its annotation.

With the fix, the native app exported a one-page A3 drawing with the upper Ø5 mm × 2 mm specification, its leader anchored at the top rim, and the floor shown in Section A–A. Raising `coaxial_trim_z` from 5 mm to 9 mm removed the upper floor and preserved the rim. The drawing identified the changed cavity and blocked PDF export. Undo, Save, and reopen restored the 5 mm plate, callout, and export eligibility.

Seven focused hosted checks passed. They covered both trim heights, exact volumes and rim geometry, the Blueprint leader, Undo and Redo, reopening, a reused counterbore seat that must still be protected, a pointed blind bore, and a To Face bore.

The full hosted Xcode suite took 186.66 seconds with 775 passes, three opt-in skips, and zero failures. All native and hosted test instances exited. Project scratch was empty, the system temporary and recovery directories had no new entries, and the disposable document, PDF, renders, source snapshot, and result bundles were removed.

## Select closed contours beside attached open sketch geometry

The fixture had a 20 × 16 mm rectangle, a 10 × 10 mm rectangle, a two-segment spur, and an open line connecting corners of the rectangles. The committed baseline offered no closed profile choices. In the fixed native app, **Whole Sketch** reported the branched joint. **Selected Contours** listed both four-curve loops. Clicks on the connector left the selection empty. Clicking the larger outline selected just its four edges.

Preview and Apply produced one 20 × 16 × 6 mm solid with a volume of 1,920 mm³. Save and reopen kept the four selected curve IDs and all eleven sketch curves. A separate disposable copy replaced the selected top sketch edge with a new identity while keeping its geometry. Opening the copy showed the extrusion as Blocked. **Replace Reference** and **Remove Unavailable Curves** let the user choose the repaired loop. Applying and saving restored the 1,920 mm³ solid using the replacement edge and the other three original profile edges. The New Body output received a new identity under the existing outer-loop provenance rule.

Three focused hosted checks passed. They covered branch edits, reference repair and reopening, the existing nested contour repair, two loops that meet at a single corner, a line and arc with shared endpoints, and actual endpoint distances when nearby spur endpoints fall within join tolerance.

The full hosted Xcode suite took 167.16 seconds with 777 passes, three opt-in skips, and zero failures. All native and hosted test instances exited. The disposable models, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty and the system temporary and recovery directories had no new entries.

## Refresh linked sketch geometry before opening a changed support

The committed baseline opened the tilted sketch with the old 20 mm linked line and midpoint-constrained circle at local Y = 10 mm. The hosted regression checked the editor before Finish and reproduced both stale values.

In the native app, a valid 45° change to the third support vertex opened the sketch with the linked line and centered circle already visible, a fully constrained status, and the `projection_lift` formula still evaluated at 2 mm. Finish, save, and reopen preserved the projected 14.142135624 mm line and circle center at local Y = 7.071067812 mm. Choosing the vertical support instead reported **Projected Edge 1** and the 0.001 mm limit, leaving the support controls visible.

Hosted coverage checks the two exact projections before Finish, stable entity and constraint IDs, the named offset, and save and reopen. It also exercises replacing a missing support face when the source edge is unavailable. The editor identifies the failed link, **Make Independent** uses the saved curve, and Finish rebuilds the downstream pin on the replacement face.

The full hosted Xcode suite took 187.17 seconds with 779 passes, three opt-in skips, and zero failures. All test app instances exited. The disposable model, screenshots, test probe artifacts, source snapshot, and Xcode results were removed. Project scratch was empty and the temporary and recovery directories had no new entries.

## Retire Trim and Extend reviews when the sketch changes

The committed baseline kept a staged removal from X = 10 mm to X = 16 mm after a driving edit moved the cutter to X = 12 mm. In the fixed native sketch editor, entering `trim_cutter_x + 2 mm` cleared the red span and its constraint-removal confirmation. The whole 16 mm line and its driving formula remained visible.

Picking the span again highlighted X = 12 mm to X = 16 mm. Confirming removed the Length constraint and left a fully constrained endpoint at X = 12 mm. The saved and reopened sketch retained the named cutter formula and an exact Point on Curve attachment to that cutter.

Hosted tests check that a rejected edit retains a valid review, an accepted edit retires it, and callbacks from retired reviews cannot apply Trim or Extend. Undo and Cancel clear staged feedback while retaining the expected geometry and formulas. After reopening the trimmed sketch, changing the named cutter parameter moved both the cutter and the constrained endpoint to X = 14 mm.

The full hosted Xcode suite took 225.31 seconds with 780 passes, three opt-in skips, and zero failures. All test instances exited and the disposable models, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty and the temporary and recovery directories had no new entries.

## Use matching geometry filters in Measure’s named subshape list

In the native app, a 56 × 32 × 8 mm STEP plate with an Ø8 mm bore offered only Face 5 in **Diameter → Face** and only Edges 13 and 15 in **Diameter → Edge**. Selecting the named wall and then the named top rim each reported 8 mm. **Angle → Planar Faces** omitted Face 5. Selecting Face 1 and Face 2 gave 90° and a 90° supplementary angle. **Straight Edges** offered straight perimeter edges.

On the committed baseline, entering Diameter retained a selected planar cap or straight edge. The hosted regression now verifies that those picks clear, a compatible current STEP ordinal supplies the exact reading, and invoking an ineligible or obsolete row leaves the selection intact. It also checks named Angle rows, selected state across persistent keys and current ordinals, and unchanged document revision and Undo availability.

The full hosted Xcode suite took 195.59 seconds with 781 passes, three opt-in skips, and zero failures. All test instances exited. The disposable STEP part, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty and the temporary and recovery directories had no new entries.

## Frame the Body Pattern support face

In the native app, Circular Body Pattern used the 8 × 8 mm raised pad on a separate 400 × 300 mm plate tilted 30° about Y. With Blueprint open at a 50% split, **Look at Pattern Plane** centered the pad in the shaded pane and made its axes and centroid visible. With Center X initially at 2 mm, **Pick Center on Pattern Plane** snapped a click near the centroid to X = 0 mm and Y = 0 mm and ended picking.

On the committed baseline, the camera target sat 222.117 mm from the selected pad and the face spanned 8.606 points horizontally. The hosted regression checks framing of an earlier face, outward orientation, visibility of all four corners and the centroid in the shaded pane in Perspective, and snapping within the 8-point tolerance. It also checks that framing leaves the pattern draft, settled preview, saved model, and Undo availability intact.

The full hosted Xcode suite took 167.64 seconds with 782 passes, three opt-in skips, and zero failures. All test instances exited. The disposable package, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty and the temporary and recovery directories had no new entries after cleanup.

## Refresh an active tangent spline continuation

In the native sketch editor, a new spline snapped to an existing spline endpoint at X = 2 mm. With **Tangent Join** on, editing the source endpoint to X = 8 mm in the ledger moved the guide to the new endpoint. Clicking just behind that endpoint rejected the collapsed handle and kept the first-handle step active. On the prior build the orange start marker stayed at X = 2 mm and clicking at the live endpoint advanced to control point 2.

A forward handle completed the tangent span. Sketch Undo removed it and Sketch Redo restored it. The saved model contained two cubic spans sharing (8, 0) mm, with Coincident and Tangent at Join constraints referring to the source endpoint and the continuation's start. Both spans reappeared in a fresh native app process.

Hosted regression coverage includes an undefined source tangent, a change in direction with two staged handles, stable join references, Sketch Undo and Redo, and native package replay. The existing connected extrusion and tangent arc checks also passed.

The full hosted Xcode suite took 173.33 seconds with 783 passes, three opt-in skips, and zero failures. All test app instances exited. The disposable package, screenshots, source snapshot, Xcode results, and test-created temporary entries were removed. Project scratch was empty and the recovery inventory matched its baseline.

## Keep equivalent named Hole placement inputs

In the native app, editing a six-hole countersunk flange showed `pitch_dia` and `clock_angle` at 44 mm and 0°. Switching **Seed Placement** from **Pitch Circle** to **Coordinates** showed X = 22 mm and Y = 0 mm. Switching back restored both formulas and kept the six holes in place. The prior build replaced the same formulas with numeric values.

After Apply, changing the named parameters to 40 mm and 15° moved all six holes on the original body. The native package retained the body identity and both formulas. Reopening displayed six countersinks and the linked values of 40 mm and 15°.

The hosted regression covers named fields in both placement modes, invalid inactive expressions, a deliberate 0.000001 mm movement, named replay after native reopening, and converting a moved seed to a new pitch diameter and angle. The existing numeric conversion and invalid placement checks cover preview retention.

The full hosted Xcode suite took 210.41 seconds with 784 passes, three opt-in skips, and zero failures. All test instances exited. The disposable model, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty, and the temporary and recovery inventories matched their baselines.

## Verify holes inherited from an Intersect tool

The native Intersect used a plain blank as target and the counterbored mounting plate as tool. With the target's right boundary at X = 57 mm, Blueprint attached the tool's note to a surviving counterbore rim. The native one-page PDF showed the tool name, two Ø5.2 mm through holes, Ø10 mm counterbores 3 mm deep, and the saved 31 mm vertical center spacing. The rendered page showed one leader on a visible Top-view rim, both center markers, and the hatched section.

Changing the named boundary to X = 68 mm bisected the two right counterbores. The refreshed drawing retained the left pair's machining note and 31 mm dimension. It identified both affected positions, disabled PDF export, and kept the earlier PDF bytes intact.

Hosted coverage verifies both exact solid volumes, the target body identity, stable saved hole center references, Blueprint picking on a retained rim, PDF notes and export eligibility, Undo and Redo, and native package replay. The Union tool control also passed.

The full hosted Xcode suite took 192.80 seconds with 785 passes, three opt-in skips, and zero failures. All test instances exited. The disposable model, exported PDF, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty, and the temporary and recovery inventories matched their baselines.

## Verify threads inherited from an Intersect tool

The native Intersect retained an external, right-hand M10 × 1.5 thread from its tool shaft. A blank retaining Z = 1 to 8 mm left the complete 6 mm thread intact. The exported PDF showed the start at Z = 8 mm, the Top-view rim leader, sampled outlines, and the hatched section.

Moving the blank to retain Z = 4 to 8 mm kept the rim and clipped the threads. The drawing identified the source, removed the stale designation and leader, and disabled PDF export. The earlier PDF retained its exact bytes. Moving the blank to retain Z = 0 to 1 mm removed the thread completely. The stem drawing omitted its callout and enabled PDF export.

Hosted checks cover the three exact bounds, stable target identity, repeated Intersect tools, and an Intersect that restores a thread previously filled by Union. They also check Undo, Redo, native replay, and the existing Union and Split callouts. A standalone OCCT probe verified that enclosing bounds with an internal gap cannot certify retention.

The full hosted Xcode suite took 178.99 seconds with 786 passes, three opt-in skips, and zero failures. All test instances exited. The disposable model, exported PDF, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty. The temporary and recovery inventories matched their baselines after the empty test session marker was removed.

## Preserve dimensions across repeated Intersect tool paths

The native drawing reopened with one machining note for the two retained counterbores and two saved 31 mm vertical dimensions. One dimension referred to the first Intersect tool path and the other used the later path. Editing the later dimension showed one selectable center per physical opening. Reselecting its first opening and saving the layout with Hole Dimension Guides enabled preserved both serialized dimension references exactly.

Moving the named boundary from X = 57 mm to X = 68 mm kept both 31 mm dimensions. The drawing showed one machining note for the intact left pair and one warning for each of the two clipped right cavities. The disabled PDF export control opened no save dialog.

Hosted coverage checks a single PDF callout, visible center IDs and aliases, native reopening, model replay, and the invalid zero-spacing case where two references select the same opening. It also checks that the earlier layout resolves after an Undo of the boundary edit. In a second model, a Union combines two Intersect results. The branch that discarded the hole positions cannot suppress the warnings for two cavities that the other branch brings into the final body.

The full hosted Xcode suite took 176.04 seconds with 788 passes, three opt-in skips, and zero failures. All test instances exited. The disposable model, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty and the temporary and recovery inventories matched their baselines.

## Distinguish compact drawing center choices

In the 470-point native **Hole Dimensions** sheet, editing the saved 31 mm spacing showed **Row 1, column 1** and **Row 2, column 1** in full. The two selections highlighted their own marks and the guide between them. The prior build truncated both selectors before the row numbers. The saved dimensions list still showed the full Hole and tool names.

Hosted checks verified distinct callout numbers for the original, reflected, patterned, and reflected-patterned openings. When two occurrences became unavailable, the remaining visible choices kept the callout numbers from the sheet. The existing dimension IDs, edited pitch, and saved layout replay checks also passed.

The full hosted Xcode suite took 173.62 seconds with 788 passes, three opt-in skips, and zero failures. All test instances exited. The disposable model, screenshots, source copies, and Xcode results were removed. Project scratch was empty, and the temporary and recovery inventories matched their baselines.

## Preserve hole omissions when switching pattern modes

In the native counterbored mounting plate, **Pick Positions** omitted Row 2, column 2 of a 2 × 2 rectangular grid. The prior build included the fourth hole after switching to Circular and back. With the fix, returning from either **None** or **Circular** restored the omission. The preview removed 1,152.839 mm³ for three counterbores. After Apply and Save, the package contained only the rectangular Row 2, column 2 address, and a fresh process displayed three holes at 42,847.161 mm³.

Hosted coverage starts with a saved rectangular omission and verifies each mode's independent addresses and exact cut volumes. It checks that **Restore All** clears the circular omissions while preserving the rectangular omission for the current edit. Applying in Circular saves only that mode's address and restores it after reopening.

The full hosted Xcode suite took 176.01 seconds with 789 passes, three opt-in skips, and zero failures. All test instances exited. The disposable model, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty, and the temporary and recovery inventories matched their baselines.

## Keep the selected Move / Rotate target across modes

In the native app, a rectangular block was explicitly selected with a separate cylinder visible. **By Axes** had a 5 mm X move. The prior build silently assigned the cylinder after visiting **Align Circular Edges** and returning. The fixed inspector kept the block in both modes, and the Move / Rotate preview highlighted the block. The saved feature contained the exact 5 mm X translation and referred to the block's body ID.

Hosted coverage verifies the block's exact translated bounds and the unchanged shaft versions and solids. It also checks that switching modes cancels reference picking, that direct Align suggests a compatible initial body when nothing is focused, and that an explicit or multi-body selection retains its target state.

The full hosted Xcode suite took 176.46 seconds with 790 passes, three opt-in skips, and zero failures. All test instances exited. The disposable model, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty, and the temporary and recovery inventories matched their baselines.

## Restore two-sided Cut depths after changing extent

In the native two-pocket plate, switching from **Fixed Depth** to **Through All** and back had changed **Two Sides** to **Symmetric** and hidden the named reverse depth. With the fix, **Fixed Depth** restored the 6 mm forward depth and `pocket_reverse = 3 mm`. Preview reported 175.929 mm³ removed. Apply and Save preserved the direction and expression, and a fresh process reopened the part at 28,624.071 mm³.

Hosted checks verified the exact cut volume after both **Through All** and **To Face** round trips. Choosing **Reverse** during the edit preserved that explicit choice. The committed body retained its version and the reverse depth remained independently editable after reopening.

The full hosted Xcode suite took 176.69 seconds with 790 passes, three opt-in skips, and zero failures. All test instances exited. The disposable model, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty, and the temporary and recovery inventories matched their baselines.

## Place pasted sketch geometry with linked coordinates

In the native app, the copied 24 × 14 mm rectangle had an X anchor linked to `stock_origin = 7 mm`. After changing the parameter to 12 mm, Paste at (80, 36) mm had landed at (85, 36) mm in the prior build. The fixed app applied the paste at (80, 36) mm and saved `stock_origin + 68 mm` as the anchor expression. Changing the parameter to 13 mm moved the pasted rectangle to (81, 36) mm, which the inspector confirmed after a fresh reopen.

Hosted checks verified the typed anchor and an independently fixed construction line in Preview, Apply, and parameter replay after finishing the sketch. The existing same-document and cross-document paste checks also passed.

The full hosted Xcode suite took 177.61 seconds with 791 passes, three opt-in skips, and zero failures. All test instances exited, the clipboard test restored the previous contents, and the disposable packages, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty, and the temporary and recovery inventories matched their baselines.

## Show a pending Sketch Paste outside the canvas

In the native app, the first preview at (120, 36) mm fitted the off-screen pasted rectangle and showed its dashed outline before Apply. Changing X to 170 mm kept the current view. **Fit** then showed both the original and the pending rectangle. A second Paste placed by clicking the canvas kept the existing zoom and pan. The viewport grid matched pixel for pixel in the inspected regions during the later coordinate preview and the click placement. Cancel preserved the disposable package byte for byte.

Hosted checks covered the reveal bounds, visible lines with zero-height bounds, partial visibility, Fit with existing geometry, a rejected first attempt, later coordinate edits, and placement by a canvas click.

The full hosted Xcode suite took 177.58 seconds with 793 passes, three opt-in skips, and zero failures. All test instances exited, and the clipboard test restored the previous contents. The disposable package, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty, and the temporary and recovery inventories matched their baselines.

## Check sketch paste against resolved dimensions

In the native app, the clipboard contained a circle with a named 4 mm radius. After changing `bore_radius` to 6 mm, Paste at (80, 36) mm reported a duplicate beside the existing 6 mm circle and offered no Apply action. At (40, 36) mm it previewed and applied a 6 mm circle around the existing 4 mm circle. Finish Sketch and Save retained both radii, the original third circle, and the pasted radius formula. The disposable app instance exited and the clipboard test restored the previous contents.

Three focused hosted checks passed. They covered both coincidence outcomes, the pasted formula after Finish Sketch, existing cross-document Paste behavior, and preview framing after a rejected placement.

## Cancel a STEP export waiting for destination access

The native app staged the plate export beside a disposable STEP destination held by a separate file presenter. **Cancel Export** removed the staged file and returned to the model while the presenter was still holding access. The original STEP file had the same SHA-256 digest before cancellation, before the presenter released the file, and after the app quit.

The four focused exchange checks passed. They covered cancellation while waiting for a file presenter, cancellation during final replacement validation, and successful publication when cancellation arrived after replacement. The focused Paste and exchange runs overlapped in separate DerivedData folders.

The integrated hosted Xcode suite for both fixes took 239.70 seconds including the build, with 795 passes, three opt-in skips, and zero failures. Both native instances and the file presenter exited. Disposable packages, STEP files, screenshots, source copies, focused builds, and Xcode results were removed. Project scratch was empty, and the temporary and recovery directories matched their baselines.

## Restore a named shop drawing section after visiting Percentage

The native drawing placed its XY section at Z = 5.825 mm on a 16 mm plate. Visiting **Percentage** showed 36.41% at the same cut. Returning to **World Coordinate** restored `plate_height / 2 - 0.125 + section_bias` in its original inch authoring units. After changing `plate_height` to 24 mm, both the drawing and a fresh app process showed Z = 9.825 mm. The exported and rendered one-page PDF showed the regenerated section position, updated 24 mm height, hatching, and cut line.

The focused hosted checks covered an untouched mode visit, a deliberate slider move, body and axis changes, saving a percentage, parameter rename and loss, and exact section replay through PDF generation and native reopening.

The full hosted Xcode suite, including the new tutorial test, took 177.85 seconds with 796 passes, three opt-in skips, and zero failures. Both native instances exited. The disposable part, PDF, rendered sheet, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty, with no new MacCad entries in the system temporary or recovery directories.

## Preserve the named pitch when switching Hole patterns

In the native six-countersink flange, the prior editor returned from **Rectangular** to **Circular** in **Coordinates** even though the seed had not moved. The fixed editor restored **Pitch Circle**, the named diameter, and the named angle after visits to **Rectangular** and **None**. Apply kept the six openings. Changing `bolt_pitch` from 44 to 48 mm and `clock_angle` from 0° to 15° moved the ring while preserving the result volume of 40,218.669 mm³. A fresh app process displayed the rotated flange, and the saved Hole retained both formulas and the exact new seed position.

The focused hosted checks covered omitted positions in both patterns, applying noncircular settings, an explicit Coordinates selection, a seed moved to the orbit center, and a seed moved to a different valid pitch position. Editing the named pitch and angle after reopening updated the exact rim positions.

The full hosted Xcode suite took 177.92 seconds with 796 passes, three opt-in skips, and zero failures. All test instances exited. The disposable part, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty, and the temporary and recovery inventories matched their baselines.

## Keep both circular alignment axes visible in Preview

In the native app, aligning a Ø10 mm horizontal pin with a Ø10.4 mm bore showed the two arrows before Preview. The prior build hid both arrows when it displayed the opposed alignment with a −4 mm axial offset and 30° twist. The fixed build showed the moving arrow pointing up from the proposed pin rim and the fixed arrow pointing down from the bore rim. Entering 100,001 mm disabled Apply and left both arrows at the last valid placement. Cancel preserved the saved part byte for byte.

The hosted checks compared the arrows to the exact moving and fixed rims for both axis relations and offset signs. They also covered reference picking, rejecting an edit, switching between Current and Proposed with the same body version ID, and hiding an arrow when its assigned body was hidden or had moved in a later feature.

The full hosted Xcode suite took 177.24 seconds with 796 passes, three opt-in skips, and zero failures. Both native instances exited. The disposable part, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty, and the temporary and recovery inventories matched their baselines.

## Preserve visible picks when another body is hidden

With Measure closed, the native app selected the 24 mm edge of a 24 × 16 × 8 mm plate. Hiding a separate pin and opening **Measure** had reported the plate’s 3,072 mm³ volume in the prior build. The fixed build kept the edge highlighted and reported 24 mm. With the pin hidden, the selected top face still enabled **Sketch on Face** and started **Hole** on the plate without another pick. The test edits were discarded before quitting.

Hosted checks covered the eye action and filtered visibility, surviving picks with more than one selected body, dropping a hidden body’s picks, and rejecting events from an earlier viewport generation. The two solids and their mesh identities stayed unchanged.

The full hosted Xcode suite took 177.99 seconds with 797 passes, three opt-in skips, and zero failures. Both native instances exited. The disposable part, screenshots, source snapshot, Xcode results, and empty test recovery markers were removed. Project scratch was empty, and the temporary and recovery inventories matched their baselines.

## Verify separate-process save and recovery without persistent test artifacts

On local revision `1fc5357`, the file transaction driver passed all six phases in 47.79 seconds. Fresh app processes reopened the expected revisions after interruptions at staging, before replacement, after replacement, and while publishing the recovery catalog. Two independent processes exercised a concurrent Save conflict and Save a Copy. The preview check reopened the committed geometry in a reader while the writer kept its uncommitted result.

The driver placed its logs and Xcode result bundles under the run’s scratch directory and removed them on exit. A simulated Xcode failure printed the driver log before cleanup. The app processes exited and there were no new files in project scratch, the default Xcode result directory, system temporary folders, or MacCad recovery.

## Restore an earlier Mirror Body source

In the native app, **Edit Feature** replaced a hidden 192 mm³ YZ mirror with the 90 mm³ reflection of a second solid. Both original solids stayed visible. The saved package assigned the second copy a new body ID and retained the first copy's record. After reopening, switching the **Source** back restored the original ID and the **Reserved A Copy (hidden)** inspector entry. Undo displayed the 90 mm³ copy again. Redo and a second save and reopen restored the named, hidden 192 mm³ copy. All test instances exited.

The hosted check verified exact bounds and volumes for both sources and both reflections. A sketch attached to the original copy reported a blocked support in the proposed edit. Cancel restored the committed state. Keeping the edit and reopening preserved the blocked reference. Restoring the first source recovered the same face key and sketch support frame, including through Undo, Redo, and a second reopen.

The full hosted Xcode suite took 191.23 seconds with 798 passes, three opt-in skips, and zero failures. The disposable model, screenshots, source snapshot, Xcode results, and retired Interface Builder test pipes were removed. Project scratch was empty, and the temporary and recovery inventories matched their baselines.

## Restore a Body Pattern copy by source and layout

In the native app, changing a 14 mm rectangular grid on Source A to two circular instances on Source B created a distinct 90 mm³ copy with a 180° step. Both source solids stayed visible. After saving and reopening the circular version, restoring Source A and its 14 mm grid brought back the original 192 mm³ copy. Undo returned to the circular version and Redo restored the grid. After another save and reopen, the Bodies list showed **Reserved Grid Copy** as hidden. The saved package kept its original body ID and the separate circular output record. All test instances exited.

The hosted check isolated the source and layout changes and compared each copy’s exact bounds and volume. Restoring Source A alone left the dependent sketch blocked. Restoring its rectangular layout recovered the original face reference and support frame. The other saved copies stayed inactive.

The full hosted Xcode suite took 178.72 seconds with 799 passes, three opt-in skips, and zero failures. The disposable model, screenshots, source snapshot, Xcode results, and retired Interface Builder test pipes were removed. Project scratch was empty and the test added no MacCad recovery entries. Shared system temporary directories that continued to change after Xcode exited were left in place.

## Fit a solid preview without scrolling

In a 610-point-high native window, **Fit Pattern**, **Fit Mirror**, and **Fit Split** stayed visible directly above Cancel, Show Inputs, and Apply. Fit Pattern brought a previously offscreen circular copy into view while the long form remained in place. Fit Mirror framed the selected 90 mm³ stock and its reflection. Fit Split framed both 96 mm³ halves together. Apply remained enabled, and canceling all three previews left the original package manifests byte-for-byte unchanged. All three test instances exited.

The four focused hosted checks passed. They covered framing a retargeted preview, fitting the Body Pattern support plane, and replaying the verified Pattern and Mirror copy identities.

The full hosted Xcode suite took 185.60 seconds with 799 passes, three opt-in skips, and zero failures. All test processes exited. The disposable models, screenshots, source snapshot, Xcode results, and retired Interface Builder test pipes were removed. Project scratch was empty, and no MacCad test entries remained in the temporary or recovery directories.

## Track staged tangent spline handles after a source edit

In the native app, both handles of a tangent continuation were staged when the source endpoint moved from (32, 0) to (32, 6) mm. The previous build left the first control marker at about (40, 0) mm. The fixed build moved it to about (36, 8) mm, the first control point of the displayed dashed cubic. A pixel check confirmed that the amber marker moved to the projected point. The second handle stayed where it was placed.

Moving the endpoint to (46, 6) mm made the old first handle collapse onto the join. The next canvas click returned to first-handle placement with Tangent Join checked at the same endpoint. The replacement handles and endpoint completed the span. Sketch Undo removed it and Redo restored it. The saved package and a fresh native process showed both spans, with the saved coincident and tangent references joining at (46, 6) mm. The three focused hosted tests passed, including the recovered continuation, the connected extrusion, and tangent Sweep replay.

The full hosted Xcode suite took 185.56 seconds with 799 passes, three opt-in skips, and zero failures. All test app instances exited. The disposable sketch, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty. No MacCad test entries remained in the temporary or recovery directories.

## Replay the bundled example documents

One native app process at `e635266` opened disposable copies of all 15 gallery models. The check exercised the documented parameter changes, a change from six holes to five on the bolt-circle flange, suppression of the final fillet, and visibility changes for the ten `Plate-r6` bodies in the STEP assembly. The bolt-circle flange, drafted housing, and counterbore grid exported their saved PDF layouts before and after the edits. Every example saved and reopened with the same edited body IDs, volumes, and bounds. The run took 12.12 seconds using MacCad’s local stdio tools. The process exited, and managed scratch removed the disposable packages and exports.

## Follow a live snap while drawing a sketch curve

In the native Circle tool, the center snapped to a spline endpoint at (32, 6) mm. After changing the end Y field to 2 mm, the prior build kept the amber marker and dashed circle at the old center until placement. The fixed build moved both to (32, 2) mm before the radius click. A screenshot pixel check confirmed the marker moved. The placed circle saved with a 12.0185 mm radius and the original Coincident reference to the spline endpoint. A fresh native process opened the same geometry.

The focused hosted tests verified live endpoint and midpoint previews against the resulting circle and line, preservation of both rectangle corner snaps, and the tangent spline recovery. All test instances exited.

The full hosted Xcode suite took 184.87 seconds with 800 passes, three opt-in skips, and zero failures. The disposable model, screenshots, source snapshot, and Xcode results were removed. Project scratch was empty, and the temporary and recovery inventories matched their baselines.

## Pick tangent rims during circular alignment

With the global tangent-edge preference off, both **Pick Moving Rim** and **Pick Fixed Rim** revealed the two tangent joins on a native tube elbow. Each picker accepted the same join as **Tube Elbow · Edge 4 · Ø 11 mm**. Escape hid the unselected rims again. Cancel left the disposable document manifest byte-for-byte unchanged, and the test app exited.

The focused hosted test passed for both reference roles and the global tangent-edge preference. The integrated Xcode suite took 244.73 seconds with 802 passes, three opt-in skips, and zero failures.

## Identify same-named bodies on shop drawings

The native Body chooser, sheet heading, and PDF save panel identified two solids as **Fixture Blank (1 of 2)** and **Fixture Blank (2 of 2)**. Both default filenames saved in the same disposable folder. PDF metadata carried the matching body labels. Each rendered A3 sheet contained one page with its own Top, Front, Right, and hatched section views. The dimensions were 60 × 40 × 8 mm for the first solid and 110 × 75 × 10 mm for the second.

Three focused hosted checks passed. The new case also verified that a long title on Letter paper kept its occurrence number visible and kept the full label in PDF metadata. The integrated Xcode suite took 244.73 seconds with 802 passes, three opt-in skips, and zero failures. All test processes exited. Disposable packages, PDFs, rendered sheets, screenshots, isolated builds, Xcode results, and retired Interface Builder pipes were removed. Project scratch was empty, and no new MacCad test files remained in the system temporary or recovery directories.

## Restore an exact shop-drawing cut after visiting Percentage

In the native drawing for an 8 mm plate, the old build replaced Z = 7.98 mm with Z = 7.92 mm after a visit to Percentage. The fixed build showed Z = 7.92 mm at its 99% preview limit, explained how to restore the exact cut, and returned to Z = 7.98 mm in World Coordinate. Save Layout and Save recorded `sectionCoordinate: 7.98` against the original body ID. A fresh native process reopened the drawing with the same field and sheet values. All drawing test instances exited.

Four focused hosted checks passed. They covered the 1% preview limit, a deliberate slider change, restoration after an upstream size or unit change, an out-of-bounds coordinate that continues to block PDF export after returning, and existing named-expression replay. The integrated Xcode suite took 247.30 seconds with 804 passes, three opt-in skips, and zero failures.

## Open a straight-path sketch at the minimum remaining span

In the native app, **Sketch Normal to Path** used a 10 mm line from X = −10 mm to the origin. **From Start** at 9.9991 mm showed the minimum-span warning and disabled Open Sketch. Changing the distance to 9.999 mm enabled it. A centered circle finished on the new plane. Save recorded the path reference, the 9.999 mm distance, and the plane origin at X = −0.001 mm. A fresh app process reopened the sketch as Valid and allowed Edit Path Position.

Six focused hosted checks passed. They covered either authored line direction, offsets measured from either end, straight lines near the origin and far from it, shorter-span rejection, and the existing arc, spline, and Sweep workflows. The integrated Xcode suite took 247.30 seconds with 804 passes, three opt-in skips, and zero failures. All test instances exited. The disposable models, isolated builds, Xcode results, test window state, and retired Interface Builder pipes were removed. Project scratch was empty and no new MacCad recovery entries remained.

## Sweep a spline from the minimum arc-length station

In the native app, **Sketch Normal to Path → From End** on a parabolic spline disabled Open Sketch at 0.01378953 mm and enabled it at 0.013789428575446 mm. The retained curve measured 0.001 mm along its path with a chord of about 0.0009984 mm. A centered 0.003 mm diameter circle swept that single segment into one valid solid of 7.069 × 10⁻⁹ mm³. The saved package recorded the station frame, source spline, and body ID. A fresh native process reopened the valid Sweep with the same volume.

Six focused hosted checks passed. They verified the exact limit and signed tangents for arcs and splines in both travel directions, rejection below the limit, the saved Sweep volume and body identity, and neighboring straight and curved path workflows. The integrated Xcode suite took 269.30 seconds with 808 passes, three opt-in skips, and zero failures. All curved Sweep test instances exited.

## Keep pinned Blueprint leaders clear of the active selection

In native Top Blueprint, the pinned six-hole callout stayed visible beside an active Ø4 mm diameter on the seed hole. Selecting the concentric Ø8 mm countersink rim kept both callouts legible with separated leaders on the same opening. A viewport drag rotated the flange and both leaders followed their rims without crossing. **Clear Callout Pins** removed the pattern note and kept the active Ø8 mm diameter. Undo stayed disabled and the disposable package manifest matched the original bytes.

Seven focused hosted checks passed, including a reproducible leader crossing near two close anchors. The active leader kept its preferred placement and the pin found a clear route. The tests also covered collinear overlap and branching from an exact shared anchor. The integrated Xcode suite took 269.30 seconds with 808 passes, three opt-in skips, and zero failures. All test instances exited. Disposable models, isolated builds, test window state, Xcode results, and retired Interface Builder pipes were removed. Project scratch was empty and MacCad added no recovery entries.

## Preserve the saved Sweep route during section repair

In the native baseline, replacing a suppressed section with an equivalent section silently expanded a 20 mm, two-segment Sweep to 30 mm. The fixed **Replace Reference** workflow kept the two saved segments and previewed 565.487 mm³ at 20 mm. Undo restored the blocked feature and Redo restored the valid body. Save and reopen kept the replacement section reference, original segment IDs, body UUID, and volume. Choosing **Retrace** explicitly previewed all three connected segments at 848.230 mm³ and 30 mm. Cancel left the repaired model saved with two segments. All native Sweep test instances exited.

Five focused hosted checks passed, including rejection at an incompatible replacement station, the retained preview and ordered route, and automatic tracing for a new Sweep. The integrated Xcode suite took 221.44 seconds with 810 passes, three opt-in skips, and zero failures.

## Distinguish long duplicate names in STEP and STL export

The old native checklist displayed two identical shortened body labels. The fixed checklist kept **(1 of 2)** and **(2 of 2)** visible, while each row still exposed the full original name. Selecting the second row for STEP exported one 9,024 mm³ solid, which reimported with the complete source name and the second body’s exact bounds. Selecting the first row for STL produced 44 outward-oriented facets and a signed volume of 21,144.299107 mm³, matching the first body’s bounds and 21,144.299292 mm³ B-rep volume within file precision. The source manifest matched its original bytes.

Three focused hosted checks passed for isolated, visible, and manually chosen export scopes. The integrated Xcode suite took 221.44 seconds with 810 passes, three opt-in skips, and zero failures. All test instances exited. The disposable models, exported files, isolated builds, Xcode results, and retired test pipes were removed. Project scratch was empty and MacCad added no recovery entries.

## Keep the incompatible Pitch Circle rim identified

In the native baseline, the first three rims on a five-hole plate measured Ø20 mm at world (0, 0, 6) mm. Adding the off-circle fourth rim correctly reported Rim 4. Adding a fifth rim on the original circle changed the old warning to Rim 3. Removing Rim 4 restored the Ø20 mm measurement.

The fixed hosted app check ran the same ordered viewport-pick sequence. Both the fourth and fifth picks reported Rim 4. Removing that rim restored Ø20 mm with the four compatible rims retained and Undo disabled. Five focused tests passed, including clustered valid selections, the placed STEP flange, and the neighboring Circle Centers check. The integrated Xcode suite took 236.19 seconds with 813 passes, three opt-in skips, and zero failures. The console locked after the baseline walkthrough, so post-fix pointer playback was unavailable during this run.

## Keep a paused circular Hole orbit in the same place

The native baseline showed a named 44 mm pitch on a six-hole flange. Switching **Pattern** to **None**, changing **Placement Origin** to **Face Centroid**, and returning to **Circular** shifted the orbit and changed the pitch to 32.984845 mm. Cancel preserved the original package. The console later locked before a post-fix pointer walkthrough could run.

The fixed hosted editor followed the same settings sequence, applied the preview, saved the part, and reopened it. All four exact rim centers in the hosted fixture, the body UUID, and the B-rep volume matched the original. The saved Hole used Face Centroid and retained the named pitch and both rebased orbit expressions. Focused checks covered transitions through None and Rectangular, Cartesian and Pitch Circle seed placement, and invalid hidden orbit text. The final integrated Xcode suite took 199.96 seconds with 814 passes, three opt-in skips, and zero failures. All test instances exited. Disposable models, focused builds, Xcode results, window state, and retired Interface Builder pipes were removed. Managed scratch was empty and the tests added no MacCad recovery entries.

## Pick a sketch pivot after a transform preview

On the native 60 × 40 mm First Plate, a 90° rotation preview stayed over the sketch when **Pick Pivot** opened. In the rebuilt app the picker showed the four original corners and hid the proposed outline and preview status. Escape restored the ready preview and **Apply Rotation**. The native canvas click was unavailable through the automation tool, so the exact corner pick was checked in the hosted Scale workflow.

Both focused Rotate and Scale checks passed. They covered canceling a pick, replacing a pivot with an original sketch endpoint, recalculating the preview, preserving the last valid preview on bad input, Undo and Redo, and replaying the same solid after reopen. The combined Xcode suite ran 819 tests in 209.28 seconds, with 816 passes, three opt-in skips, and zero failures. The native walkthrough and hosted test apps exited. The disposable copies, isolated builds, and test scratch were cleared.

## Attach shop drawing leaders to visible oblique rims

The native drawing of a tilted mounting plate displayed a leader on the visible Top-view counterbore. Export produced one landscape A3 PDF with all four Ø5.2 mm through holes and the Ø10 mm × 3 mm counterbore note. The native walkthrough covered exact linework. The hosted tests covered exact and sampled linework.

Nine focused drawing tests passed. The oblique blind-hole fixture verified the exact PDF leader anchor and a depth-matched sampled anchor. Joining a roof above the cavity left the note eligible for export and removed the hidden rim's leader. A tilted M10 × 1.5 thread showed its numbered note and matching leader from a verified sampled rim. Center marks and hole dimensions still require an end-on view. Sampled verification prioritizes directly facing rims and retains the 192-ray budget. The combined Xcode suite ran 819 tests in 209.28 seconds, with 816 passes, three opt-in skips, and zero failures. The disposable builds, documents, Xcode results, and PDF were removed. No test app or managed scratch remained.

## Exchange an editable profile through sketch DXF

The native import opened an inch profile as an editable XY sketch. Finish Sketch committed it, and exporting in millimeters produced four lines measuring 50.8 × 25.4 mm and one Ø12.7 mm circular opening. The hosted app check used the XZ datum, edited the hole, exercised Undo and Redo, saved and reopened the part, and extruded the edited profile. An open contour was rejected and the existing DXF stayed intact.

Four focused codec tests passed. OpenSCAD independently imported the analytic line and arc outline with its circular opening and extruded it to 25 × 10 × 3 mm. Its measured mesh volume was 590.577015 mm³ against an analytic 590.575222 mm³. The integrated suite ran 826 tests in 256.81 seconds, with 823 passes, three opt-in skips, and zero failures. The test app exited and the disposable files and scratch were cleared.

## Save overall shop drawing tolerances

The native 60 × 40 × 8 mm plate showed 60 ±0.1 mm, 40 +0.3/−0.1 mm, and 8 +0/−0.2 mm after Apply. Reopening the saved layout in the drawing window reproduced the annotations. The exported one-page landscape A3 PDF contained all three values.

Six focused drawing checks passed. They covered invalid entries, unit conversion, older layout compatibility, one-step Undo and Redo, save and reopen, and rebuilding the nominal depth while the tolerance remained fixed. The integrated suite ran 826 tests in 256.81 seconds, with 823 passes, three opt-in skips, and zero failures. No test host or managed scratch remained after cleanup.

## Place instances and edit their shared source

In the native app, **Create Linked Instance…** previewed a second 60 × 40 × 8 mm plate at X = 69 mm while keeping the source available. **Edit Source Before Instances…** opened feature insertion with the source selected. Inserting a 1.25 scale made the two proposed solids total 75,000 mm³. After applying, both bodies remained selectable, measuring 75 × 50 × 10 mm and 37,500 mm³ each. The instance's source link opened the inserted Scale Body feature.

Three focused Xcode tests passed for named placement, shared source insertion, existing downstream face support, linked body identities, retained hole callouts, Undo and Redo, and save and reopen. The integrated Xcode suite ran 830 tests in 251.03 seconds, with 827 passes, three opt-in skips, and zero failures. The test app exited and managed scratch was empty.

## Retain tolerances on associative hole dimensions

On the native spindle drawing, D1 started at 88 mm. The dimension editor accepted upper 0.2 mm and lower 0.1 mm and saved both with the drawing layout. Changing `mounting_pcd` to 90 mm updated D1 to 90 +0.2/−0.1 mm. The one-page A3 PDF contained that annotation.

Six focused drawing checks passed, covering older layout decoding, unit conversion, view and center repair, and use of a full guide label or compact identifier as space permits. The integrated Xcode suite ran 830 tests in 251.03 seconds, with 827 passes, three opt-in skips, and zero failures. The test apps, disposable PDF, and test scratch were cleared.

## Development performance observation

Before the OCCT adaptor patch, one hosted run stopped in the assembly and dense-solid picking benchmark after OCCT classified a plane as a rectangular trimmed surface and dereferenced the failed cast during bounds calculation. What caused the original descriptor discrepancy remains unknown. Two fresh full-suite runs passed 252 tests each with three opt-in skips. The benchmark also passed 20 hosted repetitions and 112 headless assembly-and-sphere repetitions, including 12 with allocator scribbling enabled.

A Debug harness run checked all three fixture digests before launching one disposable app process. Launch took 817 ms, the 25-feature plate recomputed in 299 ms, and the 100-part STEP assembly imported in 376 ms. The Metal orbit measured a 16.67 ms 95th-percentile frame interval across 600 samples in a 1440 × 900 point viewport on a display macOS reported as external. Main-actor cancellation handling took 0.083 ms while the geometry worker remained occupied. The app exited when the harness finished.

The hosted picking check measured median times of 0.253 ms on the 100-plate assembly and 1.485 ms on the 83,736-triangle sphere. The same checks on the prior Debug build measured 0.228 ms and 1.275 ms. Selection updates on the plate assembly reused the Metal mesh buffers.

An additional before-and-after Debug check of the local-plane volume calculation used one run per build on this development Mac. The plate replay took 316 ms in both runs, the STEP assembly took 357 ms before and 349 ms after, and the 95th-percentile Metal frame interval was 16.67 ms in both runs. Both runs used the external display and the same verified fixtures.

A subsequent Debug run with the STEP naming fix on the same external display replayed the plate in 299 ms and imported the 100-part assembly in 361 ms. The 95th-percentile Metal frame interval was 16.67 ms. All three fixture digests matched.

After the tangency fixes, one warm-up and five measured Debug runs on an Apple M4 Pro with 64 GB of RAM and macOS 27.2.1 measured worst-case times of 490.6 ms to launch, 364.5 ms to replay the plate, and 373.9 ms to import the 100-part assembly. The worst 95th-percentile Metal frame interval was 16.67 ms across 600 intervals per measured run in a 1440 × 900 point viewport on the external display. All fixture digests matched. The app and bridge binaries kept the same digests throughout the run, and every process exited at the end of its measurement.

## Native exploded assembly drawing

In the native app, a disposable copy of the Cyclone Reducer saved six +Z groups. The scalloped housing stayed at 0 mm. The roller-and-pin set, lower disc and race, upper disc and race, carrier and posts, and closure ring moved 35, 72, 108, 147, and 190 mm respectively. The input shaft stayed in its assembled position. The six groups included 45 of the 46 bodies.

After reopening, **View → Show Exploded View** restored the spread. **Return to Assembled** showed the original assembly and total volume of 984,866.598 mm³. The 32 feature and 46 body records matched the source package. The viewport regression compared the translated Metal output with independently translated OCCT geometry and verified that the view reused its mesh buffers across distance and camera changes.

**File → Exploded Assembly Drawing… → Export PDF…** wrote one A3 landscape vector page. A Poppler render of that export showed six legible labels and separate leaders touching their intended group outlines. The dashed guide followed the common direction of travel. The drawing identified all 46 visible bodies and its sampled isometric linework.

The full hosted Xcode suite took 235.87 seconds with 835 passes, three opt-in skips, and zero failures. Source hashes matched before and after the run. The walkthrough app and hosted tests exited. Managed scratch was empty, and the test run added no MacCad recovery entries. The disposable assembly, app copy, rendered page, hosted results, and retired test pipes were removed. The native PDF was retained separately.

## Native Cyclone presentation drawing

Recreated and saved Cyclone's six groups on a disposable part. The base package's 32 feature and 46 body records remained identical. Opened **File → Exploded Assembly Drawing…**, exported the default **Engineering** sheet, switched to **Presentation**, and exported again from the refreshed preview.

Both native PDFs were single-page A3 sheets. The presentation matched the demo's navy page, shaded cyan lower disc and amber upper disc, pale leaders, and assembled inset. The Poppler render showed all six labels with leaders on their corresponding parts and the assembly centerline visible through the openings. The separate Engineering export retained the white vector drawing and current group data.

The new Engineering export rendered pixel for pixel like the previous native Engineering PDF at the same resolution. The full Xcode suite took 260.16 seconds with 842 passes, three opt-in skips, and zero failures. The native walkthrough and hosted test instances exited. Managed scratch was empty and MacCad added no recovery entries. The disposable model, app, test bundles, and renders were cleared. The native Presentation PDF was retained separately.

## Native shop drawing detail view

On a disposable Bolt-Circle Flange, **Detail View** marked the right-hand countersink as B in Top and enlarged it 4× at 84% horizontal and 50% vertical. The native drawing still printed the base views at 1:1 and showed the hole notes, section, and isometric reference.

After saving and reopening the part, Detail B returned at the saved location and enlargement. Editing the six-hole pattern's bore from 4 to 5 mm updated the detail and callout. Moving the crop to the empty lower-left corner left the base sheet visible and disabled PDF export. Restoring the crop enabled export again. The native A3 vector PDF showed the updated bore, clipped bolt circle, and center mark.

The full hosted Xcode suite took 242.02 seconds with 840 passes, three opt-in skips, and zero failures. The walkthrough app and hosted test processes exited. Managed scratch was empty, and the disposable drawing, model, Xcode results, and retired test state were removed.

## Native associative pocket dimensions

On a disposable 80 × 60 × 20 mm plate, selected a native 32 mm floor edge in Top and an 8 mm entry-to-floor span in Front. Applied +0.1/−0.05 mm tolerances to the width, saved the drawing layout, and changed `pocket_depth` to 12 mm through **Parameters**. A native A3 PDF showed the current 32 mm width and 12 mm depth, the Top and Front guides, and the width tolerances.

Reopened the part and verified both values. Suppressing the Cut changed both notes to **Unavailable**, offered **Repair** for each saved reference, and disabled PDF export. Undo restored the dimensions and export. The separate MCP harness verified the same saved references and preserved the existing PDF when an overwrite attempt encountered the suppressed pocket.

The full hosted Xcode suite took 234.93 seconds with 847 passes, three opt-in skips, and zero failures. The test hosts and disposable native app exited. Managed scratch was empty with no new MacCad recovery entries. The disposable model, drawing, build copy, results, and retired test state were removed.

## Native editable shop drawing export

Opened a disposable 80 × 60 × 20 mm plate with a saved A3 sheet at 1:1. From the native **Shop Drawing** window, used **Export** to save PDF, SVG, and DXF. The rendered PDF and SVG showed the same orthographic views, hidden edges, hatched section at Z 16 mm, 4× Detail B, the 32 mm pocket width with +0.1/−0.05 mm tolerance, and the 8 mm pocket depth. The title block retained the text `A&B <Fixture> Ø` as editable SVG text. The DXF declared millimeters and separated visible edges, hidden edges, section lines, hatch lines, dimensions, notes, and detail geometry into layers. It retained both pocket labels as editable text.

The hosted export test measured an 80 mm stock edge in the DXF, checked its closed section contours, and verified that hatching stayed out of a through hole. It also checked that all three formats rejected a sheet whose pocket dimensions had lost their source.

The MCP harness verified all three exports and preserved their existing files when an overwrite attempt encountered a suppressed pocket. The full hosted Xcode suite took 228.25 seconds with 848 passes, three opt-in skips, and zero failures. The source hashes matched before and after the run. The test hosts and native walkthrough app exited, managed scratch was empty, and the temporary and recovery inventories matched their baselines after cleanup.

## Native editable independent instance

Opened a disposable 40 × 30 mm plate with a 6 mm through bore and two linked placements. Selected the first placed body and chose **Make Independent…**. The native review named the source and occurrence, offered **Current** and **Proposed**, and showed three editable features. Cancel restored the body selection with the linked history intact. Applying kept the placement and added the copied sketch, extrusion, and Hole. Undo restored the link, and Redo restored the editable copy.

The three plates initially measured 8 mm thick. Setting `stock_height_copy` to 12 mm updated only the independent plate. Setting `stock_height` to 10 mm then updated the source and its still-linked copy. After saving and reopening, the inspector showed 40 × 30 × 10 mm, 40 × 30 × 12 mm, and 40 × 30 × 10 mm respectively. All eight features replayed successfully.

The focused Xcode tests copied a fillet on a generated bore rim and replayed an existing face sketch and a second-generation instance with its own rim fillet. They verified a saved hole dimension against the copied Hole, reopened an independent inch STEP body after suppressing its original import, and confirmed that a shared cutter dependency leaves the document intact.

The full hosted Xcode suite took 197.24 seconds with 852 passes, three opt-in skips, and zero failures. Source hashes matched before and after the run. The native walkthrough and test hosts exited. Managed scratch was empty, and temporary and recovery inventories matched their baselines after clearing the disposable files and an empty test recovery lease.

## Native assembly joints and travel checks

Opened a disposable assembly with a Base, a Runner, and a Stop. Used Command-K to open **Assembly Motion**, added a Slider, and selected the Base's top face and the Runner's bottom face. Verified both the numbered face pickers and direct viewport picking in Top and Bottom views. The solved axis read `(0, 0, 1)`.

Checked travel from 0 to 12 mm. The inspector showed clear samples at 0, 3, 9, and 12 mm, with one overlap at 6 mm. Previewing 6 mm highlighted the colliding geometry and identified Runner and Stop with 48 mm³ of shared volume. Applied the clear 12 mm pose and saved the assembly. On reopening, the editor showed Slider 1 at 12 mm, both references retained their saved clocking edges, and the current pose showed no overlaps. Canceled a separate direct-pick preview and verified it created no undo entry.

The hosted tests rolled a parent 90° about its unchanged face normal and verified that a hinge child and fixed grandchild inherited the rotation. They covered a pose-preserving detach, cycle rejection, lost-face diagnostics on reopening, and a hidden Stop included in travel checks. Exported STEP and binary STL preserved the applied Runner bounds at Z = 12–16 mm. Reading the saved native model through MCP measured 3 mm of clearance above the Stop, and reimporting its exported STEP confirmed the same Runner bounds.

The full hosted Xcode suite took 192.57 seconds with 855 passes, three opt-in skips, and zero failures. Source hashes matched before and after the run. All native walkthrough and hosted test processes exited. Managed scratch was empty, and the temporary and recovery inventories matched their original baselines after cleanup.

## Native editable reusable part insertion

Used MacCad's local MCP interface to insert a disposable metric Counterbored Mounting Plate into an inch document that already defined `bore_diameter`. Verified one-body and full-model insertion, an unchanged Preview, distinct body IDs, Undo and Redo, and the original destination identity and display units. The two copied definitions retained their metric expressions as `bore_diameter_2` and `bore_diameter_3`. Increasing only the first copied bore from 5.2 mm to 6 mm removed 197.040691 mm³ from that plate. The other copy and the original fixture retained their exact geometry. Saving and reopening retained all three results, and the source manifest's digest matched its starting value.

The hosted native editor test covered file staging, body selection, Preview, Cancel, and one-step Apply. A desktop walkthrough was attempted and the session exposed no MacCad window to the walkthrough tool. The hosted replay tests also verified an independently edited through Hole and rim Fillet, a suppressed branch that becomes editable after restoration, body patterns, loft and split, tangent-spline Sweep, and a face-offset fixture. A complete copied slider assembly retained its joint clocking, hidden STEP stop, and 48 mm³ mid-travel overlap. A single joint endpoint was rejected, and repeated insertion reused the intact embedded B-rep.

The first full run exposed an intermittent split-duct rejection. Preserving the source sort order of newly assigned curve and feature IDs retained the mixed loft's seam and left the geometry tolerance unchanged. All 50 repeated hosted insertion checks and 12 native split-duct previews passed after the fix. The existing local MCP regression harness also passed.

The final full hosted Xcode suite took 197.34 seconds with 860 passes, three opt-in skips, and zero failures. Source hashes matched before and after the run. All test instances exited. The disposable files and retired test state were cleared, managed scratch was empty, and temporary and recovery inventories matched their original baselines.

### Copy a complete component

The hosted native editor opened **Fixture Library**, chose **Component → Mounting Plate**, and previewed one solid with two sketches. The source component's 90° Z rotation and (55, 18, 4) mm position carried through. The spare sketch appeared at X = 46–51 mm, Y = 46–66 mm, Z = 4 mm. Apply created **Mounting Plate 2**, and one Undo removed the copy. Redo and native reopening retained the spare sketch and the 1,080 mm³ solid. Editing the copied depth from 6 to 8 mm produced 1,440 mm³, while the destination's original depth kept its 12 mm value.

A source with only an implicit Root sketch opened in Component scope. **Fit Preview** framed its exact outline, and switching to **Full Model** cleared the previous candidate. Cancel restored the camera. Applying the Root copy created one independently editable sketch in a fresh component. The local MCP transport also passed sketch-only Component preview, apply, Undo, Redo, and save. A component that linked to a solid in Root required All Bodies, which successfully copied both ends of the link.

The full hosted Xcode suite passed 1,205 tests with three opt-in skips and zero failures in 313.03 seconds of testing. The test host exited. Build-input and recovery inventories matched, managed scratch and MacCad entries in `/tmp` were empty, and the temporary AppKit window state was removed.

## Linked fitted parts

Built an Open Enclosure, L Bracket, and Adapter Sleeve from a 20 × 10 × 5 mm source with 2 mm clearance and 2 mm stock. OCCT returned one solid per fit with volumes of 2,520, 1,400, and 1,512 mm³. Each had 2 mm minimum source clearance and zero shared volume. Increasing the named source depth to 8 mm rebuilt the three solids to 3,024, 1,568, and 2,016 mm³ with the same body IDs.

The hosted app exercised command search, named clearance, Preview, Cancel, Apply, timeline Edit Feature, turning off Follow Source Position, Undo/Redo, and save/reopen. An oversized fit retained its prior preview and disabled Apply. A floor Hole retained its support through a continued source insertion and whole-model reusable insertion. Two successive noncommuting rigid moves preserved the sleeve's 2 mm gap. A Slider carried the fit by 12 mm, and an attempted second placement parent was rejected.

MacCad's local MCP executable independently previewed and applied the enclosure, measured 2 mm clearance with zero shared volume, and verified the 2,520 to 3,024 mm³ rebuild, Undo/Redo, and an unchanged fitted identity after saving and reopening. The desktop walkthrough tool could not capture the disposable MacCad window. Native editor coverage used the hosted application.

The 13 focused Xcode tests passed. The full hosted suite reported 865 passes, three opt-in skips, and zero failures in 197.69 seconds. Source hashes matched before and after the run. All test processes exited, managed scratch was empty, and temporary and recovery inventories matched their starting values after cleanup.

## Modeled lead screws and matching nuts

Built the 8 mm diameter, 2 mm pitch, 18 mm right-hand trapezoidal shaft with four starts and an 8 mm lead. Its separate 10 mm nut inherited the shaft profile and used 0.1 mm radial clearance. OCCT verified each start, both flanks, and entry reliefs at both nut ends. A 50 mm diameter, 0.5 mm pitch right-hand Acme pair exposed a periodic-cylinder seam trimming failure. Reclocking the native stock seam kept the thread phase and removal tolerance and produced one valid solid for each part. The native cancellation probe returned a canceled operation with no published solid.

The native hosted editor covered inch and millimeter inputs, suggested nut dimensions, current previews, rejection of an invalid clearance with the last valid preview still visible, Cancel, timeline editing, and save/reopen. A left-hand two-start Acme pair retained its shaft and nut body IDs and end face references after named edits. Reusable insertion remapped the source relationship, and suppressing or deleting the shaft produced a repairable blocked nut.

Native probes generated and tessellated ten pairs spanning one to four starts, both hands and profiles, the pitch bounds, and representative diameter and clearance limits. Direct coaxial Common checks returned 0 mm³ of overlap on a right-hand one-start trapezoidal pair and a left-hand two-start Acme pair. MacCad's executable measured the unassembled four-start shaft at 744.073319 mm³ and its nut at 628.451220 mm³. It rebuilt both after a named diameter change from 8 to 8.5 mm, retained both IDs after native reopening, and imported its exported STEP as two solids with matching volumes within 0.001 mm³.

The initial focused run's test host exited before the three-start result. The test passed when rerun in isolation, in all 16 focused cases on the final build, and in the integrated suite. The full Xcode suite reported 871 passes, three opt-in skips, and zero failures in 257.52 seconds with matching source hashes. All test instances exited, temporary and recovery inventories matched their starting values, and managed scratch was empty.

## Native screw-drive motion

Used a 6 mm diameter right-hand shaft with 1 mm pitch, one start, and 7 mm length, with a 5 mm matching nut. With the shaft prepositioned along world +X, a +90° drive kept the shaft origin fixed, spun the shaft around +X, and kept the nut oriented while moving its near end from 1 to 0.75 mm along that axis. The asymmetric four-start fixture with a 17 mm shaft and 10 mm nut gave −225° to +90° for right hand and −90° to +225° for left hand.

The regression covers fitted parts following the shaft and an ordinary fixed joint following the nut. The nut mounts by a persistent native outer rim. A tilted nut initially exposed an orientation-dependent volume integration error of about 0.000039 mm³. Native rigid moves now preserve the verified source volume and independently validate the new topology and bounds.

Shortening the shaft from 7 to 6 mm made a saved +60° angle unavailable. The drive remained in history with a diagnostic after reopening, and changing it to −60° restored the current assembly. Detach preserved both moved bodies in one undoable change. Whole-model reusable insertion remapped both endpoints and verified both assembled placements.

The MacCad executable opened a disposable saved +90° drive and measured the nut at Z = 0.75–5.75 mm. Saving and reopening preserved that angle and both endpoint IDs. Importing its positioned STEP reproduced both solids and the nut's measured range.

The hosted native editor found Screw Drive through Command-K, previewed and canceled a neutral placement, then applied only the current +90° draft. Check Travel sampled 0°, 22.5°, 45°, 67.5°, and 90°. All 17 focused cases passed, and the full Xcode suite reported 875 passes, three opt-in skips, and zero failures in 263.68 seconds. Source hashes matched. All test instances exited, the temporary and recovery inventories returned to baseline, and managed test scratch was empty.

## Named product configurations

Compared a 10 × 6 × 4 mm plate and two-body pattern with a saved 0.25 in depth and three-body pattern. OCCT reported depths of 4 and 6.35 mm and volumes of 240 and 381 mm³ per body. The first two body IDs survived both variants. The third body's comparison ID survived Apply, Undo/Redo, and native save/reopen. A reusable copy kept the destination's existing configuration library.

The hosted app found Product Configurations through Command-K, captured and edited variants, previewed the thicker plate, canceled back to the current geometry, then compared and applied the chosen row in one edit. Capture and metadata edits retained the live native evaluation. Renaming a target and a formula dependency preserved their bindings. Removing and recreating a name left old bindings retired, and locked or invalid variants reported their own errors.

One comparison shortened a shaft from 7 to 6 mm while a +60° screw drive was saved. The variant reported the drive's invalid travel, another row succeeded, and the live nut kept its pose and native body. Invalidating that comparison retired its Apply token.

The MacCad executable reopened a native document with a quarter-inch variant and a second variant whose dependency was retired. It rejected a direct edit to a locked parameter, then rebuilt the unlocked depth from 4 to 6.35 mm while preserving the body ID. Save and reopen retained both variant records, their stable parameter IDs, the lock, and the original authoring unit.

All 12 focused tests passed. The full Xcode suite reported 880 passes, three opt-in skips, and zero failures in 267.91 seconds. The source hashes matched before and after testing. All test instances exited, managed scratch was empty, and temporary and recovery inventories matched their starting values.

## Verified STEP export

The hosted export workflow required a current verification receipt before it would save. The verified selection included a hidden body rotated 90° and translated away from the original. Both bodies retained identical long Unicode names with literal STEP escape text, distinct colors, millimeter units, and 160 mm³ volumes. The rotated body's bounds were (92, 25, 3) to (100, 35, 5) mm. Changing the selected bodies or the document revision made the old receipt unusable.

A separate file contained 100 bodies with the same product name, including two coincident occurrences with distinct styles. Readback retained all 100 roots and verified each placement independently. Canceling native verification and changing the model while verification was pending both prevented an old receipt from reaching Save.

Nine focused tests passed. The full Xcode suite finished in 286.44 seconds with 1,055 passes, three opt-in skips, and zero failures. The live MCP harness also exported and reimported STEP. Source checksums matched, both test processes exited, and managed scratch was empty. All 96 recovery paths matched the baseline and the test-generated window state was removed.

## Verified STL export for printing

The hosted export workflow selected four bodies, including one hidden body with a 90° rotation and a translation. **Per-body ZIP** produced four separately readable STL entries with unique, safe names. The rotated 120 mm³ part retained world bounds from (28, 3, 0) to (32, 9, 5) mm.

The separate-shell review identified an overlap and a containment. Changing the body list invalidated that review. Acknowledging the current warnings enabled a 48-facet STL with 2,128 mm³ of signed shell volume. **Native union** removed 508 mm³ of shared material, preserved the model bounds, and retained the disconnected part. The result measured 1,620 mm³.

An edge-touching pair required acknowledgment in **Separate shells**. Its non-manifold union failed and left the existing file unchanged. Canceling a blocked native write and changing the document revision during another write both preserved the existing archive.

The 10 focused tests and the full Xcode suite passed. The full run finished in 352.06 seconds with 1,052 passes, three opt-in skips, and zero failures. The desktop tool could not find a MacCad window for a separate save-panel walkthrough. The walkthrough instances and hosted test process exited, the managed scratch directory was empty, and all 96 recovery paths matched the baseline. The test-generated window state was removed.

## Configuration STL archives

Compared the counterbored mounting plate at 5.2 and 6.35 mm bore diameters with a hidden companion solid at (150, 75, 0) mm. The hosted Product Configurations export produced four positioned binary STLs and a JSON manifest. Independent `unzip` and binary parsing verified the ZIP and CRCs, distinct filenames, facet counts, body and configuration IDs, exact native measurements, and measured STL bounds. Archive export kept the current model, comparison, and history.

A 1.0029296875 mm wide part at X = 99,900 mm produced a valid ordinary 12-facet STL whose span lost 0.0029296875 mm to Float32 rounding. Configuration export rejected that pose and kept the existing destination. The same part near the origin exported successfully. Canceling at the publication checkpoint also kept the destination and cleared staging. A stale comparison ID was refused after a new comparison.

Native mesh probes covered cylinders, through bores, counterbores, an enclosed cavity, and cancellation. The cavity produced 24 facets and preserved its inward shell and 232 mm³ signed volume. Open edges, vertex-only shell contact, and intersecting triangles failed their respective checks. Exhausting the intersection candidate budget reported incomplete proof. ZIP probes checked the 64 MiB accounting rule with exact and one-byte-short test limits, nested UTF-8 names, and rejection of path traversal and normalized conflicts.

On December 11, 2026, the focused hosted run passed all 11 checks in 3.72 seconds. The full Xcode suite reported 884 passed, three opt-in skips, and zero failures, with 281.53 seconds elapsed for testing. Source checksums matched before and after the full run. All test instances exited, managed scratch was empty, and the temporary and recovery inventories matched their baselines.

## Configuration fabrication package

Compared the 5.2 mm mounting plate and a Quarter Inch variant while the plate was rotated and raised by an assembly joint to Z = 20–30 mm. Exported the Quarter Inch fabrication package through the hosted native document workflow. An independent ZIP check verified the editable model and its required B-rep, STEP, two binary STLs, A3 SVG, CSV, and proof manifest. The second solid was an imported hidden body. Reopened the packaged MacCad model with the same body identities, assembly joint, and required payload, then edited the named bore and confirmed the solid rebuilt. Independently imported the STEP and checked both named occurrences against their native volume and world bounds. The live model stayed at 5.2 mm.

Rendered and inspected the native SVG. It showed the rotated Top view, Front and Right views, the cut line, hatched Section A-A at world Z = 25 mm, and four Ø6.35 mm bores with Ø10 mm × 3 mm counterbores. The CSV included both solids and escaped the hidden body's formula-like display name. A changed drawing body or comparison invalidated the previous export selection. A malformed drawing and cancellation at publication preserved the prior destination and cleared staging.

Verified STEP retained two coincident occurrences of a tilted through-bore plate and enforced its stream byte limit. Native probes accepted an enclosed cavity and rejected a shifted cavity with equal bounds, area, and volume after checking shared material. The tested modeled lead screw and nut exceeded the native volume tolerance after STEP exchange and were refused by this verified package workflow.

The focused native Xcode run passed all 12 configuration and fabrication checks in 6.87 seconds. The December 11, 2026 full suite reported 887 passes, three opt-in skips, and zero failures in 269.85 seconds of testing. The tested source checksums matched before and after the run. All test instances exited, managed scratch was empty, and the recovery inventory matched its baseline. Removed the test host's Untitled window state.

## Fastener blanks and hole presets

Built all 16 metric coarse, UNC, and UNF socket-head blanks as single native solids and checked their nominal bounds and volume. In the hosted MacCad command, previewed a 1/4-20 UNC blank on an empty document using a named half-inch length. Its underside stayed at Z = 0 through an edit to three-quarter inch. The head face reference, body identity, Undo/Redo, and editable size survived native reopening. Measured sections through and below the hex socket, checked that the socket opens at the top, and reimported the STEP at the expected volume. An invalid 0.05 mm length kept the previously valid preview visible while disabling Apply.

Cut a 1/4-20 UNC tap pilot with an exact 5.1054 mm shaft and independent 9 mm counterbore in a metric document. Verified the named callout, save and reopen, native insertion, and Make Independent. Selecting Custom retained the exact bore, and typing or scrubbing the diameter cleared the preset. Undo restored the saved preset. A sketch-center Hole kept two M3 clearance bores and their blind countersinks in the drawing. A rectangular counterbore pattern with an inherited shaft retained its ordinary machining dimensions without attributing the inherited shaft to the preset.

Native probes also checked blind drill points, rigid rotation and reflection, wrong dimensions and seat, side breakout, and later material intruding into the bore. Legacy Hole payloads without a preset decoded unchanged. Invalid preset names, metadata, and mismatched saved diameters were refused.

The final focused Xcode run passed eight checks in 8.11 seconds. It included the existing modeled Thread engagement test and the meter-unit scrubber test, which verified that a diameter edit keeps its exact value when the field displays rounded text.

The December 11, 2026 full Xcode rerun passed 893 tests with three opt-in skips and zero failures in 269.03 seconds of testing. Source checksums matched before and after the run. All test instances exited, managed scratch was empty, and the recovery inventory matched its baseline.

## Catalog threads with entry relief

Built right- and left-hand M3 threads on native shafts and pilot bores. The section tests measured the entry diameters and confirmed that the groove rotates by the expected signed quarter turn across one-quarter pitch. The modeled volumes agreed with the groove and entry-relief calculations. Both matching pairs engaged by 0.5 mm with zero measured interference. The native cutter rejected the wrong tap-drill diameter, a thin bore wall, a shaft without the required runout, and a rim blocked by a shoulder. Exported a left-hand 1/4-28 UNF bore through STEP and reimported one solid with matching bounds and volume.

In the hosted MacCad editor, previewed a left-hand M3 shaft with a named 0.75 mm offset. An excessive offset kept the last valid preview visible and disabled Apply. Applied the valid Thread and verified the drawing leader used the physical relieved rim at Z = 5 mm while the note placed the first groove center at Z = 3.975 mm. Checked both positions after an assembly translation. Editing the named offset rebuilt the same body through Undo, Redo, and native save and reopen. Reusable insertion verified the exact rebuilt B-rep and retained the size, hand, and named offset on a new body identity.

The mirrored shaft's callout reported a right-hand thread. A side notch beyond the thread preserved the note. Moving the notch into the groove or splitting through the offset groove rejected the stale note. Saved three-field custom Thread records retained their original geometry mode and 32-pitch limit. The existing custom shaft workflow and modeled fit checks remained in the focused run.

Rendered and visually inspected the final native A3 PDF. The orthographic views showed the groove and the relieved tip, and the Top leader ended at the physical opening rim. The note recorded the M3 × 0.5 designation, left hand, 2 mm engagement, 0.75 mm offset, and Z = 3.975 mm groove start. All seven focused Xcode checks passed in 23.16 seconds.

The December 11, 2026 full Xcode run reported 898 passes, three opt-in skips, and zero failures in 281.26 seconds of testing. The source checksums matched the focused snapshot. All test instances exited, managed scratch was empty, and recovery matched its baseline.

## Manufacturing Checks

FDM measured 80 mm² of downward-facing facets on a moved T-shaped solid using its current build plane. Flat stock resting on its own build plane produced no overhang finding. A hidden solid that shared 32 mm³ with its neighbor appeared in the interference report. A face-touching solid produced no positive-volume finding. The bounded facet scan reported incomplete coverage when its triangle allowance was exhausted.

CNC flagged a 2.5 mm bore against a 4 mm tool and its 4.8× blind depth. The correction changed the shaft dimension, cleared both findings, preserved its separate depth binding and shared parameter definition, and kept the native body identity through Undo, Redo, and reopening. A correction above the counterbore's diameter could not produce a candidate. A valid correction preserved the seat and cleared the old tap-drill preset. Fitted-part checks identified the authored wall and clearance, and the clearance preview measured the proposed 0.3 mm gap.

Laser verified axial through-cuts on a 3 mm plate and verified an extrusion born sideways after it was moved upright. A tilted body, a counterbore, and two identical cap openings separated by an interior web required review. Native cap probes also rejected equal-area shifted openings and an enclosed missing volume while accepting round holes and a rounded through slot.

In the development app, opened a disposable counterbored mounting plate through **Model → Manufacturing Checks**. The CNC check with a 6 mm tool highlighted the plate in orange and reported its 5.2 mm shaft diameter. **Fit Finding** framed it. Switched between **Show Current** and the uncommitted preview. **Apply Correction** displayed a 6 mm shaft and retained the 10 mm counterbore. Undo restored the 5.2 mm shaft and its `bore_diameter` link. Discarded the trial changes and quit the test app. The native hosted workflow also verified temporary reveal of hidden stock, stale-preview invalidation after rechecking, and one-step Undo.

The final inspector walkthrough showed the finding, preview status, and Apply control alongside the highlighted plate. The seven focused Xcode checks passed in 2.33 seconds. The December 11, 2026 full Xcode run reported 905 passes, three opt-in skips, and zero failures in 280.86 seconds of testing. Source checksums matched the focused run and the final integrated build. Both walkthrough instances and the test host exited, managed scratch was empty, and the recovery inventory matched its baseline. Removed the test window’s temporary macOS state.

## Part Library

In the development app, saved a disposable Counterbored Mounting Plate as **Trial Mounting Plate**. The saved row showed the shaded part thumbnail. Exported a `.maccadlib` pack from the native library window. Opened a fresh model and reviewed the pack. The preview reported one incoming part and one duplicate name. Cancel left one saved row, and Apply added a second independent row.

With the fresh model named in the library's destination control, Return opened a one-body preview at the world origin. Cancel returned the destination viewport to empty. Applying the next preview restored the outline, extrusion, and **Four Counterbored Holes** as editable history. The 80 × 55 × 10 mm solid measured 42,462.882 mm³. One Undo returned the model to empty, and Redo restored the solid and feature. The source manifest checksum was identical after the native walkthrough. Discarded the destination and quit the development app.

In the final build, dragged the mounting plate thumbnail from the Part Library into a separate empty model's solid viewport. The inspector showed **XY Plane** and a one-body preview. Apply added a valid **Place Library Part** feature while keeping the authored geometry at 42,462.882 mm³. One Undo returned the receiving viewport to empty. Discarded the destination and quit the development app.

Fourteen focused Xcode checks passed in 7.39 seconds of testing. They verified editable native transfer between separate stores, grounded placement and retained rotation, PNG and embedded B-rep checks, atomic pack validation, capacity rechecking, and concurrent writes. The December 11, 2026 full Xcode run reported 914 passes, three opt-in skips, and zero failures in 279.78 seconds of testing. Source checksums matched before and after the suite. All test instances exited and managed scratch was empty. Removed one empty test recovery lease and temporary window state, then confirmed the recovery inventory matched its baseline.

### Complete component copies

The hosted native app saved a bracket component with one solid and two sketches, including the unused **Spare Guide**. At the world drop point (65, 20, 0) mm, **Component Origin** preview placed the 800 mm³ solid at X = 53–63 mm, Y = 23–43 mm and Z = 0–4 mm. The separate guide preview occupied X = 57–62 mm and Y = 48–55 mm on XY. Both kept the saved 90° rotation. Cancel restored the original model and camera. One Apply added the editable copy, Undo removed it, and Redo and native reopening restored the copied geometry. The source and the destination's original solid were unchanged.

A sketch-only laser layout saved and placed by the same origin workflow. A mixed library pack restored that entry alongside an older body-group entry, and the individual MacCad export retained the editable outline. The existing body-group placement test still passed.

All 18 focused Xcode checks passed. The December 12, 2026 full hosted suite reported 1,208 passes, three opt-in skips, and zero failures in 313.22 seconds of testing. Source and recovery inventories matched their baselines. The test host exited, managed scratch and the MacCad inventory in `/tmp` matched their baselines, and the temporary AppKit state was removed.

## Parts List

Three linked native copies grouped in one row after rigid Move, visibility, and assembly edits. A named thickness change updated the native unit volume and preserved the design identity. Make Independent split the quantity into two and one. Later machining and a historical source version produced separate rows, as did reflection, scaling, and equal names on unrelated bodies. The report flagged a failed rebuild and became complete after the failing feature was suppressed.

The hosted MacCad app opened a native Parts List panel for a committed model and reused it on a second command without changing the model. The CSV test opened a document in inches and verified that the export kept its native cubic-millimeter volume, quoted a Unicode name containing a comma and quotation marks, and recorded the source identities. Canceling the export or failing its final validation preserved the existing destination bytes.

## Part Library recovery

The focused hosted tests loaded a library containing a verified editable copy and a damaged row. The healthy part could be exported individually during recovery. Targeted removal preserved the healthy row bytes, and the repaired library could write a complete portable backup. An off-page or malformed row claiming an existing ID made that ID unavailable until the collision was removed. A reviewed reset was rejected after a concurrent change, and reset of an unreadable generation preserved neighboring files. Pack import still rejected malformed entries.

The integrated December 11, 2026 Xcode run covered both milestones with 924 passes, three opt-in skips, and zero failures in 279.86 seconds of testing. A separate three-test hosted run verified the AppKit panel after desktop automation could not attach to the test window. Source checksums matched the full-suite snapshot. All walkthrough and test instances exited, managed scratch was empty, and the recovery inventory matched its baseline. Removed the temporary macOS window state.

## Saved camera views

In the hosted MacCad app, orbited, panned, and zoomed a perspective view of an offset solid. Saved the view, wrote the native document, and reopened it. Recall interrupted an in-flight camera turn and restored the same perspective amount, world center, radius, zoom scale, angles, and viewport projection matrix. Blueprint, Section, feature history, and document revision were unchanged by recall. Additional tests checked both projection records, undoable metadata edits, strict limits, legacy documents, whole-document copies, and independent insertion.

## Native PNG export

Opened the Steel Bolt-Circle Flange and exported the isolated solid at 760 × 520 and the split Blueprint viewport at 1920 × 1080 through the hosted document commands. Inspected both PNGs and confirmed the six countersinks and central bore. Exported and inspected a solved 1800 × 1320 sketch with its 10 mm and 8 mm dimensions and constraint marks. Metal tests verified imported color and finish precedence, exploded offsets, exact section caps, UHD size, and camera depth after an aspect change. Canceled and stale exports preserved the previous destination bytes. The native desktop launcher ran but desktop automation could not attach to its window, so the named-view and image workflows were verified in the hosted app.

Fourteen focused tests passed in 2.77 seconds of testing. The three hosted camera and image workflow checks with the rendered attachments passed in 2.53 seconds. The integrated December 11, 2026 Xcode run covered both milestones with 938 passes, three opt-in skips, and zero failures in 280.02 seconds. The final source checksums matched. All test instances exited, managed scratch was empty, and the recovery inventory matched its baseline. Removed the temporary macOS test window state.

## Photo Studio

The hosted MacCad app exported the Steel Bolt-Circle Flange at 1920 × 1080 using Warm Workshop on the Sand backdrop. Inspected the PNG and confirmed the shaded central bore and six countersinks. The Metal tests checked live and PNG pixels, the three light rigs, world-axis rotation, exposure, finish precedence, and alpha in the exported file. Returning to Model restored the technical view and its Blueprint split. Switching modes and adjusting lights uploaded no new meshes and did not change the manifest or Undo history. Opening a copy reset the Studio settings, and a stale export request preserved the existing PNG.

## Slate Gradient and Aster finishes

The hosted MacCad app rendered the same editable Aster housing in Steel and Plastic at 2000 × 1250 with Slate Gradient, Softbox Reflections, Ground Shadow, and Ambient Occlusion. Both renders used the same camera and lighting. Steel showed sharper bands across the shoulder and inner bore, with higher sampled shoulder contrast than Plastic.

The Metal pixel check matched the live frame and opaque PNG byte for byte, verified that the transparent PNG cleared the backdrop while retaining opaque solid pixels, and matched Model frames before and after Studio. All 18 focused Studio and PNG tests passed.

## Studio ground shadows

Enabled **Ground Shadow** in the hosted MacCad document and inspected its 1920 × 1080 Warm Workshop PNG of the Steel Bolt-Circle Flange. The soft shadow sat beneath the flange with the bore and all six countersinks visible. A transparent test PNG kept the model opaque, rendered partial alpha in the shadow, and cleared the distant corners. Metal checks verified that orbit and exposure reused the mask. Changing placement regenerated it, Section removed the shadow of the clipped geometry, and hidden solids and underside views left no stray shadows.

## Studio ambient occlusion

Inspected the hosted app's 1920 × 1080 Warm Workshop PNG of the Steel Bolt-Circle Flange with ambient occlusion and ground shadow enabled. In a separate Metal fixture, ambient occlusion darkened a recess near an upright more than the open floor. The effect preserved all alpha bytes and all transparent background and ground-shadow pixels. Section clipping removed the upright's contribution. Camera pan, projection changes, and part movement invalidated the field. Adjusting exposure reused it. The UHD export path uses a 720 × 405 sampling target.

The 15 focused tests passed in 0.79 seconds of testing. The integrated December 11, 2026 Xcode run covered multi-body profile Cut and Studio ambient occlusion with 970 passes, three opt-in skips, and zero failures in 280.54 seconds. The source checksums matched. The test host exited, managed scratch was empty, and the recovery inventory matched its baseline. Removed the test-generated macOS window state.

## Direct world-axis placement

Delivered AppKit mouse-down, drag, and mouse-up events to the hosted native viewport for a 20 × 12 × 4 mm solid. The X handle moved its display by +15 mm with the original mesh and document revision. Escape returned to the pre-drag position. Releasing the second drag ran native Preview and moved the bounding-box minimum to X = 15 mm. Apply kept the body identity and its 960 mm³ volume, and one Undo recovered its initial version.

Separate checks verified signed X/Y/Z displacement, perspective math at a large world origin, end-on camera exclusion, and stale-draft invalidation. A translated and rotated plate kept its pivot and named parameter reference through drag, native rebuild, Apply, Undo/Redo, and an upstream dimension edit.

The 15 focused tests passed in 2.45 seconds of testing. The final hosted pointer and exported-photo checks passed in 2.15 seconds. The integrated December 11, 2026 full Xcode run covered both milestones with 949 passes, three opt-in skips, and zero failures in 280.97 seconds of testing. Source checksums matched before and after the suite. All test instances exited, managed scratch was empty, and recovery matched its baseline. Removed the temporary macOS test window state.

## Rotation rings

Dragged the X rotation ring of a 20 × 12 × 4 mm solid in the hosted AppKit viewport. The solid had a 90° Z rotation and a translated custom pivot at (10, −1, 3) mm. The pointer raised X to 90° without rebuilding the model during the drag. Escape restored the draft. Releasing a second drag ran native Preview and moved the bounds to (9, −4, −1)–(13, 16, 11) mm. Apply kept the body ID and the 960 mm³ volume. A saved copy reopened at the same pose, and Undo restored the original body version.

The Metal test compared the drag frames with a separately rebuilt OCCT solid at large world coordinates. It also checked the untouched instance of the shared mesh and the exact pre-drag frame after canceling. Math and document checks covered perspective, angle wrapping, edge-on rings, the exact center of mass, named angle formulas, and Undo/Redo.

The 18 focused tests passed in 0.70 seconds of testing. The integrated December 11, 2026 Xcode run covered rotation rings and Studio ground shadows with 959 passes, three opt-in skips, and zero failures in 279.37 seconds of testing. Source checksums matched before and after the suite. The test host exited, managed scratch was empty, and the recovery inventory matched its baseline. Removed the test-generated macOS window state.

## Transactional modeling plans

The visible MacCad MCP process staged a 30 × 20 × 4 mm plate and named and colored it aluminum. An alias supplied the profile ID to Extrude, and a typed result path supplied the new body ID to the metadata edit. The preview reported one solid at 2,400 mm³ while the accepted document stayed empty at revision 0. An invalid second step left revision 0 intact. Cancel discarded the staged body, and Apply rejected the canceled token. Applying a new preview advanced the document to revision 1. One Undo returned to the empty model, and Redo and native save and reopen preserved the body ID and finish.

The hosted AppKit document tests compared **Current** and **Proposed** through the same actions used by the inspector. They also verified a selection change invalidated a ready preview, and cancellation during preparation discarded a private step that had already rebuilt. A second live preview built a 62 × 42 × 10 mm plate with an 18 mm through-bore and reported 23,495.309951 mm³. The desktop session did not expose this window to the pointer tool, so Apply was verified through the hosted action and MCP.

The full Xcode suite passed 1,059 tests with three opt-in skips and zero failures in 281.84 seconds of testing. Source hashes matched before and after. Both Cyclone exploded drawing tests passed. All test processes exited, managed scratch was empty, and the recovery, macOS saved window state, and MacCad `/tmp` inventories matched their baselines after cleanup.

## Recorded modeling workflows

The hosted native document recorded a finished 30 × 20 mm sketch, a 4 mm Extrude, and an aluminum appearance change. Switching the camera to Top did not create a step. Replaying with a 7 mm thickness opened the shared preview with a new body ID and 4,200 mm³ of volume. Apply kept the aluminum finish. One Undo removed both features, and Redo restored the same replayed body.

The live MacCad MCP harness recorded a five-step steel plate with a through-bore, defined a typed thickness input, exported the workflow JSON, and imported it under a new library ID. Replaying at 8 mm verified 4,573.805329 mm³ on the destination's new body. The bore and appearance references followed the new IDs. Cancel preserved the empty destination. Apply committed once, and one Undo removed the workflow. The harness saved both native documents and closed them.

Storage checks reopened the saved library, preserved a damaged library while accepting a session-only workflow, and kept an existing file intact when a second writer held an older library snapshot.

The full Xcode suite passed 1,063 tests with three opt-in skips and zero failures in 282.21 seconds of testing. The live MCP harness passed again on the final build. Source hashes matched. The test processes exited, managed scratch was empty, and the MacCad recovery, macOS saved window state, and MacCad `/tmp` inventories matched their baselines after cleanup.

## Typed face sketches and pockets

On a 40 × 30 × 12 mm plate, the live MacCad process read the top cap's persistent reference, outward normal, and exact centroid at (20, 15, 12) mm. A transactional plan created a 3 mm-radius face sketch and a 6 mm inward pocket. Its exact volume matched an interactive native cut. A profile outside the stock failed at the pocket step and left the accepted model intact. Cancel discarded a valid preview. Apply added the two features in one Undo step.

The typed depth editor changed the pocket from 6 to 8 mm and kept the feature and body IDs. Changing the stock from 12 to 14 mm moved the face sketch to Z 14 mm and rebuilt the 8 mm pocket. Native save and reopen preserved the result. A separate hosted test cut Through All from the opposite cap, then converted the same pocket to a 3 mm blind depth.

An associative To Face extrusion finished at Z 13 mm with a 1 mm clearance. When an upstream roof extrusion moved its support face from Z 14 to Z 16 mm, the original extrusion followed it to Z 15 mm. A separate Through All plan removed the same 6 mm-diameter bore from 4 mm and 5 mm plates while preserving both body IDs.

The full Xcode suite passed 1,065 tests with three opt-in skips and zero failures in 280.54 seconds of testing. Source hashes matched, and the live MCP harness passed on the same build. All test processes exited. Managed scratch was empty, and the MacCad recovery, macOS saved window state, and MacCad `/tmp` inventories matched their baselines after cleanup.

## Selected sketch regions

In the hosted native viewport, a 60 × 40 mm outline and a divider crossing both sides produced selectable 800 and 1,600 mm² regions. Clicking inside the 800 mm² region started a 6 mm Extrude preview. Apply produced one 4,800 mm³ solid and retained the five authored sketch curves. Undo removed the extrusion, Redo restored its body ID, and the saved document reopened with the same region selected in Edit Feature.

Moving the divider from X 20 to X 30 mm rebuilt the selected region to 7,200 mm³ and kept its body ID. Native insertion reproduced the same volume in a new body with remapped sketch IDs. Removing the divider reported a lost profile reference. Focused tests also verified stable references through line reversal, exact volume from a nested opening, and exact Revolve volume from the selected region.

The full Xcode suite passed 1,070 tests with three opt-in skips and zero failures in 286.24 seconds of testing. The live MCP process verified region selection, volume, a second Cut that kept the target body ID, and save and reopen. Source hashes matched. The shared-build test hosts exited, managed scratch was empty, and the recovery inventory matched its baseline. A separate release app remained open and its shared macOS window state was retained.

## Curved sketch regions

Clicked the shared lens of two dimensioned 10 mm-radius circles in the hosted AppKit viewport. The selected outline showed two circular edges. A 6 mm Extrude matched the analytic lens volume. Changing one radius to 12 mm rebuilt the same body and feature IDs. Undo and Redo restored the two volumes, and Edit Feature in the reopened native document selected the same lens.

A divided circle drove a through-cut and a full Revolve. Both matched analytic volumes, and removing the divider reported the lost profile in both operations. Other focused checks covered circular openings, complementary arc spans, signed arc endpoint joins, picking near the exact boundary, tangent diagnostics, and remapping the circle IDs. The live MCP harness verified the three regions, bounds, exact extrusion volume, radius edit, and native reopening.

All 10 focused checks passed. The full Xcode suite passed 1,076 tests with three opt-in skips and zero failures in 284.46 seconds of testing. Source hashes matched. The test host exited, managed scratch was empty, and the recovery and MacCad `/tmp` inventories matched their baselines.

## Sketch-to-solid handoff

**Finish & Model** opened an 8 mm native preview from a 24 × 15 mm XZ sketch offset by 3 mm. Cancel retained the sketch and its revision with no solid. Using the same sketch again, a 5 mm preview applied as a 1,800 mm³ solid and reopened with the same body identity. Finishing that sketch after it was consumed used the ordinary edit flow.

The hosted AppKit viewport highlighted the two regions of a divided sketch and scoped picking to that sketch. Clicking the 800 mm² region showed a 6,400 mm³ extrusion preview. The open-outline check used **Edit Sketch** to return to the same source, close it, and generate a valid preview. Canceling before sketch acceptance opened no modeling task.

The face test waited for an explicit material operation. **Add Material** joined an 8 mm-high boss with a 4 mm radius directly at the supporting face and matched its exact volume. A 1 mm gap failed the connected-solid check. The joined result saved and reopened, and **Remove Material** from the same sketch previewed the exact inward cut on the same stock body.

All 15 focused checks and the live MCP regression passed. The full Xcode suite passed 1,081 tests with three opt-in skips and zero failures in 285.81 seconds of testing. Source hashes matched. Test instances exited, managed test scratch was empty, and recovery and MacCad `/tmp` matched their baselines.

## Save or Export

Opened **Save or Export** from native Command Search and canceled without changing the document. On a 24 × 16 × 5 mm plate, the editable save and copy retained the feature IDs. The copy opened with its own document identity. The STEP route retained the selected body, verified its exact geometry, and reimported at 1,920 mm³. The STL route retained the printing selection, and the selected-sketch PNG decoded successfully.

Changed the selection, camera, and document state in separate checks. A stale handoff opened no destination workflow. A repairable model could still be saved and offered the valid solids for STEP, with a rebuild message for solid images. The hosted native pointer also clicked **Open Library** and verified the callback ran after its sheet closed.

All five focused checks and the live MCP regression passed. The full Xcode suite passed 1,086 tests with three opt-in skips and zero failures in 284.65 seconds of testing. Source hashes matched. Test instances exited, managed test scratch was empty, and recovery and MacCad `/tmp` matched their baselines.

## Projected sketch source navigation

The hosted MacCad workspace rendered a dashed, linked guide and the source sketch name in the inspector. **Show Source** highlighted the exact edge on the 12 mm translated version of the stock, before a second 65 mm move. The Metal frame showed the cyan highlight. Returning via the Sketch workspace switch or Escape restored the destination sketch, its selection, and its camera without creating a document revision. Navigation while drawing a curve left the draft open.

Opening the source from an unchanged destination created no revision. Changing the stock width from 60 to 80 mm moved the downstream pin center from 42 to 52 mm and kept its body ID. Undo, Redo, and native save and reopen preserved the association. A separate case finished a pending destination radius change from 2 to 3 mm before opening its source. One Undo restored the former pin volume.

Four focused tests and the hosted Metal capture passed. The full Xcode suite passed 1,088 tests with three opt-in skips and zero failures in 287.16 seconds of testing. Source hashes matched. The Debug app and test hosts exited, managed scratch was empty, and recovery and MacCad `/tmp` matched their baselines.

## Automatic sketch previews

In the hosted AppKit workspace, choosing an Offset Outline boundary showed a 2 mm inset automatically. **Show Solid Preview** displayed its 1,472 mm³ wall. Entering 11 mm showed the collapsed-offset error, kept the earlier wall visible, and disabled Apply. The original 4,800 mm³ solid stayed committed.

With the OCCT worker held on a 4 mm check, the inspector accepted 5 mm and then 3 mm. The older wall stayed visible until the latest proof succeeded. The preview then showed 2,112 mm³, and Escape returned to the same sketch, selection, and camera. Apply and Sketch Undo each changed the draft once. Saving and reopening the native document retained the 3 mm offset and the original body identity.

A separate hosted test shortened the deadline to two seconds and kept the worker held. The editor reported the timeout, kept the last valid result, and accepted a manual Preview after the worker resumed. Mirror checked an existing extrusion automatically, and rectangular and circular patterns verified the latest layout before enabling Apply. Circular center picking suspended the check until the center was chosen.

All six focused tests passed. The full Xcode suite passed 1,090 tests with three opt-in skips and zero failures in 292.78 seconds of testing. The tested source hashes matched. The test app exited, managed scratch was empty, and recovery and MacCad `/tmp` matched their baselines.

## Canvas selection actions

In the hosted Solid viewport, a right click opened the native menu for the frontmost of two overlapping parts, while Shift-F10 used the selected background part. A finished Blueprint section cap offered part actions and its Hide action targeted the cut body. The cap provided no persistent face sketch action. Right and middle drags, including AppKit events with positions but zero deltas, kept their viewport navigation behavior. A double click on the model opened the creating Extrude.

An exact upper face on the stock translated 6 mm opened its sketch at Z = 14 mm. Editing the stock opened its base feature before the move. Unconfirmed deletion preserved the model. Confirmed deletion asked to review the downstream move, kept the source sketch, and reversed through Undo. Hide, Restore, and Isolate created no revision. A different selection, a replacement document, Measure, and a retained fallback body blocked obsolete actions.

The hosted Sketch menu used the current whole-curve selection. Right-drag panned, Shift-F10 opened the menu after canvas focus, and a focused text field retained input. Mirror and Delete used the existing sketch commands, and Sketch Undo restored the geometry. Hosted AppKit and Metal captures showed the visible action strips in each workspace.

All eight focused tests passed. The full Xcode suite passed 1,096 tests with three opt-in skips and zero failures in 291.60 seconds of testing. Source hashes matched. Test instances exited, managed scratch was empty, and recovery and MacCad `/tmp` matched their baselines.

## Editable solid group reuse

In the hosted MacCad window, **Insert Reusable Part → Selected Bodies** previewed the stock and fitted sleeve from a three-body source. Apply produced new body and feature IDs and kept the fitted link. Editing the copied extrusion from 5 to 8 mm rebuilt the sleeve to 2,016 mm³ and left the destination's existing stock and parameters unchanged. The group copied the two formula dependencies and omitted the unrelated solid and its parameter. An incomplete group reported the missing dependency, and clearing the selection retired the preview.

A two-body slider saved to the Part Library retained its joint, thumbnail, and internal placement. Dropping the group at (34, 29, 0) mm moved both bodies by (24, 33, −6) mm from the saved anchor. One Undo removed the drop, and Redo and native reopen restored the same IDs and joint. The portable library pack also reopened a slider with earlier consumed stock in its history and rejected damaged joint references.

All 20 focused hosted tests passed. The live MCP process verified the two-body preview, Apply, one-step Undo, and rejection of incomplete or conflicting selections, then saved and closed the disposable document.

The full Xcode suite passed 1,099 tests with three opt-in skips and zero failures in 292.39 seconds of testing. Source hashes matched. All test instances exited, managed scratch was empty, and the recovery and MacCad `/tmp` inventories matched their baselines.

## Inline solid dimensions

In the hosted MacCad window, the viewport editor for a drilled 30 × 20 mm plate showed its 6 mm depth and `stock_thickness` formula. Editing the shared input to 8 mm listed the affected shim parameter, plate, hole, and shim. The native preview showed the drilled plate and the rebuilt shim. Current and Proposed displayed the two proven shapes with the same camera. Apply preserved the feature formula and the named parameter identity.

Replacing the plate formula with `alternate_depth + 1 mm` grew the plate to 10 mm while the shim stayed at 320 mm³. Undo, Redo, and native reopening preserved the accepted formulas, configurations, and body IDs. In the focused checks, changing the draft while OCCT was held retired the old preview. A stale selection, an equivalent expression, and a thickness that broke the downstream fillet could not Apply. Focused cases also verified exact native results for blind and through holes, Revolve, Fillet, and Chamfer.

All five focused tests passed. The full Xcode suite passed 1,104 tests with three opt-in skips and zero failures in 293.97 seconds of testing. Source hashes matched. All test instances exited, managed scratch was empty, and the recovery and MacCad `/tmp` inventories matched their baselines.

## Staged sketch relations

In the hosted MacCad window, **Parallel** previewed a horizontal top edge over the dashed original slope of the skewed plate. The sketch went from one degree of freedom to zero. **Show Solid Preview** displayed the 2,268 mm³ extrusion with the same body version as the committed 2,628 mm³ extrusion. Returning to the sketch restored its camera, and Cancel preserved the starting draft and revision.

Apply retained the sketch entity IDs and the `upper_width` binding. One Sketch Undo restored the original profile, and Redo restored the proposal. Finish Sketch, document Undo and Redo, and native save and reopen preserved the expected volume, body version, and constraints.

The focused checks also verified batch Horizontal in one undo step, line-to-circle tangency, and rejection of a locked tangent, an ambiguous pair of touching profiles, and a through-hole that lost its stock. Moving away from a captured selection and restoring it while OCCT was held retired the old proof.

All six focused tests passed. The full Xcode suite passed 1,110 tests with three opt-in skips and zero failures in 298.27 seconds of testing. Source hashes matched. All test instances exited, managed scratch was empty, and the recovery and MacCad `/tmp` inventories matched their baselines.

## Resize an existing rectangle

In the hosted MacCad window, **Resize Rectangle** showed the original 24 × 16 mm outline dashed and the proposed 60 × 40 mm outline in blue. The fixed corner stayed at (3, 5) mm. The 8 mm extrusion preview kept the body identity and rebuilt from 3,072 to 19,200 mm³. A zero width showed a diagnostic and retained the previous preview with Apply disabled. Cancel restored the original draft and camera.

The local Command Search request opened the same resize preview, and a horizontal-line request opened the existing relation preview. Apply kept the original sketch and dimension IDs in one Sketch Undo step. Redo, Finish Sketch, and native reopen retained the geometry. The exported STL had positive signed volume of 19,200 mm³ and bounds (3, 5, 0) to (63, 45, 8) mm. Additional checks preserved a named width, rejected stale selection proof, and retained a centered construction anchor.

All 27 focused Xcode checks passed. The December 12, 2026 full suite reported 1,215 passes, three opt-in skips, and zero failures in 316.75 seconds of testing. Source and recovery inventories matched. All test instances exited, managed scratch and the MacCad inventory in `/tmp` matched their baselines, and the temporary AppKit test state was removed.

## Analytic sketch snaps

The hosted MacCad sketch showed the tangent marker and a line preview from an external anchor to the circle. The canvas drawing action placed its endpoint exactly on the tangent and left the sketch unconstrained. Bypassing snaps placed a separate guide at the raw pointer coordinates near the line and circle intersection. The hosted session did not deliver synthetic taps to SwiftUI. The placement check invoked the canvas drawing action, and a separate AppKit event check covered Option press and release.

The geometry and drawing tests covered finite and reversed arc spans, intersections at two zooms, outside and on-circle tangent anchors, stable target priority, dense-curve fallback, grid and axis priority, and coordinate-only placement. One Sketch Undo removed a line together with its snapped coincidence and Horizontal constraint. A 36 mm width edit rebuilt the 30 × 14 × 6 mm fixture from 2,520 to 3,024 mm³ and preserved its body version and the new horizontal edge. Native reopening retained the constraint and final volume.

The full Xcode suite passed 1,121 tests with three opt-in skips and zero failures in 298.26 seconds of testing. Source hashes matched. All test instances exited, managed scratch was empty, and the recovery and MacCad `/tmp` inventories matched their baselines.

## Extrude depth handle

The hosted native Metal viewport routed mouse-down, drag, and mouse-up to the arrow on a 30 × 20 mm XZ profile. Dragging changed the proposed depth from 8 to 12 mm without moving the camera. The Inspector and arrow showed 12 mm, and OCCT measured Y bounds of −12 to 0 mm and a volume of 7,200 mm³. Arrow-key steps moved the same depth by 1 mm and by 10 mm with Shift. Apply recorded one feature edit. Undo, Redo, and native reopening retained the expected solid and body version. STL had the same signed volume.

A reverse extrusion with a 2 mm start offset spanned Y = −2 to 10 mm at 12 mm depth. Symmetric at 12 mm reached 6 mm on each side, and adjusting only the reverse handle preserved the 8 mm forward depth in Two Sides. A perspective test verified the same total-span scale. Linked depth stayed bound, and Through All offered no depth handle. Escape retired queued geometry work and restored the original 8 mm proof. The pointer check also exercised window focus loss and viewport resize during an unfinished drag.

All five focused tests passed. The full Xcode suite passed 1,126 tests with three opt-in skips and zero failures in 297.75 seconds of testing. Source hashes matched. All test instances exited, managed scratch was empty, and the recovery and MacCad `/tmp` inventories matched their baselines.

## Native project package drops

The hosted app decoded a Finder-style AppKit pasteboard item over a dirty document with an uncommitted Move / Rotate preview. **Bearing Plate** opened in a separate native window at 800 mm³. Dropping the package again reused the pending or open document. Editing the new part from 4 to 6 mm thickness produced 1,200 mm³ and retained its body ID through save and reopen. The original document retained its preview, committed revision, and working Undo history.

Mixed and multiple items, nonlocal URLs, STEP, canceled drops, and stale drag sequences created no window. The ordinary package opener reported malformed content and a regular file with the `.maccad` extension. Both focused native window tests passed.

The full Xcode suite for package drops and feature comparisons passed 1,180 tests with three opt-in skips and zero failures in 309.71 seconds of testing. Build input checksums and the recovery inventory matched their baselines. The test hosts exited, and both managed scratch and MacCad entries in `/tmp` were empty.

## Move Bodies with a shared world pivot

The hosted MacCad app read bare lengths in centimeters, explicit millimeter values, and a 90° Z rotation from the Move Bodies panel parser. Native review showed Current and Proposed at the same scale. Applying the rotation about (10, 20, 0) mm and translation (7, −3, 2) mm placed the first plate at bounds (7, 17, 2)–(17, 37, 6) mm and the second at (12, 47, 2)–(17, 57, 8) mm. OCCT retained their 800 and 300 mm³ volumes and exact 10 mm separation. A third solid stayed stationary.

Cancel preserved the original package. Save a Copy wrote the original placements and kept the two-body review ready to apply in the copy. Apply added two editable Move / Rotate features in one revision and one Undo. Redo and a native save and reopen kept both body identities and placements. Editing the first plate's upstream thickness rebuilt its moved shape. A move beyond the modeling envelope, a stale body version, and a body controlled by a fixed joint were refused. All three focused tests passed.

The final Xcode suite covered Move Bodies, Slate Gradient, and hosted window lifecycle with 1,185 passes, three opt-in skips, and zero failures in 307.80 seconds. The grouped-hole window case passed three focused repetitions and the integrated run. Source and recovery checksums matched. The hosted app exited after testing, and managed scratch, MacCad entries in `/tmp`, and the temporary test window state were cleared.

## Named components

The hosted app found **Add Component** in Command Search and authored Bracket and Cover independently. The Cut picker offered the Bracket stock. A 4 mm bore took the 2,000 mm³ Bracket to 1,874.336 mm³, leaving the Cover at 1,000 mm³. Selecting the Cover feature activated its component, and increasing its thickness to 12 mm produced 1,200 mm³ while preserving both body IDs. Reopening retained the component names, feature and body ownership, and dimensions. The selected Bracket exported with the correct bounds and signed mesh volume. The native window showed Bracket active alongside both solids.

Focused tests verified Undo and Redo for component creation and renaming, implicit root ownership of older parts, rejection of foreign profile, stock and termination references, and an explicit linked copy across components. Inserting a complete reusable project remapped its named component and body IDs. Inserting one independent body put it in the destination component.

All four focused tests passed. The full Xcode suite finished in 312.40 seconds of testing with 1,189 passes, three opt-in skips, and zero failures. Build input and recovery hashes matched. Managed scratch and MacCad entries in `/tmp` were empty, and the hosted app had exited.

### Start a named part

The hosted app found **Start Named Part** in Command Search, confirmed **Front (XZ)**, and opened **Inspection Bracket · Sketch 1**. The component and empty sketch were created in one document edit. A stale plane click and a canceled native face check published neither. Drawing a 24 × 16 mm rectangle and choosing **Finish Sketch** opened the extrusion preview. At 7.5 mm, the 2,880 mm³ body occupied (3, −7.5, 5) to (27, 0, 21) mm. Undo and Redo traversed the extrusion, sketch geometry, and initial component and sketch. Native reopening and STL retained the same orientation and volume.

A viewport pick on the cap of a fixture rotated 90° about Z mapped back to the persistent authored face. The new component held a separate 96 mm³ body. Increasing the fixture depth from 5 to 7 mm raised it 2 mm. Moving and rotating the fixture again carried the new part with its supporting face. After reopening, choosing the underside as the replacement support moved the same solid to Z = 11–14 mm and kept its extrusion direction and volume.

All 21 focused Xcode checks passed. The December 12, 2026 full suite reported 1,218 passes, three opt-in skips, and zero failures in 331.49 seconds of testing. Source and recovery inventories matched. All test instances exited, managed scratch and the MacCad `/tmp` inventory matched their baselines, and the temporary AppKit test state was removed.

### Component visibility and isolation

In the hosted Solid workspace, hiding Cover left the Bracket solid and sketch overlay. Fit centered at (5, 4, 2) mm. Isolating Cover showed its 20 × 8 × 6 mm solid, centered at (110, 4, 3) mm. The Project timeline labels identified the owner of each visible feature row. A sketch-only Layout component fit around (110, 40, 0) mm and restored the previous camera on exit.

The visibility changes left the saved manifest identical. STL's All Visible scope still offered both visible parts. Reload cleared the component visibility and activation state, and the saved body and sketch settings still applied. Both new tests passed in the six-test focused component suite.

The full Xcode suite finished in 312.88 seconds of testing with 1,191 passes, three opt-in skips, and zero failures. Build input and recovery hashes matched. Managed scratch and MacCad entries in `/tmp` were empty, and the hosted app had exited.

### Component placement

The hosted MacCad app compared **Current** and **Proposed** for Bracket at a common scale. Translating by (40, 10, 3) mm and rotating 90° about Z moved its 800 mm³ solid from world bounds (3, 2, 0)–(23, 12, 4) mm to (28, 13, 3)–(38, 33, 7) mm. The adjacent solid stayed 5 mm away. **Back to Placement** returned to the draft, Cancel discarded it, and Apply added one Undo step. Measure reported centroid (33, 23, 5) mm for the placed solid.

Save and reopen preserved the local sketch coordinates and body and feature IDs. The bracket's local thickness edit from 4 to 7 mm rebuilt it at the same pose. Verified STEP and STL retained the world bounds. Native insertion gave the placed part independent identities and preserved its placement. An explicitly linked copy retained its verified shape when made independent, then stayed in place when the source moved.

A placed projection followed its source by 12 mm in X and 5 mm in Y, and the earlier design link retained its authored coordinates. An oblique circular projection withheld Apply. The drawing retained an exact Z = 4 mm section, the rotated 10 × 20 × 5 mm envelope, and the transformed hole callout at (37, 26, 7) mm in the native PDF.

All 12 focused placement, drawing, and projection tests passed. The first full run recorded one code-zero test-host exit during the existing downstream-review fixture. That fixture passed three targeted repetitions on the same build. The unchanged full rerun finished in 322.94 seconds of testing with 1,197 passes, three opt-in skips, and zero failures. Build input and recovery hashes matched. Managed scratch and MacCad entries in `/tmp` were empty, and the hosted app had exited.

### Component placement handles

The hosted native Solid viewport opened Move Component for Bracket at its authored origin of (12, 5, 2) mm. A pointer drag along X previewed 8 mm of movement on two component solids with no mesh uploads. Escape and window focus loss each restored the original pose and retired the release. Releasing a fresh drag opened exact review for both solids, and Cancel preserved the saved pose.

Dragging the Z ring rotated both solids 90° around the same origin. Exact review retained their 800 mm³ and 96 mm³ volumes and the independent solid's original kernel geometry. One Apply saved the pose, and one Undo restored both body positions. A 10 mm Shift-arrow step produced the same proposed pose and world bounds as entering the position numerically. Pointer assertions allowed 0.00001 mm for viewport projection. Keyboard and numeric comparisons kept their exact checks.

All 13 focused component and viewport renderer tests passed. The native window was captured with the Move Component controls visible and again in exact review.

The full hosted Xcode suite passed 1,198 tests with three opt-in skips and zero failures in 319.95 seconds of testing. Build input and recovery hashes matched. The test app exited, managed scratch and MacCad entries in `/tmp` were empty, and the temporary AppKit window state from the test host was removed.

### Guided component alignment

The hosted Solid viewport accepted the moving Bracket's front face and the exposed top of a stock block on another component. A foreground solid blocked the covered portion of the destination. The exact review opposed the face normals at a 2.5 mm gap, then matched the normals at a −1.25 mm gap after Back to Placement. Both kept the component's X = 4 mm and Y = 3 mm origin and the bracket's 800 mm³ volume. One Apply saved the pose, one Undo restored it, and Redo and native reopening reproduced the exact assembly.

The named straight-edge choices matched exact midpoints and reversed direction. The point choices produced coincident native vertices while preserving the authored rotation. Canceling a point preview while the geometry worker was held prevented the retired proposal from reaching Review. A fresh attempt completed against the same references.

All 15 focused component and viewport checks passed. The final native walkthrough verified that the inspector fits the default window width, both face references remain highlighted in Review, and the solved XYZ pose is visible. The full Xcode suite passed 1,200 tests with three opt-in skips and zero failures in 314.10 seconds of testing. The test host exited, the source and recovery inventories matched, and the managed scratch, AppKit window state, and MacCad entries in `/tmp` were cleared.

## Compare a modeling feature

The hosted Solid workspace opened **Four Counterbored Holes** on the Counterbored Mounting Plate while **10 mm Plate Blank** stayed selected. The comparison showed one solid in each frame. The updated cyan plate showed all four new counterbores. Stock volume decreased from 44,000 mm³ to 42,462.882 mm³. The exact difference matched −489.28π mm³. Both views used the same isometric framing.

The two focused workspace tests verified that the panel preserves the camera, selection, document revision, and Undo history. Escape dismissed the pinned panel. Entering a new hover retired the pending target, and leaving the new target prevented a late result from reopening the panel.

The four focused core tests verified depth-tested PNGs for the bore, shared framing through a rigid move, consumed-body counts after Union, and explicit diagnostics for suppressed or unavailable features. Five existing Part Library geometry and thumbnail checks passed alongside them.

## Direct sketch drawing and temporary pan

The hosted native Sketch workspace routed AppKit press, drag, and release events onto XZ. Dragging opposite corners created a 60 × 40 mm rectangle. Dragging from the center to the rim created a circle with a 5 mm radius. The exact **Diameter** field also accepted the named 10 mm `bore` input. The 8 mm extrusion matched 8(2,400 − 25π) mm³, or 18,571.681 mm³, in OCCT. Reopening preserved its body version and dimensions. STL retained the opening and the matching signed volume within tessellation tolerance.

The same native canvas placed a dimensioned 12 mm × 1 in rectangle, a slot with an exact center distance and width, and a chain of joined lines. Each completed shape or segment took one Sketch Undo step. Escape retired an unfinished press without adding an edit. Middle-button and Space pans retained the click anchor and typed sizes. Releasing kept the pan, while Escape, focus loss, or stale input restored framing. Right-click and Shift-F10 still opened the sketch context menu.

Eight focused sketch and inference tests passed. Five focused navigation and context-menu tests passed.

## Toolbar operation drops

In the hosted MacCad window, clicking the native Extrude toolbar button opened the regular command. The drop workflow highlighted the smaller of two closed XZ regions and previewed only that region. Its exact bounds were X = 80–100 mm, Y = −8–0 mm, and Z = 0–10 mm, with a volume of 1,600 mm³. Cancel preserved the starting sketch and history. One Apply created the body, and Undo, Redo, and native reopening kept the expected region, body version, and dimensions.

Fillet and Chamfer targeted the same persistent sharp edge of an XZ plate. The 1 mm Fillet preview matched the analytic volume of 1,600 − 20 × (1 − π/4) mm³. The 1 mm Chamfer preview removed exactly 10 mm³, and Apply preserved the body identity. Empty space, an ambiguous corner, a hidden or occluded sketch, and stale or other-document drag sources left the model untouched.

All three focused tests passed. The hosted checks sent AppKit events to the actual toolbar button and exercised the viewport drop destination directly.

The integrated full Xcode suite also covered direct sketch drawing and temporary panning. It passed 1,172 tests with three opt-in skips and zero failures in 306.27 seconds of testing. Build input checksums and the recovery inventory matched their baselines. Only the existing user MacCad instance remained, and the managed scratch folder and MacCad entries in `/tmp` were empty.

## Connected sketch Translate and Deform

The hosted native canvas showed both tools in its floating toolbar. For the screenshot, the test drove the canvas gesture handlers to preview an XZ plate at 40 × 35 mm while its 25 mm original height remained dashed. The inspector showed the named `plate_width` still at 40 mm. The captured preview left the draft untouched.

The released XZ gesture rebuilt the same 6 mm solid from 6,000 to 8,400 mm³. The tests also verified physical bounds, one Sketch Undo, Redo, native reopening, positive STL volume, and a post-reopen change to the named width. The XY translation carried a rounded profile and a construction T-junction 15 mm in X and −8 mm in Y, preserved its radius expression and exact solid volume, and left an unrelated fixed circle in place. A YZ case canceled downstream work while the geometry worker was held, then completed a fresh gesture. A separate existing Hole outside the translated stock blocked release. Invalid locked-axis and collapsing targets, Option bypass, and stale release left the original draft intact.

All 22 focused sketch and relation tests passed. The integrated Xcode suite with both templates passed 1,139 tests with three opt-in skips and zero failures in 299.86 seconds. Build input checksums and the recovery catalog matched their baselines. All test instances exited, and managed test scratch and MacCad entries in `/tmp` were empty.

## Editable part templates

The hosted native File menu opened an untitled Mounting Plate. The 80 × 50 × 5 mm starting solid had four Ø3.2 mm through holes. Editing it to 100 × 50 × 6 mm with Ø4 mm holes and a 15 mm horizontal edge offset kept the same body ID and moved the holes to X = ±35 mm and Y = ±15 mm. Native shop drawing callouts followed the edits, which also survived Undo, Redo, and package reopening. The viewport was captured with the native Metal renderer.

Two Parametric Box documents opened with independent IDs. Editing one from its 80 × 50 × 20 mm default left the other at its original dimensions. File → New still opened a blank document. Both focused template tests passed.

## Dependency Inspector

The hosted native panel traced a disposable Mounting Plate from `blank_width` through its derived `plate_width`, outline, extrusion, hole-center sketch, holes, and final body. The shortest paths and roles matched the authored links. Back and Forward returned to the same items, and tracing from the body reached the Hole as its current writer. Suppressing the Hole refreshed the open panel to the Extrude writer. Undo restored the Hole and its original exact volume.

The test dispatched the registered Model menu action. In a host without a key or main document window it could open the same panel through the scene command. Inspecting a curve in an edited sketch kept the original draft and selection. Browsing left the committed revision, Undo/Redo, and exact OCCT shape intact. The graph tests also covered missing and suppressed inputs, a downstream producer, dormant Split output, cycle reporting, pagination, and the stable ID of a retired configuration binding. All seven focused tests passed.

## Movable sketch labels

In the hosted native sketch, AppKit drag events moved the R8 dimension and a Horizontal glyph away from a fixture plate. Their leaders remained attached. A click still opened the corresponding inspector item. Escape discarded a second drag, and switching to Solid and back preserved the placed labels for the open sketch. Shift-arrow moved the focused label by 20 screen points, and Home restored automatic placement. The exact extruded body, its history, and the draft were unchanged.

The annotation layout kept manual labels clear of reserved controls and placed automatic labels around them. A dense fixture verified the 128-label limit per family, visible crowding feedback, and priority for placed and focused marks. Automatic annotation layout remained available for PNG export.

All eight focused annotation tests passed. The integrated Xcode suite passed 1,150 tests with three opt-in skips and zero failures in 302.87 seconds. All test instances exited. Build input checksums and the recovery catalog matched their baselines, and managed scratch and MacCad entries in `/tmp` were empty.

## Sketch reference dimensions

The hosted native Sketch workspace showed measured line lengths and an undriven R5 bore with dashed reference leaders. The other R5 bore already had a driving dimension and did not receive a duplicate reference. The Sketch References menu changed selection scope, and positioning used the same AppKit canvas path as existing label placement.

Make Driving adopted the current R5 geometry. A later edit to R6 reduced the exact 8 mm plate volume by 88π mm³ with the same body identity. All 11 focused checks passed, covering display units, construction geometry, positioning, the plot used by Sketch PNG, and preservation of the sketch on passive inspection.

## Stable parameter links

The native Parameters ledger showed the original `shop_drill` link as missing while a new `shop_drill` with a 5 mm value was already in the document. The hosted parameter workflow renamed the original drill parameter, reused its old name, then deleted the renamed identity and saved and reopened the part. The Hole stayed blocked until Rebind selected the replacement identity. The physical gauge kept its exact OCCT solid and stayed eligible for fabrication export. The plate's upstream shape was available for inspection and excluded from STEP and STL scope until repair.

Repair restored the same body version and rebuilt all four holes from Ø3.2 mm to Ø5 mm, reducing the solid volume by 73.8π mm³. Undo restored the missing link and Redo restored the repaired geometry. The 57 focused tests also covered saved drawing sections, stable copy identities, same-document sketch paste through renames, and rejection of stale bound formulas that would otherwise use a namesake.

The final Xcode suite, including the reference dimension and parameter repair tests, passed 1,163 tests with three opt-in skips and zero failures in 304.06 seconds. The build inputs matched their pre-test checksums. All test instances exited, the recovery inventory matched its baseline, and no MacCad test scratch or `/tmp` entries remained.

## Native input acknowledgment

On the development Mac, a native pointer press reached the first Metal frame showing the new viewport state in 211 ms for Hide Body and 232 ms for Cancel Preparation. The `plate-25-v1.maccad` recompute was in flight for both actions and both frames. The driver let five geometry requests complete and held the sixth at the worker boundary. Hide Body acted on a separate document. Cancel preserved the original committed revision and solid after the worker was released. The driver requests the changed frame when needed. Formal AT-10 acceptance uses unassisted playback on the reference Mac and its built-in display.

On December 9, 2026, the Debug build at `4dd90dc` passed the hosted native pointer check. Hide Body reached the first updated Metal frame in **153.85 ms**, and Cancel Preparation in **246.35 ms**, both within the 250 ms limit. The worker was still busy at both pointer presses and both frame acknowledgments. Cancel preserved the original committed revision and solid. Both test windows closed, the MacCad test host exited, and `.build/test-scratch` was empty after the run.

Run the opt-in hosted driver from the repository root.

```sh
mkdir -p .build
response_root="$(mktemp -d "$PWD/.build/native-response.XXXXXX")"
TEST_RUNNER_MACCAD_NATIVE_RESPONSE_ROOT="$response_root" Scripts/test-maccad.sh \
  -only-testing:MacCadTests/PhaseThreeTests/testNativeResponsivenessDriver
```

After `hide-body-ready` appears in the output directory, click the eye beside Body 1 in the **Hide Body** test window. After `cancel-ready` appears, click **Cancel** in the **Cancel Preparation** test window. The driver writes `report.json`, closes its windows, and exits with the hosted test process.

## Native midplane and angled sketch reference repair

On December 12, 2026, the hosted native checks recovered both supports of a blocked midplane and the planar face and straight hinge of a blocked angled sketch. The Metal preview showed the midplane's original supports at 4 and 10 mm in magenta and the replacements at 8 and 18 mm in cyan. Its dependent extrusion rebuilt in the preview. Both repairs kept sketch and body IDs, constraints, signed offsets, and the angled sketch's named 30° parameter. A preview that broke a dependent join reported that feature and kept Apply unavailable. Back to References discarded the proof. Cancel restored the committed model and camera. Apply, Undo, Redo, and save/reopen retained the expected references and geometry.

The 12 focused Xcode tests passed. The full Xcode suite passed 1,225 tests with three opt-in skips and zero failures in 320.9 seconds. Tested inputs and all 48 recovery entries matched the baseline. The test app exited, managed scratch was empty, and no MacCad files appeared in `/private/tmp`.

## Native bounded-profile Sketch DXF

On December 12, 2026, the native File menu opened the Sketch DXF save sheet on a disposable two-circle sketch. Its Profile menu offered three solved regions and selected the center lens, 10 × 17.321 mm at local (20, 20). The hosted exchange test exported that lens in inches as two circular arcs, reopened it as an editable sketch in MacCad, and verified the original bounds and analytic volume through a 6 mm OCCT extrusion. An annular export retained its circular opening and omitted the separate contour. An upstream radius edit expired the open export options and preserved the existing destination.

All 19 focused checks passed. The full Xcode suite on the integrated build passed 1,223 tests with three opt-in skips and zero failures in 289.4 seconds. The app and test host exited. Managed scratch and `/private/tmp` were clear of MacCad test files, and all 48 recovery entries matched the baseline. The two MacCad window-state files generated by the suite were removed.

## Native sketch-plane Hole stock capture

On December 12, 2026, **Capture Intersecting Targets** found the two plates reached by reverse drilling from the layout sketch. It omitted the plate on the other side of the layout and the clearance plate whose bounding box overlapped both drill centers. At 8.5 mm blind depth only the near plate was captured with a flat bottom. A 90° drill point also reached the offset plate. The native Preview measured removal of 24π mm³ and 2.25π mm³ and displayed both cuts. Cancel and an empty capture kept the prior scope and settled result. Apply, save/reopen, and Edit Feature retained the explicit stock order, body IDs, centers, depth, and direction.

All 18 focused Xcode checks passed. The full Xcode suite passed 1,224 tests with three opt-in skips and zero failures in 292.7 seconds. Tested inputs and all 48 recovery entries matched the baseline. No MacCad app instance or managed scratch remained. No MacCad files appeared in `/private/tmp`, and the test-generated window-state files were removed.

## Native trimmed-face extrusion termination

On December 12, 2026, an extrusion with **Require Face Coverage** followed a sloped end face moved 2 mm upstream and preserved its feature and body IDs. Its independent 1 mm end offset stayed perpendicular to the face. Moving a hole beneath the projected profile blocked the feature while the saved planar reference remained resolvable. Undo restored the previous solid. Redo brought back the coverage failure, and save/reopen preserved the repaired state and coverage option.

A reverse patterned Cut preview proved both copies. Moving the second copy over an opening identified **Row 1, Column 2**, kept the prior valid result, and disabled Apply. The local MCP harness also verified finite termination, save/reopen, and conversion to Fixed Depth. All seven focused Xcode tests passed.

The integrated full runner used two Xcode workers and reported 1,227 passes, three opt-in skips, and zero failures in 154.1 seconds. Source hashes and all 48 recovery entries matched the baseline. Both test hosts exited, managed scratch was empty, and the test-generated macOS window state was removed.

## World-space sketch point measurement

On December 12, 2026, the Solid viewport measured two points in a document with no solids. One point was at world (2, 3, 0) mm. The other was on an XZ sketch in a rotated and translated component at world (5, 7, 12) mm. Native point clicks and the named endpoint menus gave **13 mm** with signed differences of **+3, +4, and +12 mm**. The test clicked off the center of each mark to confirm that the reading used the solved point. A third click began a new pair.

A parameter edit moved the second point to (5, 11, 12) mm and the live span changed to √217 mm. Undo and Redo restored the corresponding readings. Hiding the component or a sketch cleared only the affected endpoint. Measuring and choosing endpoints created no history edits. The local MCP harness returned the same 13 mm and world coordinates from a separate two-plane sketch fixture and rejected a repeated point ID.

All six focused Xcode checks passed. The two-worker full suite passed 1,228 tests with three opt-in skips and zero failures in 149.9 seconds. Source hashes and all 48 recovery entries matched the baseline. Both test hosts exited, managed scratch was empty, and the test-generated window state was removed.

## Local MCP Sketch DXF exchange

On December 12, 2026, `maccad_import_sketch_dxf` staged an inch-scale slot outline and circular opening as an editable XZ sketch. A hosted native check showed the proposed curves in an isolated, rotated and translated component before Apply. One Undo removed the imported sketch. The stdio harness exercised Cancel, Apply, Undo and Redo, save and reopen, and an import-to-extrude plan with a units override. The resulting solid matched the exact expected bounds and volume.

The stdio harness exported the five analytic boundary curves by both contour and bounded-region reference. Both exports retained the two semicircles and the circular opening at full scale. Invalid or incomplete contour choices, stale revisions, and an omitted overwrite flag preserved the existing destination. Hosted tests also canceled an export during OCCT verification and changed the document revision during another, then checked the original bytes and absence of staging files.

All seven focused checks passed. The full two-worker Xcode suite passed 1,231 tests with three opt-in skips and zero failures in 149.4 seconds. Both test hosts exited, the managed scratch directory was empty, and all 48 recovery entries matched the baseline. The test-generated window state was removed.

## Local MCP construction-plane reference repair

On December 12, 2026, local MCP selected ordered replacement faces for a blocked midplane and rebuilt the dependent extrusion to 144 mm³. The native viewport showed the recovered and replacement references. A nonparallel pair failed before Apply. Reordering or reselecting the pair retired the old proof. Apply created one Undo edit. Redo and save/reopen kept the verified support order.

For an angled sketch, the selected planar cap reported four straight hinge edges and omitted the circular opening. An adjacent face gave the shared straight edge a different choice ID. The top face's choice was rejected on the adjacent face. The repaired hinge raised the dependent part by 8 mm while retaining the named 30° angle, −1.5 mm signed offset, sketch identity, and 48 mm³ volume. Cancel discarded a ready preview and its proof.

All nine focused native checks and the MCP stdio harness passed. Both hosts exited before finishing the first full run. A rerun on identical test inputs passed 1,233 tests with three opt-in skips and zero failures in 150.2 seconds using two workers. Both test hosts exited normally on the rerun. Managed scratch and MacCad artifacts in `/private/tmp` were absent, all 48 recovery entries matched, and the test-generated window state was removed.

## Local MCP Revolve and Hole

On December 12, 2026, one native MCP plan revolved two annular flanges and drilled four 4 mm holes through both from a shared layout. The preview reported the ordered stock versions, preserved the two body IDs, and left the committed revision untouched. The exact finished volumes were 2,872π and 1,795π mm³. Cancel retired the plan. Apply installed all steps in one Undo edit. Undo, Redo, and save/reopen verified the expected stock and geometry.

The stdio harness also verified exact target capture for sketch-plane drilling and a captured Revolve Cut. A named 360° angle trimmed the two flange outer radii to 17 mm and excluded a nearby hub. The face-based Hole used a named 4 mm shaft diameter and a four-position pitch-circle counterbore pattern. Native measurements confirmed that it removed 104π mm³.

All 19 focused native checks and the MCP stdio harness passed. The full two-worker Xcode suite passed 1,234 tests with three opt-in skips and zero failures in 150.5 seconds. Both test hosts exited, managed scratch and MacCad artifacts in `/private/tmp` were clear, and all 48 recovery entries matched the baseline. The test-generated window state was removed.

## Local MCP sketch geometry and edge finishes

On December 12, 2026, the live MCP stdio harness staged a cubic profile with a circular opening plus a construction arc and point. It preserved the aliases for all five entities and six native constraints. Changing the named opening radius from 2 to 3 mm reduced the 8 mm extrusion from (2,400 − 32π) to (2,400 − 72π) mm³ and preserved its body and feature IDs. The harness saved and reopened the sketch, verified a 2 mm face offset and a 3 mm point span, and reused typed sketch point aliases in a later Hole step. Invalid references and canceled previews left accepted history untouched.

The native review showed the curved profile and two separate edge finishes. The Fillet kept the original body ID and removed 180 × (1 − π/4) mm³. The asymmetric Chamfer kept its body ID, put the 3 mm setback on the top face and the 2 mm setback on the side, and left 1,860 mm³. Current and Proposed showed two and three solids respectively. Apply committed all four steps as one edit. Undo and Redo restored the corresponding geometry. The stdio harness also verified variable-radius Fillet, equal-distance and distance-angle Chamfer, and named unequal bevel dimensions through save and reopen.

All 12 focused Xcode tests and the native stdio harness passed. The full Xcode suite used two workers and passed 1,235 tests with three opt-in skips and zero failures in 151.6 seconds. Both hosts exited, managed scratch and MacCad artifacts in `/private/tmp` were clear, and all 48 recovery files matched the baseline. The Debug test host replaced two shared AppKit window-restoration files. The test-generated files were removed after verifying their executable identity. The existing release app stayed open.

## Local MCP staged geometry discovery

On December 12, 2026, the native MCP harness divided a sketch into regions of 240 and 480 mm² and read them on separate pages. It passed the first region's reference to an 8 mm Extrude. The resulting 20 × 12 × 8 mm block had 12 straight edges. A location query matched the top-front edge at (10, 0, 8) mm, and the planar query verified the top cap's +Z normal and centroid at (10, 6, 8) mm.

The same plan applied a 3 mm top setback and a 1 mm front setback, preserving the body's ID at 1,890 mm³. The native hosted test checked both setbacks at the ends of the edge and showed that read-only discovery did not use the 16-edit budget. Standalone queries saw the committed document during Preview. A wrong match count, a stale producing feature, and Cancel all preserved the original revision. Apply, one Undo, Redo, and native reopen retained the expected geometry and the accepted region, face, and edge references.

All eight focused native Xcode tests and the live MCP harness passed. The full Xcode suite used two workers and passed 1,236 tests with three opt-in skips and zero failures in 149.82 seconds. Both test hosts exited. Managed scratch and MacCad entries in `/private/tmp` were clear. The release app remained open, all 48 recovery files matched the baseline, and AppKit window-restoration state matched after cleanup.

## Local MCP component alignment

Run `NativeComponentTests` and `ModelingPlanTests`. Translate the bracket in a plan, find the placed extrusion caps, then align the bottom face 2.5 mm above its neighbor. Check that the proposed minimum is (39, 15, 8.5) mm and that one Undo restores both steps.

The [MCP harness](../../docs/mcp.md#verify-a-build) checks opposing and matching face normals, reversed straight edges, vertex translation, cancellation and saved placement after reopening. Reject stale feature IDs, mismatched geometry, same-component references and gap options on vertices.

On a disposable copy of [Kestrel Rail Vise](../../Examples/README.md#22-kestrel-rail-vise), set the opening to 12 mm. All seven sliding solids must move −44 mm along X. Verify the 13 fixed solids and 60 feature records stay unchanged. Undo restores the 56 mm opening. Redo, save and reopen to check the 12 mm result.

## Local MCP component placement

Run `NativeComponentTests` and `ModelingPlanTests`. Moving the bracket by (40, 10, 3) mm and then setting Z rotation to 90° must preserve its authored coordinates and its neighbor’s bounds. One Undo restores the original placement.

Run the [MCP harness](../../docs/mcp.md#verify-a-build). Verify component creation, sketch ownership, placement, renaming, cancellation and save/reopen. Check that a bad component ID, malformed translation or out-of-range rotation rolls back all preceding steps.

On a copy of [Orion Index Table](../../Examples/README.md#21-orion-index-table), rotate the index arm to 90° about Z. Its five bodies retain the 19 mm placement height. The handle insert’s center moves to XY (0, 54) mm. The eight fixed bodies and all 40 feature records stay unchanged.

## Local MCP configuration archives

The stdio harness exports short and long variants in requested order, reads back the ZIP and checks native and STL volumes, triangle counts, STEP proof, SVG, parts CSV and editable project. Reopening the 720 mm³ part leaves the original at 240 mm³. Failed rebuilds, stale revisions and overwrite refusal preserve an existing ZIP. An unknown drawing body creates no file.

On a disposable [Atlas](../../Examples/README.md#25-atlas-radial-cooler), the STL archive passed its ZIP integrity check with 36 Tower meshes and 20 Low profile meshes. The multi-body package required a drawing selection. With **Mounting flange** selected its SVG section was at Z = −2.5 mm with no warnings. The extracted project reopened with 20 solids and the original retained all 36.

## Local MCP parts list

The stdio harness creates a 288 mm³ shim and a linked copy, hides the copy and verifies a single row with 576 mm³ total volume. It tests spreadsheet quoting and formula protection, preserved destination bytes on stale revision and overwrite refusal, and Undo after export. On a copy of [Pulsar](../../Examples/README.md#29-pulsar-socket-bank), hiding the sixth barrel retains all 26 parts in six rows and increments the barrel row's hidden count. Undo restores the original list.

## Local MCP manufacturing checks

The stdio harness screens an extrusion for FDM and laser, checks a 2.5 mm blind pilot 12 mm deep against a 4 mm CNC tool and verifies a 4.8 depth ratio. Preview clears both warnings. Cancel preserves the manifest, and Apply rejects the old preview and the current-geometry view. Applying a fresh preview changes volume in one revision. Undo, Redo and reopen preserve the expected geometry.

On a copy of [Nova](../../Examples/README.md#28-nova-inspection-gauge), preview and apply the 9 mm tool correction on **Left pitch circle**. Exact rim measurements change from 6 to 9 mm on the left and stay at 6 mm on the right. Undo returns both to 6 mm.

## Local MCP trimmed measurements

Run the stdio harness. Verify 8 mm between two disjoint coplanar faces during plan preview. After Apply, measure the paired vertices, edges and mixed picks in both orders. The signed X component must reverse. Check face and edge angles, a 4 mm wall sample, 6 mm circular edge and cylindrical face diameters and a 20 mm pitch circle. A cap cannot stand in for its rim. Reject repeated picks and a stale producer. All reads preserve the manifest.

On [Nova](../../Examples/README.md#28-nova-inspection-gauge), reduce the left disc depth from 10 to 8 mm and read fresh selectors. Verify the top-face gap changes from 8 to √68 mm. Independently measure 48 and 44 mm pitch circles.

## Local MCP exploded views

Run the hosted exploded editor and Cyclone drawing tests and the stdio harness. A 10 mm shift along [3, 4, 0] should move the preview by [6, 8, 0]. A manual edit must prevent a stale Apply or Cancel from changing the draft. Reject duplicate body membership, missing bodies, zero directions and stale revisions. Verify Cancel, saved IDs after native reopen, both PDF styles, existing-file protection and Undo after clearing the layout.

On [Vega](../../Examples/README.md#27-vega-exploded-assembly), compare the nine saved groups with the assembled model. Raise **Spindle and collar** by another 30 mm, then Undo. Export both PDFs from the saved layout and verify the assembled inset and group labels.

## Local MCP Part Library

Run `ComponentLibraryStoreTests`, `PartLibraryGeometryTests`, `NativeComponentTests` and `ModelingPlanTests`. Verify that a stale name cannot confirm removal and that exporting to an occupied destination preserves the original package generation and pack contents.

Run the stdio harness in an isolated Debug library. Verify damaged-row removal, stale recovery rejection, sketch-only and body captures, duplicate-name pack review, Cancel, single-use import and independent placement. Delete the saved test entries after the placement preview, apply the reviewed solids, Undo, Redo and reopen. The copied body IDs must survive.

On a disposable [Vega Roller Carousel](../../Examples/README.md#26-vega-roller-carousel), capture **Guide roller**, then insert it at the origin. Verify seven new bodies, a locating pin from Z = −5.5 to 0 mm and 49 solids after Apply. Undo must restore 42.

## Local MCP product configurations

Run `ModelConfigurationTests` and `ModelingPlanTests`. Capture two variants, edit the second through a parameter ID returned in the plan, compare and preview it. The 4 mm plate should appear 12.7 mm thick in Proposed. Apply must retain that solid and advance one revision. One Undo restores the original depth and configuration list.

Run the stdio harness. An invalid zero depth must produce a diagnostic beside a valid 240 mm³ row. Reject duplicate IDs, duplicate overrides and stale revisions. Cancel the repaired preview, then apply it and reopen the 720 mm³ plate. Recapture in place and delete one variant while retaining the other.

On a copy of [Atlas](../../Examples/README.md#25-atlas-radial-cooler), compare Tower and Low profile. Verify 36 and 20 bodies respectively. Preview and apply the shorter variant, Undo, Redo, save and reopen. Both configurations must remain available.

## Local MCP screw drives

Run `ScrewDriveTests`, `LeadScrewTests`, `AssemblyMotionTests` and `ModelingPlanTests`. On a shaft rotated onto the X axis, discovery should retain the original hardware identities. A quarter turn positions the nut 0.75 mm from the shaft origin. Travel outside the modeled range must roll back the entire plan.

The [MCP harness](../../docs/mcp.md#verify-a-build) covers hardware construction, invalid clearances and stale versions, mismatched and duplicate pairs, angle limits, drive edits, save/reopen, both removal modes and Undo. Include the optional Meridian run to check travel and followers.

On a copy of [Gemini Twin Screws](../../Examples/README.md#24-gemini-twin-screws), turn both drives to +540° in one plan. Verify that the actual lower nut faces move from 16 mm to 28 mm on the left and 4 mm on the right. Undo restores both positions. Redo, save and reopen the copy to verify the two drive definitions.

## Local MCP joint definitions

Run `AssemblyMotionTests` and `ModelingPlanTests`. Create a slider with a fixed follower, extend its travel and move it 15 mm in one plan. The follower's bottom reaches Z = 19 mm. Both anchors on each joint retain their clocking edges. One Undo removes the new chain.

The [MCP harness](../../docs/mcp.md#verify-a-build) checks versioned face selectors, replacement anchors, invalid limits, cycle rejection, a hinge converted to a slider, save/reopen, both removal modes and Undo after detachment.

Run the [Lyra exercise](../../docs/mcp.md#define-and-edit-assembly-joints) on a copy. Verify that the elbow moves to −35°, the slider reaches its new 18 mm maximum and the pad descends 14 mm. Undo restores the original joint definitions.

## Local MCP assembly positions

Run `AssemblyMotionTests` and `ModelingPlanTests`. A slider lifts the hinge on its runner by 12 mm before the arm swings 90°. The proposed arm starts at Z = 16 mm. Both moves apply in one revision, leave the feature list intact and undo together. An out-of-range second move must leave the slider at its original position.

Run the [local MCP harness](../../docs/mcp.md#verify-a-build) with `MACCAD_CHECK_MERIDIAN=1`. On a copy of Meridian, compare the nut position after a 0.25 radian change with the signed lead calculation. Check stale revisions, travel limits, cancellation, preview isolation, affected bodies, Apply, Undo, Redo and reopening the saved copy.

## Local MCP solid operations

The hosted modeling-plan test patterns two copies of a cylindrical tool, cuts three holes through a 24 × 12 × 8 mm plate and splits the plate at X = 8 mm. The negative half retains the plate ID. A subsequent step names the positive half using the split result. The test verifies both volumes, no changes during preview, one Undo and restoration of both identities on Redo.

The local MCP harness checks each Boolean operation with retained tools, a circular pattern on a face, a joined rectangular pattern with a spacing formula, and each single-side split on a face or sketch plane. It verifies cancellation, stale-version rejection, invalid supports and tool lists, and a saved joined pattern after reopening.

## Local MCP end face repair

The stdio harness suppresses a Hole's original stop to block the feature. A replacement on the entry plane fails without an applicable proof. Choosing the higher stop shortens the bore to 12 mm while preserving the entry, all dimension fields and the offset. Undo restores the blocked feature. Redo and reopen restore the valid replacement. For a To Face extrusion, changing the reference cap increases the previewed post height from 15 to 19 mm. Reselecting the face invalidates the proof and Cancel preserves the original manifest.

On a copy of [Lumen](../../Examples/README.md#31-lumen-depth-fixture), all eight exact 10 mm floor rims moved from Z = 6 mm to Z = 16 mm. The parameter expressions and saved Hole settings stayed equal, and Undo restored the original reference.

## Hole entry face repair

The hosted repair test previews a blocked patterned hole on a different body, checks that the saved part remains blocked during preview, then returns to the editor to complete the change. The stdio harness reverses a blind counterbore, rejects the retired preview after changing the choice and verifies Apply, Undo, Redo and reopen.

On a copy of [Counterbored Mounting Plate](../../Examples/README.md#reverse-the-counterbores-on-example-02), choosing the starting cap moved all four 10 mm entrance rims from Z = 10 to Z = 0. Exact diameters on the opposite side were 5.2 mm. The saved pattern and parameter expressions stayed equal, and Undo restored all eight original rims.

## Linked face boundary repair

The hosted face-boundary test switches a 60 × 40 mm plate with a 10 mm bore to the opposite cap while keeping a second boundary intact. An incompatible face cannot be applied. Replacement, detachment and Undo preserve the selected curves and unrelated links. Native reopen and extrusion retain both profiles and the bore.

The stdio harness creates the receiving sketch directly from the source cap, reverses the list of projected IDs in a replacement request, then compares the saved parameters, link references and downstream volume. It rejects incomplete selections, repeated geometry and unknown IDs. Detach, Undo and reopen restore the repaired references.

On [Eclipse](../../Examples/README.md#30-eclipse-aperture-stack), changing the master radius from 14 to 20 mm removes π × (20² − 14²) × thickness in cubic millimeters from each linked plate. Releasing the upper outline leaves its volume unchanged. Undoing that detachment restores the expected volume change on all three plates.

## Local MCP saved sketch edits

On December 12, 2026, the hosted native review reopened a saved 46 × 26 × 6 mm bearing plate. A formula-only change replaced the left bore radius of 3 mm with 7.5 mm. Current and Proposed measured 6,622.354 and 5,731.712 mm³ respectively. The edit kept the sketch, curve, constraint, extrusion, and body IDs. Apply advanced the document by one revision. One Undo restored the small bore and Redo restored the enlarged bore.

The live MCP harness reopened a spline plate and edited the same radius constraint, whose named parameter then replayed at 4 mm. Changing the opening to construction geometry restored the full 2,400 mm³ volume. A native entity deletion reported the arc and its dependent constraint in the cascade. Duplicate constraints, a change that broke the outside profile, and a direct edit to a projected edge anchor all failed before Apply. Cancel, Undo, Redo, and native save and reopen preserved the expected state. The sketch editor also cleared focus and hover from a removed driving dimension while keeping its curve selected, and one sketch Undo restored the dimension.

All 14 focused Xcode checks and the live MCP harness passed. The full two-worker Xcode suite passed 1,238 tests with three opt-in skips and zero failures in 148.85 seconds. Both test hosts exited, the existing release app stayed open, and managed scratch, `/private/tmp`, AppKit window state, and all 48 recovery files matched their baselines after cleanup.

## Native STEP cancellation acknowledgment

The development run measured 117 ms for Cancel Import and 101 ms for Cancel Export. The intervals start at the native pointer press and end at the first AppKit redraw of the changed progress overlay. The STEP reader and writer were held before the kernel call at both the press and redraw. The progress controls stayed above the visible feature trail during export. Clicking Fillet in the trail selected it while the writer remained held. After Cancel Export, the row showed **Canceling export…** and Fillet stayed selected. The committed plate and existing STEP destination stayed intact. The window closed normally.

A debugger stopped at AppKit's negative-size validation during a repeat run. The title bar's `NSWindowSharingSessionRecipientIndicator` requested a size of −1 through `_positionSharingIndicator` after a window-sharing notification from the UI test session. Both cancellation operations still completed.

On December 9, 2026, the Debug build at `4dd90dc` passed the hosted STEP cancellation check. Cancel Import reached the first AppKit redraw in **117.98 ms**, and Cancel Export in **94.89 ms**, both within the 250 ms limit. The reader and writer were still held at the relevant pointer press and redraw. The import row disappeared and the original plate stayed visible. The export row showed **Canceling export…**, Fillet stayed selected, and the existing STEP file retained its original bytes. Both hosted checks logged AppKit negative-size warnings and passed. The STEP test window closed, the MacCad test host exited, and `.build/test-scratch` was empty after the run.

Run the exchange driver from the repository root.

```sh
mkdir -p .build
exchange_root="$(mktemp -d "$PWD/.build/native-exchange.XXXXXX")"
TEST_RUNNER_MACCAD_NATIVE_EXCHANGE_ROOT="$exchange_root" Scripts/test-maccad.sh \
  -only-testing:MacCadTests/PhaseThreeTests/testNativeExchangeCancellationDriver
```

After `cancel-import-ready` appears, use a pointer click on **Cancel Import**. Verify that the progress row disappears and the original plate remains. After `cancel-import-observed` appears, create an empty `start-export` file in the output directory. After `cancel-export-ready` appears, click **Cancel Export** and verify that the row shows **Canceling export…**. After `cancel-export-observed` appears, create an empty `finish-check` file. The driver verifies that the held jobs publish no document edits and that the existing destination bytes stay intact. It writes the pointer-to-AppKit-redraw samples to `report.json`, closes its window, and exits.

## Local MCP target capture

- Run `check_target_capture` and `check_typed_revolve_and_hole` in the stdio harness. Preview a Through All Cut across visible and hidden plates, cancel, then cut only the lower plate. Add another plate above both. Recapture the saved cut and verify the exact original stock versions, unchanged preview manifest and one revision on Apply.
- Each earlier plate loses 16π mm³. The later stock stays at 1,280 mm³. Check unchanged scope rejection, Undo, Redo and reopen. A Join can keep the hidden plate as primary and must reject a primary outside the sweep.
- Exercise [Strata Drill Stack](../../Examples/README.md#32-strata-drill-stack) on a copy. After Apply and reopen each plate holds 41,472 − 1,728π mm³. The later carrier retains all 53,200 mm³.

## Local MCP native images and views

- Run `check_png_sources`, `check_studio` and `check_saved_view` in the stdio harness. Compare each by-ID PNG to the corresponding selection export, compare an isolated part to the sectioned Blueprint viewport, and check dimensions, revision and selection. Reject wrong source types, stale revisions and scaled sketch output before creating files.
- Verify overwrite protection, a Studio preset change, and save, update, rename, reopen, recall and delete of a camera with lighting.
- On [Eclipse](../../Examples/README.md#export-an-isolated-part-and-its-source-sketch), keep the blue base selected while exporting the upper plate and linked sketch. Inspect the 17 openings in each image.

## Local MCP three-vertex planes

- Run `check_vertex_plane` through stdio. Create an offset plane on three corners, extrude a pad and cut the supporting stock afterward. Verify historical discovery, rejection of a later body version, repeated points and conflicting support types. Cancel leaves the model unchanged.
- Apply the new side vertex, undo, redo and reopen. The same pad reaches 16.8 mm instead of 21 mm and retains 2π mm³.
- On [Altair](../../Examples/README.md#33-altair-tilt-table), move the side vertex from the low bar to the left brass post. Check the 34 mm upper bound and 18,562.124 mm³ volume again after reopening.

## Local MCP associative repeats

- Run `check_feature_repeat` through stdio. Reject an invalid source, inactive formula, overlapping copies and conflicting arrangement inputs. Verify a canceled six-hole preview preserves the model and reports five additional cuts totaling −120π mm³.
- Change source diameter and instance count. Replace the repeat with a negative-X line under the same ID, explicitly clearing the formula. Undo, redo, add linear Cut and Join repeats and reopen. Check stock identity and signed changes throughout.
- On [Helios](../../Examples/README.md#34-helios-impeller), increase the count from 12 to 18. Verify rotor volume increases by 5,998.2 mm³ and survives reopening.

## Local MCP construction sketches

- Run `check_midplane_reference_repair` and `check_angled_reference_repair` over stdio. Create both supports through typed sketch plans. Reject coincident or nonparallel faces, conflicting supports, mismatched edges and stale hinge producers. Verify both pages of directed hinges on a rectangular cap.
- Suppress the original supports and repair the resulting blocked sketches. Verify offsets, angle formula, rebuilt bounds, Undo, Redo and reopen.
- On [Solstice](../../Examples/README.md#35-solstice-louver-bank), verify the frame moves from Z = 14 to 20 mm when post height rises from 28 to 40 mm. At 65° all five blade tops reach Z = 39.2525 mm after reopening.

## Local MCP linked instances

- Run `check_linked_instances` through stdio. Verify named translation and centroid rotation, replacement around a custom pivot, source rebuild and stale-source rejection. Check that clearing existing formulas requires an explicit choice.
- Preview a separate history, cancel and compare the manifest. Apply, undo and redo. Edit source and copied heights independently and verify retained identities, dimensions and parts grouping after reopening.
- On [Pulsar](../../Examples/README.md#turn-one-sleeve-into-a-locating-pin), keep the original bore and raise the copied extrusion to 31 mm. Verify the 12 mm closed tip, five remaining sleeves and unchanged bounds and volumes of the other 25 bodies after reopening.

## Local MCP historical insertion

- Run `check_historical_insertion` through stdio. Read the original end cap before a link, insert a face sketch and pocket at that point, and verify the native replay redirects both the link and the later local cut. The linked copy loses 18π mm³ and the source loses 22π mm³ in total.
- Reject a future target, unsupported step and disconnected history. Check Cancel, one revision on Apply, Undo, Redo and reopen.
- On [Pulsar](../../Examples/README.md#machine-all-six-sleeves-at-once), each of six sleeves loses 63π mm³. Verify the other 20 volumes and the reopened model.

## Local MCP fitted parts

- Run `check_fitted_parts` through stdio. Change one fit from an open enclosure to a bracket and then a sleeve while retaining both IDs. For 20 × 10 × 5 mm stock, 2 mm clearance and 2 mm thickness, verify volumes of 2,520, 1,400 and 1,512 mm³, zero overlap and exact clearance.
- Check cancellation and stale versions. Move the stock 30 mm, freeze the sleeve, then move the source another 40 mm. Change the depth to 8 mm. Verify independent position and linked height through Undo, Redo and reopen.
- On [Kepler](../../Examples/README.md#36-kepler-fit-kit), measure all three clearances before and after the parameter change. Verify 3 mm gaps and no overlap after reopening.

## Local MCP thread rims

- Run `check_thread` through stdio. Check opposite inward directions, M10 diameter matching, rejected sizes, insufficient runout, inactive formulas and a stale body. Cancel a left-hand preview and reuse the result of a rim query in a new custom right-hand thread step. Confirm exact material removal and shop drawing export.
- On [Metric Thread Pair](../../Examples/README.md#reverse-the-metric-thread-pair), discover both rims of the 10 mm shaft and the 8.5 mm bore at their historical versions. Replace both operations in one plan. Verify left-hand cuts, retained shared length expression, original support and body IDs and one solid each after reopening.

## Local MCP catalog hardware

- Run `check_hardware` through stdio. Inspect metric, UNC and UNF entries before opening a document. Verify pitch and pilot differences on the same nominal quarter-inch shaft. Reuse the catalog result in a plan with a named half-inch length.
- Replace the 1/4-20 blank with an M3. Verify the head datum, length and analytic volume including the blind hex socket. Check invalid length, Cancel, Apply, Undo, Redo and reopen.
- On [Vela](../../Examples/README.md#37-vela-hardware-rail), measure the 12 clearances at 16 and 24 mm and after reopening. Check zero overlap and unchanged head tops against catalog dimensions.

## Local MCP body placement

- Run `check_body_placement` and `check_linked_instances` through stdio. Rotate a block around a custom point, translate it, and reuse the moved version in a centroid scale. Verify the pivot, analytic bounds and volume. Reject a stale source, incompatible replacement, invalid factor and conflicting pivot inputs.
- Check a canceled upstream move, replace a formula with an explicit scale and verify Undo, Redo and reopen. On [Vela](../../Examples/README.md#check-an-oversized-blank-and-move-it-clear), the measured radial gap halves to 0.25 mm. Verify the lifted blank's X bounds are 33.2 and 60.5 mm after reopening.

## Local MCP Mirror Body

- Run `check_body_mirror` through stdio. Reject a stale input, ambiguous support, disconnected halves and a join that adds no material. Cancel a cap-based join without changing the source.
- Join across YZ and create a second body across an offset XY datum. Move the copy by alias and replace the earlier mirror. Verify the copy ID, downstream bounds, Undo, Redo and reopen.
- Open [Aquila](../../Examples/README.md#38-aquila-bridge-clamp) on a copy. Verify the gap changes from 8 to 26 mm and the four sliding collars follow after saving and reopening.

## Local MCP Draft Faces

- Run `check_draft_faces` through stdio. Reject ambiguous, missing, duplicate and neutral wall selections, stale versions and a zero taper. Confirm one wall follows a named angle using the volume of the removed wedge.
- Replace the draft with a negative taper on all four walls. Compare expanded extents and verify Undo, Redo and reopen.
- On [example 04](../../Examples/README.md#taper-the-walls-on-example-04), discover four planar and four cylindrical walls before Shell. Insert an 8° draft and measure both the floor and a sloping wall before and after reopening.

## Local MCP Sweep

- Run `check_sweep` through stdio. Trace a line–arc–line route from a named station. Compare volumes with annular area times remaining length. Verify a station and wall edit together.
- Reject an invalid station, ambiguous route, disconnected segments and a collapsed bore. Replace the tube with a single solid segment. Verify body identity, Undo and reopen.
- In [Orion](../../Examples/README.md#39-orion-heat-exchanger), verify all 16 segments, three levels and 0.1 mm clearance to the first fin at both wall thicknesses. Compare section views and reopen the 2 mm variant.

## Local MCP Thin Wall

- Run `check_thin_extrude` through stdio. Reject zero width, contour selection and inactive formulas. Cancel a rectangular slot pattern and verify the stock is unchanged.
- Change width and row count together. Compare through-cut volume, Undo and Redo. Extrude a symmetric annulus directly, verify its radii and volume and reopen both solids.
- In [Lyra](../../Examples/README.md#40-lyra-radial-grille), compare the two vent areas with the volume removed from the 3.5 mm face. Include all eight counterbores in the calculation.

## Studio HD framing

- Run `StudioWorkspaceTests` at both projections. Confirm opposing limits project to ±0.88 for displaced and sectioned geometry. Verify saved poses, depth clipping and empty sections.
- Run `check_studio` through stdio. Reject contradictory settings before entering Studio. Show the fitted HD preview and export a 1920 × 1080 PNG without changing the model revision.
- On a disposable [Orion](../../Examples/README.md#frame-orion-in-photo-studio), save an isometric 88% composition, reopen and recall it. Compare PNGs, then inspect a 91% perspective and a top section at Z = 36 mm.

## Local MCP body alignment

- Run `check_body_alignment` through stdio. Drive a planar alignment with named gap and twist. Reject stale and same-body selectors. Cancel a complete replacement and inspect the original placement.
- Use the circular edge normals to orient a pin above its seat. Verify exact extents, Undo, Redo and reopen.
- In [Rigel](../../Examples/README.md#41-rigel-index-fixture), rotate the cap 60° and lift it 9 mm. Measure the gap and confirm the bushing remains at the same height after reopening.

## Local MCP dependency tracing

- Run `check_dependencies` through stdio. Inspect staged geometry, cancel the plan and verify unchanged history. Compare a new preview with the applied model. Trace by name, ID and curve. Check shortest paths, pagination, invalid roots, Undo and reopened results.
- Trace `mounting_pcd` on [example 16](../../Examples/README.md#trace-the-bolt-circle-on-example-16). Confirm the four outputs and trace the drawing back to the same parameter ID. Compare the entire model before and after inspection.

## Local MCP feature comparison

- Run `check_solid_operations` through stdio. Confirm the first extrusion has only an after image. Compare a staged union and verify the tool is consumed while the stock changes. Cancel without committing.
- Verify a saved pattern has two distinct PNGs, matching text and structured output, and the same measured volume with images disabled. Reject image requests inside plans.
- Compare the two [Lyra cuts](../../Examples/README.md#compare-the-radial-cut). Verify the before PNGs match exactly, the after images differ and the volume deltas agree with slot width × count × length × depth.

## Local MCP parameter edits

- Run `check_parameter_edits` through stdio. Drive a solid from an inch length and a locked dependent formula. Rename the source, validate degree conversion, reject cycles, collisions and edits to locked values, then cancel a valid change.
- Combine unlock, deletion, rename and formula edits. Verify one Undo, Redo and preserved IDs after reopening. Simulate reuse of a retired name on a disposable copy and repair its link explicitly by ID.
- On the [spindle cartridge](../../Examples/README.md#trace-the-bolt-circle-on-example-16), rename and edit the mounting pitch diameter. Verify the lock, parameter identity, four traced outputs and independent 15 mm thread length after reopening.

## Local MCP Move Bodies

- Run `check_move_bodies` through stdio. Move two blocks about a shared offset pivot and leave the third in place. Check bounds and receipt order. Cancel and verify the model is unchanged. Reject duplicate, stale and invalid moves.
- Compare one placement in a staged plan. Apply, Undo, Redo and reopen. In `check_fitted_parts`, verify that both ends of a following fit are restricted.
- In [Rigel](../../Examples/README.md#move-the-sleeve-and-cap-together), rotate the bushing and cap 60° and lift both 30 mm. Verify 11.003 mm flange clearance, contact with the cap and no interference.

## Local MCP sketch patterns

- Run `check_sketch_patterns` through stdio. Mix rectangular and circular patterns in one sketch, extrude and verify volume. Change a named count, resize a grid, compare stable copy identities and cancel. Reject a mismatched ID, nonintegral counts, extra fields, zero pitch and generated sources.
- Detach the orbit, change its former count and remove the grid. Verify volumes after Undo, Redo and reopening.
- On a copy of [Carina](../../Examples/README.md#42-carina-index-dial), verify the 748.8 mm³ reduction in brass and the centered 20 mm grid span after reopening.

## Local MCP sketch mirrors

- Run `check_sketch_mirror` through stdio. Reflect a parameterized bore, change its radius, switch axes and verify rim centers and stable entity IDs. Reject invalid axes and an independent copy of linked geometry.
- Preview removal and cancel. Detach the mirror, then make an independent copy with a named dimension. Check different radii by volume, Undo, Redo and reopen.
- On a copy of [Gemini](../../Examples/README.md#43-gemini-port-bridge) compare linked and detached bores with a 20 mm radius setting. Confirm all 16 bolt holes retain their original diameter.

## Local MCP outline offsets

- Run `check_sketch_outline` through stdio. Use linked circle radii and named wall thickness, preview switching from inward to outward, verify the curve IDs and cancel. Reject a collapsed outline, negative distance and missing name.
- Detach the wall, change the parent radius and measure the volume. Undo, remove the offset and inspect the deletion. Build an independent copy with a named distance and check volume after Undo, Redo and reopening.
- In [Gemini](../../Examples/README.md#widen-the-perimeter-rim), widen the 16-edge rim to 3.5 mm. Expect 6.5 mm clearance to each brass shoulder and a volume of about 1,700.38 mm³ after reopening.

## Local MCP sketch transforms

- Run `check_sketch_transforms` through stdio. Translate, rotate and scale a driven circle with a 1 mm linked offset. Verify cancellation, stable IDs and exact bounds through Undo, Redo and reopening. Change both named dimensions and confirm the 1 mm offset remains intact.
- Reject a zero translation, whole turn, negative scale, duplicate sources and moving the linked outline alone.
- On [Carina](../../Examples/README.md#angle-the-index-windows) verify 48 angled slots, then reopen with 60 divisions and confirm an index disc volume of 15,745.28 mm³.

## Local MCP face sections

- Run `check_face_section` through stdio on a translated component rotated 30°. Select the end cap, cut at 2 mm and compare the world normal and midpoint. Flip the cut with a persistent face from assembled topology. Check that an ambiguous section, stale face or conflicting camera request preserves the earlier plane.
- Export the viewport, switch to a world axis and close Section. Verify model state and history are unchanged.
- Use [Altair](../../Examples/README.md#inspect-the-tilted-plate-at-mid-thickness) to compare straight-on and split viewport PNGs at mid-thickness.

## Local MCP section areas

- Run `check_section_areas` through stdio. Measure a plate and pin in a private plan. Check a world-axis cut, the pin’s end face and a subset of bodies. Confirm explicit planes leave the current viewport cut alone. Reject stale revision, missing plane, duplicate and unavailable bodies. Verify one Undo clears the model.
- On [Altair](../../Examples/README.md#inspect-the-tilted-plate-at-mid-thickness), verify the plate’s area is 4,768 − 336π mm² at depths of 1, 2.5 and 4 mm.

## Section perimeter

- Check the analytic sphere near its poles, tilted box at a narrow edge, and lengthwise tube sections as the bore starts to split the cut into two pieces. Verify a plate with a bore and an annular section against the sum of their outer and inner boundaries.
- In [example 03](../../Examples/README.md#measure-the-countersinks-on-example-03) compare horizontal sections at 7 and 13 mm. Expect 106π and 118π mm. On Altair, the oblique plate gives 260 + 16√2 + 168π mm.
- In `check_section_areas`, compare the plate and pin total with the pin by itself and verify no material gives zero perimeter.
- In the 1,050 × 720 native window with **Body areas** expanded, the 13 mm cut displayed 2,792.875869 mm² and 370.707933 mm. Entering 7 mm updated both the summary and body row to 2,887.123649 mm² and 333.008821 mm. The accessibility tree exposed separate area and perimeter labels.

## Local MCP sketch corners

- Run `check_sketch_corners` through stdio. Review a lost driving constraint, cancel, preview an equal setback and reject invalid dimensions, missing parameters and disconnected lines.
- Combine named fillet and chamfer edits. Verify removed spans, changed outer-boundary identity, Undo, Redo, new dimensions, volume and reopening with stable arc, bevel and body IDs.
- In [First Plate](../../Examples/README.md#finish-opposite-corners-on-example-01) confirm a 12 mm fillet and 15 × 8 mm chamfer rebuild the plate to 18,472.779 mm³.

## Local MCP sketch spans

- Run `check_sketch_spans` over stdio. Inspect the two changes and released dimension, cancel, reject invalid edits, then apply both edits with an extrusion. Verify Undo, Redo and the reopened 19,200 mm³ plate.
- Repair [Vesper Inlay Gauge](../../Examples/README.md#44-vesper-inlay-gauge) on a copy. Check the 3 mm insert measures 11,438.443 mm³ and clears all three posts by 1 mm before and after reopening.

## Local MCP closing edge

- Run `check_closing_edge` over stdio. Reject an extra profile line and an already closed chain. Check the proposed endpoints and cancellation. Apply with an extrusion, then verify Undo, Redo and both coincident constraints after reopening.
- On a copy of [Argo Transfer Link](../../Examples/README.md#45-argo-transfer-link), close the 64 mm gap between the arc ends. Check a 6 mm extrusion measures 11,930.336 mm³ after reopening.

## Local MCP add geometry

- Run `check_add_geometry` over stdio. Reject duplicate aliases, an invalid radius, an unresolved alias and a missing parameter. Cancel a preview before adding a bore constrained to the original circle. Check body identity, Undo, Redo and reopened geometry after moving the ring 60 mm and enlarging the bore.
- On a copy of [Argo Transfer Link](../../Examples/README.md#bore-both-ends-of-the-link), add two aligned 10 mm bores and enlarge both with one driving radius. Verify a final volume of 10,573.168 mm³ after reopening.

## Section centroid

- Check the first moment of the remaining area on a plate with an off-center bore. Verify near-tangent caps of tilted boxes and spheres and the midpoint of a rotated tube cut into separate strips at a remote placement.
- In `check_section_areas`, compare the two individual centroids to the combined result weighted by area, isolate the pin with a face-aligned cut and check a miss returns a null centroid.
- Move the 8 mm radius opening across [First Plate](../../Examples/README.md#find-the-section-centroid-on-example-01). Check X changes from 31.372 to 28.628 mm, Y stays at 20.731 mm and Z stays at 4 mm after reopening.
- In the 1,050 × 720 window, the expanded readout showed X 31.371539 mm and Y 20.731487 mm. Moving the XY plane from 4 mm to 6 mm changed only World Z.

## Local MCP Project Edge

- Run `check_project_edge` over stdio. Reject a duplicate source, an incorrect version and a later body. Cancel a construction preview, add a linked profile edge and switch its source. Check the ID, volume, Undo, Redo and reopen. Resize the source from R6 to R7, detach it and confirm changing the source to R5 leaves the opening at R7.
- On a copy of [Argo Transfer Link](../../Examples/README.md#move-one-opening-between-bearing-seats) switch the 10 mm opening from Seat 1 to Seat 2. Confirm the same linked circle at (32, 0) mm and the same 11,459.097 mm³ volume on reopening.

## Local MCP sketch inspection

- Run `check_solved_sketch` over stdio. Verify a solved radius formula and local and world positions on a placed component. Reject missing entities, invalid pages and unexpected freedom counts. Cancel a staged free point, check the live manifest and compare reopened geometry.
- On [Carina](../../Examples/README.md#inspect-the-solved-dial) page through 192 then 240 lines, verify just four source lines and inspect all 36 circle centers at both pitches. Check the updated world coordinates after reopening.

### Section centroid marker

- In **Area centroid** check **Mark in view and PNG**. Verify alignment on the isometric cut and after **Flip Section** and **Look at Section**. Inspect the two [First Plate images](../../Examples/README.md#find-the-section-centroid-on-example-01).
- Check a marker crossing the Blueprint divider leaves the shaded pixels unchanged. Compare viewport PNGs with no marker, all cuts and one pin. Clearing focus restores the combined cut image. Closing Section clears the option.

## Local MCP precision profiles

- Run `check_precision_profiles` over stdio. Reject invalid sizes, aliases, incompatible fields and missing parameters. Extrude a fully constrained rounded plate with an angled slot, add a hexagon to the same sketch and verify analytic volume, identity, Undo, Redo and driving dimensions on reopen.
- In [Corvus](../../Examples/README.md#46-corvus-radial-fixture) verify the fully constrained 48-entity track sketch and six clearances at the inner and outer positions. Screen the 29 bodies at station radii of 34, 45 and 56 mm with slot widths of 9, 10 and 11 mm respectively. Each position has 63 pairs with overlapping bounding boxes and no positive interference.

## Local MCP rectangle resize

- Run `check_resize_rectangle`. Verify a canceled preview and a selected-edge resize preserve identities. Check the anchored bounds and volume, Undo and Redo, then reject a resize after binding the width to a named parameter.
- On [Face-Offset Fixture](../../Examples/README.md#enlarge-the-pocket-on-example-13) verify the 21 × 26 mm pocket removes another 1,096 mm³. The base reopens at 20,048.299 mm³. The upper plate is unchanged.

## Parametric sheet metal

- Run `SheetMetalTests` and `check_sheet_metal`. Remove a bend after switching to inches. The surviving straight run retains its metric formula and the surviving angle keeps its sign. Check the blank after changing the drivers and after Undo. Reject a length in an angle field.
- On a copy of [Phoenix](../../Examples/README.md#47-phoenix-folded-heat-sink) change `fin_wall` from 22 to 34 mm. Verify the 104 × 72 mm footprint, 39 mm folded height, 392.255 mm developed length and eight centerlines in each bend direction. Save, reopen and compare the two edited DXFs byte for byte.
- Open **Bend Table…** for the same sheet. Compare the 16 signed CSV directions and centers to the DXF layers and line positions in both variants. The first stays at 9.508 mm while the last moves from 286.747 to 382.747 mm. A stale revision or an existing destination without explicit replacement must leave the file untouched.
- Verify a folded return with holes on the vertical and return runs. Check both circular rims on each selected wall, the solid material beneath the return, and the hole locations in flat geometry and DXF. Removing a preceding unpunched run renumbers subsequent punches. Removing a punched run is blocked.
- On a copy of [Cygnus](../../Examples/README.md#48-cygnus-vent-bridge), set `vent_diameter` to 11 mm. The folded cover volume changes from 29,067.841 to 25,934.102 mm³. Check the radius and center of every one of the 39 CUT circles, then compare the folded, unfolded and reopened DXFs.
- Run `check_sheet_metal` with the targeted sheet editor. Verify failed edits retain the original sheet, validate staged edits to individual bends, runs and punches, check Undo and Redo and confirm the saved bindings after changing parameters and unfolding in one plan. On Cygnus verify the center-only 12 mm vent, cancel a flat preview, and confirm the 13 mm center after a 9 mm parameter edit and reopen.
- In Cygnus Blank Layout, inspect the top center vent (punch 22) at X 72.922123 and Y 56 mm, bend 1 at X 18.230531 mm, and punch 4 at X 137.844246 and Y 102 mm. Verify the folded state remains unchanged. Compare all 39 SVG circles and four bend lines to DXF after reflecting SVG Y. Folded, flat and reopened copies should export identical SVG.

## Rectangular guide rails

- Run the rectangular guide rail cases in `PhaseThreeTests` and `check_guided_loft_and_shell`. Compare the nonuniform cubic solid volume, reverse the sections, hollow and reopen. Keep the outer face references. Reject rails that miss an edge or switch sides.
- On a copy of [Antares](../../Examples/README.md#49-antares-air-manifold), set `rail_bow` from 40 to 16 mm. Verify alternating X offsets change from ±30 to ±12 mm at Z = 42 mm. The combined section stays 375 mm² and each duct stays 6,300 mm³. Reopen the edited copy. Export the original to STEP and reimport into a blank document. Check all 23 volumes and repeat the midplane area measurement.

## Polygon guide rails

- Check the tapered hexagonal solid volume with nonuniform guide heights. Verify outer face identity and section centroid after hollowing, reversing and reopening. Exercise a reversed spline on octagon side midpoints and reject a crossed rail. Run the guided polygon plan in `check_guided_loft_and_shell`.
- In [Capella](../../Examples/README.md#50-capella-acoustic-crown), decrease `bell_flare` from 30 to 2 mm and reopen. Check the twelve horn centers at Z = 36 mm move from a radius of 64.5 to 43.5 mm. Each horn retains 4,740.289 mm³. Export and reimport the original STEP model and check all 39 solid volumes.

## Rounded guide rails

- Run the rounded guide tests in `PhaseThreeTests` and `check_guided_loft_and_shell`. Verify matching corner angles, reject an endpoint on the unused part of a corner circle and measure sixteen quarter circles on the reversed hollow taper after reopening.
- In [Mira](../../Examples/README.md#51-mira-busbar-bridge), change `arch_height` from 36 to 18 mm. Verify the five center heights in a YZ cut at X = 60 mm change from 36, 48, 60, 48, 36 to 18, 30, 42, 30, 18 mm. Reopen the edit. Reimport the original STEP export and check all 47 body volumes and the midspan centers.

## Copy appearance

- On a copy of [Mira](../../Examples/README.md#51-mira-busbar-bridge) split Strap 3 at X = 60 mm. Mirror and pattern the positive half. Verify all new records begin with Copper. Set that half to Brass and reopen. The negative half, mirror and pattern copies stay Copper. Restore a suppressed pattern row with its own saved finish.

## Second moments of area

- Run the section cases in `PhaseOneTests` and the MCP section checks. Verify an eccentric bore, oblique rectangle, rotated tube, circular cap and combined plate and pin. Confirm the tensor determinant and principal values and empty-cut handling.
- Compare both [Antares layouts](../../Examples/README.md#compare-the-two-layouts-at-mid-height) on a copy at Z = 42 mm. Check the entire cut and one airway, then reopen the compact model. Confirm display values scale by 25.4⁴ between mm and inches while the MCP numbers stay in mm⁴.

## Sheet slots

- Run `SheetMetalTests` and `check_sheet_metal`. Reject intersecting spans, end overruns and a center distance on a round punch. Verify a slot along a return and another across a side, DXF endpoints, upright and flat volumes, named length edits, undo, reopen and removal of a span formula on conversion to round.
- Open [Lynx](../../Examples/README.md#52-lynx-instrument-tray) on a copy. In Blank Layout inspect punches 7 and 25. Change `floor_span` from 40 to 66 mm. Verify ten 8 × 74 mm openings, eighteen 5 × 26 mm openings and six Ø7 mm holes. Folded volume decreases by 4,160 mm³. Compare DXF and SVG outlines before and after unfolding, then reopen and compare again.

## Local MCP sketch copy

- Run `check_sketch_copy` and the hosted paste tests. Copy a constrained circle across planes, then duplicate it within a profile. Reject stale IDs, repeated selections and coincident placement. Verify the live body stays unchanged until Apply, then check Undo, Redo, coordinate and radius formulas and saved geometry.
- On [First Plate](../../Examples/README.md#copy-a-parameter-driven-bore-on-example-01), duplicate the first hole and then the pair. Change thickness to 12 mm. All four radii should be 6 mm after reopening.

## Guided mixed transitions

- Verify the volume of a curved rectangular-to-round duct with unevenly spaced controls, the area and centroid at the middle station, the eight inner and outer quarter arcs and stable face references after reversal. Accept a matching off-center guide and reject the opposite quarter. Exercise a model plan in `check_guided_loft_and_shell`.
- On a copy of [Fornax](../../Examples/README.md#53-fornax-intake-bank), set `outlet_shift` to −18 mm. Check all four runner volumes stay at 16,701.645 mm³, lip centers move by −54 mm and the mid-height cut centers move by −27 mm. Verify no overlap with any of the six socket heads and washers in either position or on reopening. Reimport the original STEP export and check the 35 solid volumes.

## Group clearances

- On [Deneb](../../Examples/README.md#55-deneb-twin-pipe-saddle), require 0.5 mm from Saddle to the four studs in both shoulder configurations. All four pass despite coordinate roundoff. Raise the threshold to 0.500000001 mm and verify four failures. Confirm the same inclusive comparison on a planned shoulder change.

- Run `check_group_clearances` in the MCP harness. Check a 96 mm³ overlap, face contact and a 2 mm gap. Verify pair counts, the inclusive minimum on a positive gap, duplicate rejection, stale revisions, abort on a shortfall and one Undo for a passing edit.
- In [Check Groups](../../docs/inspection-and-exchange.md#compare-groups-of-bodies), assign four runners to A and six washers and six sockets to B by filtering. At 3 mm verify 46 of 48 clear, then toggle Issues only and select Runner 1 and Socket 4. Interference shows 2.46976 mm. Reopen the panel and verify the filtered results remain.
- On [Fornax](../../Examples/README.md#check-all-four-runners) compare all 48 distances against individual Interference measurements in both positions. Require 3 mm after the parameter edit. Verify failure at 36 mm with no live change and success at −18 mm, including after save and reopen.

## Rounded sheet windows

- Run `SheetMetalTests`, `SketchDXFTests` and `check_sheet_windows` in the MCP harness. Verify inner and outer corner locations, measured volume after unfolding, rounded-corner clearance and shape-specific bindings. Check 64 windows with 16 bends export all 532 DXF curves without relaxing the 180-curve sketch limit.
- On [Rigel](../../Examples/README.md#54-rigel-inverter-shield), lengthen `aperture` from 52 to 78 mm. The folded shield loses 6,552 mm³ and retains the same bounding box. Check all 31 window sizes and centers in SVG and count 124 arcs and eight full circles in DXF. Unfold the cover and reopen the saved copy. The enlarged blank should still export byte-for-byte identical files.

## Individual bend radii

- Run `SheetMetalTests` and `check_bend_radii`. Check formula restoration across units and row deletion, inherited and explicit radii, radius-only and angle-only edits, invalid overrides, flat stations, folded volume, Undo and reopen.
- Change [Deneb](../../Examples/README.md#55-deneb-twin-pipe-saddle) from R20 to R6 and compare all four radii in the CSV with the sheet table. Verify every bend center against DXF, the final hole moving from X 194.535 to 206.552 mm on the blank, and folded gaps of 2 mm to both pipes and 0.5 mm to all four studs. Reopen the edited model and compare the exports.

## Principal section axes

- Check world directions on rotated and oblique rectangular sections. In `check_section_areas`, verify both eigenvectors against the combined off-axis tensor, suppress directions on a round pin and compare PNGs with focus on individual bodies. Check split clipping and both line styles in `ViewportPNGTests`.
- On [Antares](../../Examples/README.md#watch-the-principal-axes-turn), export the Z = 42 mm cut at both bow lengths. Confirm that the minimum axis changes from X to Y and the maximum from Y to X.

## Multiple shell openings

- In the hosted shell tests, remove both caps of a hexagonal extrusion, change the wall, reopen, restore the floor and Undo. In the MCP harness preview a three-face U-channel of 560 mm³. Reject duplicate faces, stale ownership, removal of all faces and extra openings on Enclosure.
- On a copy of [Hydra](../../Examples/README.md#56-hydra-flow-straightener), update `foil` from 0.55 to 1.35 mm. Compare each of the 61 shell volumes with the difference of two hexagonal prism volumes, verify their individual sections at 9 mm and check body IDs after save and reopen.

## Outward shell

- In the hosted test, open a 20 × 14 × 8 mm block with 5 mm walls. The cup occupies 7,120 mm³. Edit to 2 mm and reopen. Its inner floor remains at Z = 0. Remove the base to get a 1,216 mm³ sleeve and undo.
- In [Borealis](../../Examples/README.md#57-borealis-gauge-carousel), change `jacket` from 0.8 to 3 mm. Verify all ten sleeves against the volume of the difference of two hexagonal prisms. Each fitted pair keeps 0.25 mm clearance with no overlap. All 116 body IDs survive the change and reopening.

## Sheet punch grids

- On a copy of [Pavo](../../Examples/README.md#58-pavo-patch-bay), change `vent_pitch` from 7 to 20 mm. The slot centers move from 12.5 and 19.5 mm to 6 and 26 mm along each side run. Check all 60 IDs, 24 socket locations and 133 body IDs after reopening. The flat DXF contains 28 circles and 64 semicircles. The flat SVG contains 28 circles and 32 slotted cutouts plus the outside rectangle.
- In the native editor choose **Single** on the second punch, a 2 × 8 array. Check 45 remaining openings, disabled pitch fields and a preview volume of 49,056.514 mm³. Cancel to restore the 47,839.522 mm³ panel.

## Guided round and rounded transitions

- Check the rounded-to-round regression in both section orders, including hollow replay, surviving face references, 16 rim arcs and the mid-height area and centroid. The MCP plan accepts a reversed spline and rejects a rail going to the opposite rim.
- On a disposable [Draco](../../Examples/README.md#59-draco-bellmouth-array) copy, set `rail_bow` from 24 mm to −14 mm. The minimum clearance across all 45 pairs of ducts changes from 14.138 to 9.713 mm. Measured at Z = 42 mm, the combined section is 1,376.814 mm² in both positions and after reopening. STEP exchange of the inward position retains all 96 solids and the same section area.

## Two reflection bounces

- With two parallel polished plates, change a third solid from red to green. The center pixel responds only at depth 2. Clipping the colored solid restores the single-bounce pixel.
- Open a copy of [Iris](../../Examples/README.md#60-iris-reflection-bench) and recall each of the three cameras. Verify the two front poses differ only in reflection depth. Export HD PNGs. Confirm four reflected rings at depth 2 and none at depth 1. Recalling and capturing leave the model revision unchanged.

## Minimum gap during assembly travel

- Use [Ara](../../Examples/README.md#61-ara-clearance-tower) to check the saved 6 mm position through 106 mm. Quick misses the approach to the feeler. With a 1 mm minimum, Adaptive reports a shortfall near 40.084 mm and no overlap. Check the affected body IDs and compare the smallest sampled gap with the 0.4 mm measured at the 44 mm pose.
- Use a 0.3 mm threshold to verify the whole path. Confirm only applying a position changes the model. Save and reopen at 44 mm and check the reverse move with a 1 mm threshold. The initial sample must already fail.
- Repeat the 106 mm check with a 1 mm minimum against Plinth alone, then Brass feeler alone. Expect clear and below minimum respectively. Check that picking a different body removes stale results. An actual overlap with an unselected stop must still be reported.

## Staggered sheet punches

- Open a copy of [Lyra](../../Examples/README.md#62-lyra-amplifier). Check the 8 × 7 grid on run 3 before and after changing `stagger` from 9 to 0 mm. Only the 24 vents on even rows should move. Compare flat coordinates with the DXF and SVG exports, accounting for the SVG Y direction. Verify all 64 IDs and the folded cover volume survive save and reopen.

## Opposing guides for round lofts

- In [Carillon](../../Examples/README.md#63-carillon-flow-bench), change `throat_radius` from 7 to 22 mm. Measure at Z = 45 mm. Each tube should go from 24π to 84π mm² with the center staying 4.5 mm to the right of the inlet. Verify the tube IDs after save and reopen. Export STEP and check for interference with the posts in both poses.
- Reject crossed guides, endpoints on the same side, mismatched control heights and a wall that closes the bore only between the end sections. Verify either direction of the second spline and reversed section order.

## Opposing guides for rectangular lofts

- Check a variable width with an independent depth taper and a variable depth with an independent width taper. Reverse the sections and exchange spline order. Confirm the hollow area and centroid at mid-height.
- In [Auriga](../../Examples/README.md#64-auriga-air-crown), set `mid_width` from 12 to 48 mm. Verify all ten duct centroids stay 78 mm from the axis at Z = 42 mm, with wall area changing from 116 to 260 mm² per duct. Check both assemblies for interference and export STEP.

## Continuous clearance for straight slides

- On a copy of [Tucana](../../Examples/README.md#65-tucana-linear-stage), traverse 6 to 106 mm and back. The spindle fits through the shuttle with 0.1 mm clearance. Verify the whole stroke at 0.1 mm and reject 0.10001 mm. Confirm that the through holes survive the sweep, that the first warning is at the starting pose, and that only Apply changes the document.
- Check a sleeve moving across its own axis. Decline the straight extrusion shortcut. Keep the thin hidden stop and persistent contact tests to ensure an occupied or uncertain interval cannot be marked clear.

## Concentric rotation

- Verify either a centered stationary ring or a centered rotating ring preserves clearance to a rectangular arm. Reject the symmetry shortcut with the axis displaced by 0.001 mm. Keep the thin off-axis stop regression.
- On [Circinus](../../Examples/README.md#66-circinus-rotary-dial), check a full turn against Bezel at 0.19 and 0.21 mm. Save at 60°, reopen and verify reverse travel to zero. Check that the needle follows the rotor and the bezel remains stationary.

## Circular sheet punches

- On a disposable [Selene](../../Examples/README.md#67-selene-fan-guard) change `outer_radius` from 55 to 64 mm. Compare all 64 DXF and SVG centers with the flat punch table. Confirm the 24 outer holes move, all IDs survive reopening and the folded volume stays constant. Check for interference with the fan.
- In **Punches**, switch **Ring 24** to **Single** and back. Verify the count changes from 64 to 41 and returns to 64. Replace a ring with a grid over MCP and confirm that center formulas are removed.

## Sealed offset shells

- Open a disposable [Delphinus](../../Examples/README.md#68-delphinus-float-gauge) and inspect **Sealed float**. Check that the editor shows **Sealed cavity** and no opening picker. Change `skin` from 2 to 5 mm. At Y = 0, the float chamber alone should cut 592 then 1,360 mm² of material. Save and reopen the edit.
- On a fresh 20 × 14 × 8 mm block try a sealed 2 mm outward offset. Expect 24 × 18 × 12 mm overall and the original block as a cavity. An inward wall of 5 mm must fail without modifying the block.

## Signed punch arcs

- On a disposable [Lacerta](../../Examples/README.md#69-lacerta-monitor-console), change `dial_arc` from −270° to −180°. Confirm the three 19-hole scales change from 15° to 10° spacing. Compare all 64 punch IDs and DXF/SVG centers before and after reopening. Confirm material volume stays constant and the deck clears the encoders.

## Paired guides on rounded lofts

- On a disposable [Octans](../../Examples/README.md#70-octans-thermal-bridge), check the four ducts at Z = 57 mm. Widen `mid_width` from 18 to 46 mm. Each cut gains 112 mm² of material. Check the wall thickness, stable body IDs, interference, STEP export and reopening.

## Orbiting pin clearance

- On a disposable [Horologium](../../Examples/README.md#71-horologium-pin-indexer), check a full turn against **Stop pin**. Verify 0.24 mm clears every interval and 0.26 mm reports a shortfall without overlap. Measure 0.25 mm at 37.37°, apply, reopen and check the reverse sweep to zero.

## Ray-traced shadow controls

- On a supported Mac, open a disposable [Solstice](../../Examples/README.md#72-solstice-shadow-clock). Recall **Hard shadows** and **Soft shadows**. Verify 0% and 175% softness with identical framing. Compare both native HD exports. At zero, the quality control is disabled. Confirm that a preset restores Standard and 100%.

## Independent bend K-factors

- In a disposable [Electra](../../Examples/README.md#73-electra-relay-bracket), change `neutral` from 0.30 to 0.50. Check that only bends 2 and 3 use the parameter in the bend table and CSV. Check the blank and the final flange holes move by 0.4π mm while the folded dimensions stay fixed. Clear a K override and verify it follows the default after reopening.

## Paired guides on regular polygon lofts

- Open a copy of [Atria](../../Examples/README.md#74-atria-lantern). At Z = 54 mm, change `waist` from 5.5 to 15 mm. Check that all five sections stay centered on a 41 mm pitch radius, retain their IDs, and have no interference. Export STEP and reopen the document.

## Paired guides from rounded rectangles to circles

- Open a copy of [Cetus](../../Examples/README.md#75-cetus-twin-intake). Change `mid_width` from 32 to 64 mm. Both sections at Z = 48 mm gain 128 mm² of material. Confirm the two section centers remain 92 mm apart and the intakes clear one another. Export STEP and reopen.

## Paired guides from sharp rectangles to circles

- On a disposable [Hadar](../../Examples/README.md#76-hadar-air-scoop), increase `mid_width` from 44 to 100 mm. Both sections at Z = 54 mm should center on (18, 0) with unchanged body ID. Verify interference, STEP export and reopening.

## Rotating sheet punch patterns

- Open a copy of [Dorado](../../Examples/README.md#78-dorado-rotor-screen). Check the inner ring's positive sweep and outer ring's clockwise sweep. Increase `vent_span` from 12 to 30 mm. Confirm 41 unique punch IDs, 112 DXF arcs, 5 circles and 34 SVG rotations after reopening.

## Formula-driven sheet punch angles

- On a copy of [Alcor](../../Examples/README.md#79-alcor-vent-panel), set `vent_angle` to 60°. Check the alternating signed window angles and ten side slots at 30°. The part volume and all 39 punch IDs remain unchanged. Check DXF, SVG, interference and saved formulas after reopening.

## Offset race clearance

- On a copy of [Antlia](../../Examples/README.md#80-antlia-offset-race), check the full turn against Offset race at 0.24 mm and 0.26 mm. Verify the 0.25 mm minimum at 147.37°, reopen at that pose and check the return to zero.

## Material roughness in Studio reflections

- Open a copy of [Arcturus](../../Examples/README.md#81-arcturus-tone-bank) on a Mac with ray tracing. Recall both saved views, verify Mirror and Fine, then export HD images and compare the reflections on the two metals. Set reflections to zero and confirm the quality control is disabled. Verify a preset restores Mirror.

## Omitted sheet punch positions

- Edit a copy of [Cursa](../../Examples/README.md#82-cursa-control-grille). Restore slot 3 for 61 openings, then restore all ring positions for 64. Check that Add Punch becomes unavailable and the grid still omits its central 16 cells. Reopen and compare the folded volume, punch IDs and CSV with the DXF and SVG. Skipping 3, 6, 9 and 12 again returns the original 60 openings.

## Pin clearance against flat stops

- On a copy of [Sextans](../../Examples/README.md#83-sextans-limit-gauge), compare a full turn at 0.12 mm and 0.13 mm against Ground stop. Confirm the 0.125 mm gap at 123.37°. Reopen at that pose, return to zero and verify the same threshold results without interference.

## Radial clearance of drilled rings

- On [Sextans Drilled Bezel](../../Examples/README.md#84-sextans-drilled-bezel), check the full turn against Plinth at 0.24 and 0.26 mm. Verify the 0.25 mm gap at the pin, then switch to Ground stop and confirm 0.125 mm at 112.37°. Repeat the stop check back to zero after reopening.

## Ray-traced ambient occlusion

- On a copy of [Nashira](../../Examples/README.md#85-nashira-diffuser), recall both saved views and verify 1 and 45 mm. Compare the recesses on HD exports. At 0 mm verify screen-space shading returns. A section that removes a wall must remove its contribution.

## Continuous guide through intermediate circles

- On a copy of [Caelum](../../Examples/README.md#86-caelum-wind-crown), set waist to 16 mm and section at Z = 60 mm. Verify eight centers move from a radius of 80 to 72 mm, each section grows from 28π to 60π mm² and all tube IDs survive. Save, reopen, check interference and export STEP.

## Four-section rectangular guide

- On [Volans](../../Examples/README.md#87-volans-diverter), change neck from 12 to 36 mm. At Z = 54 mm confirm all five section centroids shift from X = 11 to −1 mm and each area increases from 128 to 224 mm². Reopen, compare duct IDs, check interference and export STEP.

## Rounded ducts between circular ports

- Set ribbon_width on [Reticulum](../../Examples/README.md#88-reticulum-ribbon-cooler) from 16 to 34 mm. At X = 60 mm verify all five ducts retain a midpoint height of 18 mm and centroids at Z = 23.25 mm. Confirm IDs, volumes and interference checks after reopening, and export STEP.

## Guided hexagonal array

- In [Mensa](../../Examples/README.md#89-mensa-prism-bank), double prism_radius to 14 mm. At Z = 45 mm each of the 16 brass sections should increase from 55.206 to 118.206 mm² and shift 7 mm toward negative X. Check for interference, reopen and verify body IDs, areas and a STEP export.

## Circular ports and rectangular throats on one guide

- In [Sculptor](../../Examples/README.md#90-sculptor-jet-ring), change vane_width from 10 to 36 mm. Check the eight wall sections at Z = 60 mm for areas of 88 and 192 mm² and a constant radial center distance of 66.25 mm. Confirm no interference, save and reopen, compare body IDs and export STEP.

## Pin clearance against rounded stops

- On a copy of [Pyxis](../../Examples/README.md#91-pyxis-corner-gauge), compare a full turn at 0.12 mm and 0.13 mm against Radius stop. Confirm the 0.125 mm gap at 98.37°. Reopen at that pose, return to zero and verify the same threshold results without interference.

## Measured bend allowances

- In [Alhena](../../Examples/README.md#92-alhena-control-pod), change die_allowance from 5.5 to 6.5 mm. Confirm both shoulder rows in the bend CSV, 2 mm of additional stock and a 2 mm shift in the last mounting holes in DXF. Reopen the document, check the blank and folded extents, and inspect the SVG.

## Cylindrical shell openings

- In [Eridanus](../../Examples/README.md#93-eridanus-bobbin-rack), edit reel_wall from 2 to 6 mm. Confirm six annular sections at Z = 24 mm with areas of 113.097 then 414.690 mm². Reopen and verify the 0.2 mm pin clearance, stable body IDs and STEP export.

## Diffuse color bounce

- Reopen [Caph](../../Examples/README.md#94-caph-light-wells), recall both Studio views and export at HD. Confirm a 35 mm radius in both and a change in bounce strength from 0% to 100%. The matte rings should pick up the well colors. Check that a clipped wall contributes no tint.

## Custom body finishes

- Try [Pictor](../../Examples/README.md#95-pictor-sample-dial). Check that an incomplete hex value disables Apply, a valid value previews in the viewport, and Cancel restores cyan. Repeat and apply. Check single-step Undo and Redo, then save and reopen to confirm the three settings and the Studio image.

## Conical shell openings

- Edit **Open the taper** in [Indus](../../Examples/README.md#96-indus-tension-rollers). Confirm a Cone opening. Increase the web to 7 mm and verify the clearances, then save and reopen. Export STEP and inspect the tapered rims and cylindrical bores.

## Multi-section lofts with paired guides

- Open [Pollux](../../Examples/README.md#99-pollux-flow-cell). Change swell, section both passages at Z = 48 mm and compare their wall areas. Reopen and export STEP. Move one intermediate circle off the opposite guide and confirm Preview rejects the mismatch.

### Transverse slide clearance

- On [Aludra](../../Examples/README.md#114-aludra-precision-slide), check Traverse from 25 to 125 mm against Datum rail and back after reopening. Confirm four clear intervals at 0.125 mm, a shortfall at 0.13 mm and no overlap in either direction.
- On [Centauri](../../Examples/README.md#100-centauri-comparator), compare Quick and Adaptive from 8 to 132 mm against Gauge shoe with a 0.21 mm minimum. Only Adaptive finds a shortfall. Verify a 0.2 mm gap at 62.37 mm, reopen there and clear the return at 0.19 mm.

### Joint orientation edges

- On [Hydrus](../../Examples/README.md#101-hydrus-vision-head), select Aim camera and change Moving Edge from 15 (+X) to 21 (+Y). Preview the quarter-turn and verify no overlaps. Apply, reopen and check the aperture reaches Y = −81.1 mm. Reset to Automatic and confirm the lens points along +X again.

### Per-bend deduction

- On [Fomalhaut](../../Examples/README.md#102-fomalhaut-fan-deck), raise deduct from 3.5 to 4.5 mm. Confirm 5 mm setbacks, 5.5 mm allowances, 254 mm total blank length and the last pair of DXF mounting holes at X = 245 mm. Compare the folded volume and check for interference before and after reopening.

### Outside leg dimensions

- On [Lupus](../../Examples/README.md#103-lupus-dual-choke), raise tool_radius from 4 to 20 mm. Check the folded cover remains 112 × 84 × 70 mm with 0.5 mm of radial stud clearance. Verify the straight lengths change from 78, 58, 78 to 62, 26, 62 mm. Reopen and compare the 215.471 mm blank against the bend table.

### Studio light levels

- On [Sirius](../../Examples/README.md#104-sirius-impeller), recall Balanced and Edge light. Compare at the same exposure and verify 15%, 55% and 300% on the latter. Reset the levels and compare with Balanced. Recall again after reopening.
