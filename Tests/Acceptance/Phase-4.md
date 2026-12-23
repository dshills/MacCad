# Phase 4 release qualification

These are internal Release checks on an Apple M4 Pro Mac16,11 with 64 GB of RAM, macOS 27.2.1 build 26B131, Xcode 27.2 build 27B52, AC power, and an external display. The reference configuration in [the acceptance requirements](../../specs/requirements/acceptance.md) is an Apple M2 with 16 GB, macOS 15.x, and the built-in display. Measurements on this host are development evidence.

## Native accessibility and Close

- **AT-12, keyboard with VoiceOver enabled.** Opened the bracket from the file panel with the keyboard. Used the final candidate’s Option-Command-B navigator shortcut to select Body 1, then Tab and Space to expand Subshape Selection and choose Edge 1. Opened Fillet from the Model menu using keys, entered 5,000 mm in the focused dimension field, and pressed Return. The accessibility tree exposed the named dimension and the error text. Escape canceled the operation and Command-S saved with the original 20,171.681 mm³ solid still visible. VoiceOver speech was not recorded. The system's original VoiceOver setting was restored at the user's request.
- **AT-12, Increase Contrast.** On the signed Release build, the selected body displayed a checkmark and a bright outline against the darker viewport. Hiding it exposed the hidden state and a Show Body action, and the viewport reported Empty. The error state has an explicit Error label and icon. Increase Contrast and Reduce Transparency were verified off again after the check, matching the starting settings.
- **AT-13, Close and Save.** The active-preview Close sheet offered Continue Editing and Cancel Command and Close. Continue Editing preserved the preview. Command-S saved the committed centimeter revision while the preview remained active. After canceling the preview and closing, reopening showed one Extrude feature and the same solid. Cancel on the dirty Close sheet kept the unsaved millimeter setting open. Discard closed the window and reopening returned to centimeters. Save on the dirty Close sheet committed millimeters and closed the window.
- **AT-13, save failure.** A disposable bracket in a directory with write access removed could be opened and edited. Choosing Close and Save failed before replacement. Cancel left the dirty window open with the unsaved units. On retry, Save a Copy wrote a new centimeter document and closed the window. The original manifest digest stayed byte-identical.

## Reproduction

Before each release commit, remind Davin to update `CHANGELOG.md` with the version and release date. Separate new features, bug fixes and performance improvements. For the first edition, check recent tags against the release notes and backfill verified changes. Identify the workload and build for any speed comparisons.

1. Run the hosted tests with `Scripts/test-maccad.sh`. Run `Scripts/check-file-transactions.sh` for the process-termination checkpoints.
2. Set `MACCAD_DEVELOPMENT_ID` to an authorized Apple Development identity and run `Scripts/release-candidate.sh`. The script builds the optimized application, signs the app and every bundled dylib with the same team, and emits a local archive, build and linkage inventory, source archive, and checksums. The app retains Hardened Runtime and normal library validation. A hardened ad hoc Xcode product cannot load these embedded dylibs on the test host.
3. Run `Scripts/qualify-release.sh /path/to/MacCad.app` from an interactive desktop. The runner verifies the fixture and candidate digests, runs one warm-up and five measurements, and records the worst launch, recompute, import, responsiveness, and orbit p95 values. Timing ends on actual Metal presentation. The orbit uses the fixed 238,080-triangle mesh in a 1,440 × 900 point viewport. Use `--observational` before the app path on a development Mac outside the reference configuration. App signposts expose package read, sketch solve, recompute, tessellation, STEP decode and viewport buffer time without document data or paths.
4. Use the release owner's Developer ID Application identity and existing notarytool profile with `Scripts/release-candidate.sh --notarize`. The script validates the signature, staples and verifies the Apple ticket, and emits the distributable archive. Re-run the acceptance suite on the exact signed candidate and reference setup. [Apple’s notarization requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## Performance and candidate record

For a separate background diagnostic, run `Scripts/qualify-release.sh --background /path/to/MacCad.app`. Reports marked `commandCompletion` measure Metal completion callbacks and cannot establish the display presentation criteria. Retain the foreground `presentation` records for release qualification.

One warm-up preceded five measured launches. Times are in milliseconds.

| Run | Launch | Plate recompute | Assembly import | Cancel while OCCT was active | Orbit frame p95 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 469.45 | 230.31 | 357.52 | 0.08 | 16.67 |
| 2 | 563.34 | 231.02 | 389.72 | 0.10 | 16.67 |
| 3 | 390.35 | 232.11 | 338.39 | 0.07 | 16.67 |
| 4 | 418.32 | 215.18 | 335.65 | 0.08 | 16.67 |
| 5 | 434.09 | 231.83 | 333.18 | 0.08 | 16.67 |
| Worst | 563.34 | 232.11 | 389.72 | 0.10 | 16.67 |

- Release executable SHA-256 `ce5d91909fc438867b1896c53699dbf006ae6dcd858c736970bc6c6f29c5740e`.
- Internal archive SHA-256 `d62a094d4ca182b2dfb0bd89c99adf7318e577cc165183737f050f05e4952636`.
- All three performance inputs matched the [fixture digest manifest](../Fixtures/Performance/SHA256SUMS).
- The candidate's checksums, source digest inventory, configuration, signing metadata and per-run timing JSON are in the local release and qualification artifact directories.

## Regression coverage

The hosted suite passed 29 checks. It covers the editable bracket, sketch and solid operations, STEP and STL, failure handling, recovery, preview isolation and payload limits. The cross-process interruption driver has a separate entry point. These hosted tests are Debug evidence. The signed Release app ran the native UI and presentation checks above.

## Production release gates

The internal candidate passed arm64, 15.0 deployment-target, team signature, library closure, embedded Metal shader, notice, and source digest checks. The production gates require a Developer ID identity, an authorized notarization profile, a clean Apple Silicon Mac for AT-11, and the reference M2 for AT-09 and AT-10. The release owner also needs the OCCT redistribution record for using replacement libraries with the signed app. The internal archive includes the pinned OCCT source and bundled license notices. [OCCT distribution guidance](https://github.com/Open-Cascade-SAS/OCCT/discussions/1748)
