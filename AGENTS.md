# MacCad development builds

Use Xcode or `Scripts/test-maccad.sh` for hosted tests, and reuse `.build/DerivedData` for command-line Debug builds. Both test paths manage their temporary fixtures under `.build/test-scratch`. Run standalone tests and compiler probes through `python3 Scripts/with-maccad-scratch.py <command>`. Write temporary files to its `$TMPDIR` and pass `-module-cache-path "$PWD/.build/scratch-module-cache"` to standalone Swift probes.

For parallel focused hosted tests, run `Scripts/build-occt.sh --ensure` once before starting the runs. Each agent can use `python3 Scripts/with-maccad-scratch.py xcodebuild test` with `-only-testing`, its own absolute temporary `-derivedDataPath` under `.build`, and its own result bundle and log. Reuse each agent's directory for focused retries and remove the temporary directories after verification. Use `Scripts/test-maccad.sh` and the shared `.build/DerivedData` for the integrated full suite.

Reuse one development app bundle for native walkthroughs and use a disposable copy of the document. Quit the instances you start for testing. Keep new scratch builds temporary and run `python3 Scripts/prune-build-cache.py` after a batch of ad hoc probes.

## Visual design is a core priority

MacCad’s visual design is Davin’s favorite part of the app. Preserve its distinctive look and take opportunities to improve it as part of everyday feature work. Give the modeling workspace as much care as the finished render. Keep edges crisp, selections easy to follow, and dimensions legible against the model.

Look for ways to make Photo Studio lighting, reflections, and shadows more realistic, expand the range of model materials and finishes, and introduce new views that help users understand or present a design. When changing visuals, inspect the result in the native app with a representative model and share a screenshot at the milestone.

## MacCad documentation

MacCad’s project tagline is **Make Beautiful Things**. Use it on the project overview. Carry that idea into the guides by showing what readers can make, then giving them a concrete way to change the model or recreate the view.

Keep `README.md` short with the project overview, quick start, guide links, and representative screenshots. Put feature instructions and details in the appropriate guide under `docs/`. Link any new guide from the README.

## CAD feature examples

Include a working example with every major CAD feature. Add an editable `.maccad` package under `Examples/` or extend an existing example that clearly demonstrates the feature. Update `Examples/catalog.json` and the appropriate guide under `Examples/collections/`. Link the model, show a native MacCad screenshot, and give a short exercise with a specific change and the result users should see. Follow `Examples/CONTRIBUTING.md` to generate the thumbnail and `Examples/README.md` index. Link to the relevant guide for details. Verify the exercise on a disposable copy in the current build before calling the feature complete.

## Planning documents

Start planning from `PLAN.md`, the short roadmap of what is in flight and next. `SPEC.md` is the index of the product contract and links to one file per requirement area under `specs/requirements/`; read only the areas a task touches. Keep requirement IDs stable and cite them in tests and acceptance records. Put new release proposals in `specs/proposals/` and finished plans in `specs/history/`. When work ships, remove it from `PLAN.md` and follow the upkeep rules at the end of that file.

## Published release verification

For dshills/MacCad, compare the published ZIP to the signed local archive with
`python3 Scripts/verify-published-zip.py TAG --local PATH_TO_ZIP`.
When the release check requires downloading MacCad.zip, use the same helper with
`--download NEW_PATH` in place of `--local PATH_TO_ZIP` and continue the usual
bundle checks. This records a completed verification download in the shared Git
directory for daily metrics. Avoid unlogged ZIP downloads during release checks.

For each public MacCad release, coordinate the [website gallery handoff](docs/development.md#website-gallery-handoff) with the Mac CAD Marketing thread. Send the published tag, commit, catalog counts and new examples. Verify the live gallery and model download separately from the app ZIP. If the gallery is still pending, say so in the release report.
