# MacPoly Live Link and Argento II

Use the [native exercise](../../docs/macpoly.md) on a copy of [358 Argento II](../../Examples/collections/products.md#358-argento-ii). Run the [two-server check](../../docs/mcp.md#link-argento-ii-to-macpoly) with a local Live Link build of each app. No installed app or visible window is required for the automated check.

| Requirement | Expected evidence |
| --- | --- |
| MOD-162 | Connect a local link and change the shade by 6 mm. Observe a new revision under the same link ID. Disconnect and resume. A competing file replacement stops publication. |
| MOD-163 | Protect all geometry unless a panel is selected. Check the 12 stationary rim controls and reject changed rear, lateral or fixed samples and an excessive offset. |
| MOD-164 | Compare the four-handle fit against a known polynomial. Verify thickness, maximum error, RMS error and excessive residual rejection. Confirm that preview leaves history unchanged. |
| MOD-165 | Set the deck finish in MacPoly, change the CAD shade, retain local edits, return the result and verify one-step undo, redo and reopen. The next refresh clears acknowledged offsets without applying them twice. |
| MOD-166 | Sample the 36 moving display bodies over 97 frames. Check parent transforms and a motor offset. Reject empty, stationary and oversized clips. Check the monitor at rest, 45° and 90°. |
| MOD-167 | Exercise both servers through stdio. Reject stale returns. Replacing a return file after review must leave the accepted payload unchanged. Reconnect after save and reopen. |

Hosted tests live in `MacPolyLinkTests`, `MacPolySculptTests`, `MacPolyMotionTests` and `LearningGalleryTests`. Use `Scripts/verify-argento-ii.py --cycle` for the assembly exercises. The clearance checks are discrete poses. Fit error applies to the samples on the chosen surface.

## Local verification · 2026-12-26

On an M4 Pro, the MacCad development build and the installed MacPoly 9.6.0 helper completed the headless exercise using a disposable Argento II.

- MOD-162, MOD-165, MOD-167 · A 6 mm shade extension preserved the grip and teal deck. MacCad rejected the stale return. Applying the fresh return produced one undo step. Redo, reopening both projects, resuming and refreshing kept the revision and cleared the acknowledged overrides. The reopened MacPoly scene rendered the camera.
- MOD-163, MOD-164 · The deck rejected sculpting. The four-corner grip lifted up to 1.584 mm with a maximum fit residual below 0.0001 mm across 445 samples.
- MOD-166 · MacPoly loaded 793 visible bodies and 97 frames. The separate assembly check examined 314,028 pairs per pose at rest, 45° and 90°. The monitor cleared the fixed assembly at those poses. Intermediate poses are unverified.
- MOD-167 · The full server completed the exchange. The Studio, Spatial and Motion catalogs exposed the tool. The Printing catalog excluded it.
