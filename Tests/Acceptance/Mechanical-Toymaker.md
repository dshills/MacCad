# Mechanical Toymaker · Local 0.35.0 checks

[Requirements](../../specs/requirements/modeling.md) · [Gallery](../../Examples/README.md#mechanical-toymaker) · [MCP](../../docs/mcp.md#design-and-time-a-mechanism)

Use a local Debug build. The scripts start isolated MacCad processes and work on disposable documents.

```sh
app="$PWD/.build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-motion-designer.py "$app"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-cam-designer.py "$app"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-cam-designer.py "$app" --saved "Examples/317 Doppio Camshaft.maccad"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-toymaker.py "$app"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-fantasia.py "$app"
```

| Contract | Observed on local copies |
| --- | --- |
| MOD-69 · [Motion Designer](../../docs/motion-designer.md) | At 72 samples the leaf’s six-bar peak error was 1.204 mm and four-bar peak was 1.786 mm. The slider-crank reproduced a 42 mm stroke within 0.002 mm. All three replayed within 0.002 mm of the fitted trace. The zero-error leaf build and a stale build were rejected. Preview, undo, redo and reopening passed. |
| MOD-69 · Foglia | At 12 and 24 rpm, the 73 playback positions matched within 0.002 mm. Print Studio placed all 16 solids using a 256 mm cubic profile with 5 mm margin and 0.4 mm nozzle. The plan had no findings. |
| MOD-70 · [Doppio](../../docs/cam-designer.md) | The 11-body set passed all 55 home-position pair checks. Measured roller clearances were within 0.002 mm of 0.04 and 0.18 mm. After changing the second delay from 60° to 20°, that follower lifted 4.224 mm at 60° after reopening. The sequence test also verified a nonmutating preview and a recut recognized by Cam Designer. |
| MOD-71 · [Fantasia](../../docs/fantasia.md) | Nine sampled poses through a turn. All 244 moving solids returned home. Bunny rose 16 mm at 90°, then 20 mm in the taller preview. Changing two cues together, rejecting invalid, duplicate and stale edits, undo, redo and reopening with wider feet passed. The saved film has 384 frames at 24 fps. |
| MOD-71 · [Eight toys](../../docs/toy-collection.md) | 1,051 active solids in examples 308–315. Checked six poses per toy, a character-specific motion, diameter edit and reopen. [Luna](../../docs/toy-workshop.md) retained motion after personalization. The nameplate review flagged thin lettering. Its separately acknowledged 3MF contained 904 triangles. |

The local two-worker Xcode run passed 2,129 tests with 7 skipped and zero failures. The skips covered the GPU benchmark, two Breguet live sessions, three external test drivers and a local simulation workspace. The Debug run used the existing compiled Metal library for the unchanged viewport shader. Gallery and sequence tests passed again after adjusting the framing of Layers.

The images are native Studio exports or offscreen views of the MacCad controls. This record covers digital samples and geometry. It does not certify continuous contact, manufacturing readiness, loads, physical print quality or child safety.
