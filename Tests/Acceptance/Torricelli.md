# Torricelli · Machine controls

[Modeling contract](../../specs/requirements/modeling.md) · [Model](../../Examples/README.md#339-torricelli) · [Manual exercise](../../docs/toolroom.md) · [MCP](../../docs/mcp.md#operate-a-toolroom-lathe)

Use a disposable copy of the bundled example. Keep Monarch intact as a separate tutorial.

| Requirement | Verification |
| --- | --- |
| MOD-91 | Change Low → Direct → High while preserving prior phase. Try neutral, reverse, clutch, feed, cross and half-nut. In the Transmission cutaway inspect the three meshing pairs. The lamp lifts away with the headstock lid. Direct with General advances 2 mm in eight input turns. The next turn on 20 TPI adds 1.27 mm. |
| MOD-92 | Check that only one chuck is visible. A 2 mm radial offset moves all scroll jaws, only the selected independent jaw, or the collet segments. Verify world translations and parent rotation. Check the tool group against the hood and other active fixtures for each chuck at the same 2 mm margin. |
| MOD-93 | Reverse through the free play in several increments. Reject an overtravel request atomically. Check the relative zero and absolute readouts independently. |
| MOD-94 | Pick the range selector, half-nut and handwheels by body. One Direct turn on Metric 1.5 changes Z from 185.00 to 183.50. Verify play, pause, reset, cutaway, restoration and setup replacement with preview, reopen and undo. |
| MOD-95 | With General and Metric 1.5, compare the analytic volume with the oriented mesh. Check the phase under the insert and the exact thread entry. Expect 750 turns, 45 mm threaded and about 60,732 mm³ removed. Scrub to zero and close. Change the second diameter to 26 mm with no thread, preview, apply and undo. |
| MOD-96 | The original tool group against active fixtures passes a 2 mm margin at 34 poses using 24 intervals plus transitions. A 15 mm request flags the carbide insert and live center at about 13.86 mm. Synthetic geometry covers positive overlap, separation and intentional internal fits. |

Run `ToolroomDriveTests`, `ToolroomCutTests`, `ToolroomSessionTests` and `LearningGalleryTests` in the hosted suite. After building Debug, run both MCP catalogs against disposable copies with the following command.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-torricelli.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad \
  --renders .build/torricelli/verification
```

Inspect the six motion PNGs, the Torricelli, Seat, T16 and Released views and the three exported part PDFs. Confirm the source manifest stays byte-identical. The stock preview is temporary. Sampled checks cover the assigned solids at the reported stations only.

## T16 service study · MOD-94–96

The full MCP catalog exercises the [T16 cartridge](../../docs/toolroom.md#set-the-t16-cutting-edge-on-center) on another disposable copy. In the nominal pose check all 24,752 pairs involving the 13 cartridge parts against the assembled bodies. The scope includes the interface to the existing post. It excludes unrelated pairs elsewhere on the machine.

- Confirm physical contacts for the carrier, mounting screws, shim, shank, three clamp tips, insert and insert lock. Check nominal thread envelope clearance of 0.01 mm radially. Model threads by their major diameter here.
- With `tool_shim` at 3.10 mm, expect a single 104.92 mm³ overlap of the shank and carrier. With the original shim, raise the clamps 1 mm and verify no overlaps at 0, 12, 24 and 32 mm of withdrawal. Check a 10.5 mm shim-to-carrier gap after applying the final pose.
- With the tool seated, change `tool_shim` from 1 to 1.25 mm. Reopen and verify the upper edge moves to +0.25 mm with the seat, lock and clamp contacts preserved. The fixed nominal turning path still assumes a 1 mm shim.

The [drawing packet](../../Examples/drawings/339-t16-cartridge.pdf) adds three dimensioned setup sheets to three native MacCad exports. Physical retention, tool strength, cutting forces and travel between the sampled service poses remain unverified.
