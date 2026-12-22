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
| MOD-96 | The original tool group against active fixtures passes a 2 mm margin at 34 poses using 24 intervals plus transitions. A 15 mm request flags the tool holder and live center at about 13.54 mm. Synthetic geometry covers positive overlap, separation and intentional internal fits. |

Run `ToolroomDriveTests`, `ToolroomCutTests`, `ToolroomSessionTests` and `LearningGalleryTests` in the hosted suite. After building Debug, run both MCP catalogs against disposable copies with the following command.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-torricelli.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad \
  --renders .build/torricelli/verification
```

Inspect the six native PNGs. Confirm the source manifest stays byte-identical. The stock preview is temporary. Sampled checks cover the assigned solids at the reported stations only.
