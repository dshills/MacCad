# Officina · 0.50.0 acceptance

[Proposal](../../specs/proposals/v0.50.0-officina.md) · [Workshop walkthrough](../../docs/officina.md) · [Build Books](../../docs/build-books.md)

Run `Scripts/test-maccad.sh` with the shared Debug build, then run these checks from the repository root. The MCP checks use disposable copies.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/example-catalog.py
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-officina.py --gallery
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-build-book.py --workshop "Examples/368 Officina.maccad"
```

- **MOD-144** · Release the flywheel and the three machine spindles at 12 rad/s without damping or gravity. Check one second of travel, including the lathe ratios 1, 1, −4/3 and 16/9. Slide the drawer 80 mm, then close playback and confirm the model is unchanged.
- **MOD-145** · The sample brief gives about 139.4 g, 3.52 solid-flow hours and $3.72. Substitute an 80 mm printer, remove one washer and reduce the budget to $3. Check that all three failures appear. Restore the shop, save a 140 g ceiling, reopen the file and verify undo.
- **MOD-146** · Compare port diameters of 10, 12, 14, 15 and 16 mm with the original. Require six panels, falling mass and refusal to preview a failing option. The 140 g ceiling excludes the first two designs. Check that a coarse unresolved load estimate preserves the other measurements.
- **DRAW-23** · Check both illustrated books, the flywheel template, the archive and STEP contents, and stale document handling. The shop has 567 visible bodies grouped into 20 steps. Unpriced purchases require a human estimate.
- **Print Studio** · Inspect the two 3MF plates. Check positions, units and the triangle meshes. Confirm physical clearances on test pieces before assembling hardware.

The flywheel is a hand-operated project. The shop demonstrates scale motion and sourcing. These checks do not validate a physical build or qualify a machine for use.
