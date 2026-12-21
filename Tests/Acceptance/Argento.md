# Argento and Sestante · local 0.33.0 checks

[Verification catalog](../../specs/verification.md#argento-and-sestante) · [Argento](../../docs/argento.md) · [Sestante](../../docs/industrial-design.md)

## Local verification

MacCad 0.33.0 build 36, Debug, Apple M4 Pro. The final integrated Xcode run passed 2,117 tests with five opt-in skips and no failures. The skipped drivers cover file interruption, exchange cancellation, responsiveness, the assembly GPU benchmark and the local simulation workspace. The new real-drawable test passed after the paused-pose fix. The native MCP harness passed with three workers. The five feature scripts below ran on disposable documents.

Xcode could not locate the Metal executable via its default toolchain. The local run compiled Viewport.metal with Apple’s installed Metal toolchain for macOS 15, placed the resulting default.metallib in the Debug app and excluded duplicate shader compilation during the hosted tests.

## Rendering on an Apple M4 Pro

For UI-34 and ARCH-01, compare two local Debug builds of the new renderer, before and after the depth prepass in d5ee3dcb. The first build already includes refraction. Both runs use the earlier 1,117-body Argento from 2ed309e2. Check out that revision of the example in a separate worktree to reproduce these timings. The 1,210-body redesign uses new optics, camera settings and grip geometry. This comparison isolates the rendering milestone within 0.33. It does not measure a released binary or the frame rate while orbiting.

Run `python3 Scripts/with-maccad-scratch.py python3 Scripts/benchmark-argento.py /path/to/MacCad.app/Contents/MacOS/MacCad --count 3 --samples 2` for each build in succession. The headless client opens disposable copies and recalls the same first view before each mode. Each cell gives the median duration in milliseconds before → after. One warm-up per mode is excluded. The timer includes renderer setup, GPU work, readback, PNG encoding and local file output at 1920 × 1080.

| Model | Model PNG | Interactive Studio with rays | Studio with two path samples |
| --- | ---: | ---: | ---: |
| Argento | 93.4 → 96.5 | 5,151.5 → 790.3 | 9,626.2 → 1,509.3 |
| Breguet | 94.9 → 92.4 | 3,621.5 → 1,034.2 | 7,004.8 → 1,978.7 |
| Maranello | 119.0 → 122.7 | 8,038.7 → 3,041.9 | 15,451.3 → 6,577.9 |

Depth rejection helps most where many bodies would be shaded behind visible surfaces. Model PNGs varied by up to 3.7 ms in either direction. Three observations on one host are too few to infer a small change. The Maranello single-pass times after the change ranged from 1.72 to 3.56 seconds.

## Reproducible exercises

Run the scripts below through `python3 Scripts/with-maccad-scratch.py python3`, passing the built MacCad executable as the first argument. Use a disposable document for interactive checks.

- **UI-34** · Run StudioRenderTests and StudioWorkspaceTests. Interrupt the live viewport with an orbit and a motor translation, then verify a fresh sequence at rest. Inspect glass transmission, a two-color linear-light average on an odd-sized Metal target and a fresh first pass. Check the visible result with [Realism](../../docs/argento-studio.md#light-the-camera).
- **UI-35, FILE-01** · `Scripts/verify-material-library.py` checks a filtered PNG swatch sheet, custom wood, single-face coating, invalid input, undo, redo, persistence, removal and body opacity.
- **MOD-66, MOD-67** · `Scripts/verify-sestante.py` exercises deformation and protection of the captured pocket. Changing the major interval from five to ten leaves 60 physical graduations, six of them long.
- **HIST-25** · `Scripts/verify-design-branches.py` checks the hood and bronze shell, a rejected branch, a stale review, selective adoption and undo.
- **XCHG-10** · `Scripts/verify-cinema.py` exercises synchronized cues and exports. Pass `--model 'Examples/296 Argento Rangefinder.maccad'` and `--full` for the long take. The [film](../../Examples/videos/296-cinema.mp4) uses [a separate timeline](../../Examples/videos/296-cinema.json), 384 frames at 24 fps, with the Cinema opening view and revised housing.
- **Assembly** · `Scripts/verify-argento.py` with `--cycle` exercises the aperture, shutter, transport and focus. See the [scope of the interference checks](../../docs/argento.md). Selected parts passed 93,560 home checks and 6,920 checks at each of 27 sampled poses. The smallest observed gear gap was 0.0376 mm. The checks do not establish continuous clearance or simulate flexible film.
