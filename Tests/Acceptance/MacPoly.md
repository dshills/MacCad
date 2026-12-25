# MacPoly Live Link and Argento II

Use the [native exercise](../../docs/macpoly.md) on a copy of [358 Argento II](../../Examples/collections/products.md#358-argento-ii). Run the [two-server check](../../docs/mcp.md#link-argento-ii-to-macpoly) with a local Live Link build of each app. No installed app or visible window is required for the automated check.

| Requirement | Expected evidence |
| --- | --- |
| MOD-129 | Connect a local link and change the shade by 6 mm. Observe a new revision under the same link ID. Disconnect and resume. A competing file replacement stops publication. |
| MOD-130 | Protect all geometry unless a panel is selected. Check the 12 stationary rim controls and reject changed rear, lateral or fixed samples and an excessive offset. |
| MOD-131 | Compare the four-handle fit against a known polynomial. Verify thickness, maximum error, RMS error and excessive residual rejection. Confirm that preview leaves history unchanged. |
| MOD-132 | Set the deck finish in MacPoly, change the CAD shade, retain local edits, return the result and verify one-step undo, redo and reopen. The next refresh clears acknowledged offsets without applying them twice. |
| MOD-133 | Sample the 36 moving display bodies over 97 frames. Check parent transforms and a motor offset. Reject empty, stationary and oversized clips. Check the monitor at rest, 45° and 90°. |
| MOD-134 | Exercise both servers through stdio. Reject stale returns. Replacing a return file after review must leave the accepted payload unchanged. Reconnect after save and reopen. |

Hosted tests live in `MacPolyLinkTests`, `MacPolySculptTests`, `MacPolyMotionTests` and `LearningGalleryTests`. Use `Scripts/verify-argento-ii.py --cycle` for the assembly exercises. The clearance checks are discrete poses. Fit error applies to the samples on the chosen surface.
