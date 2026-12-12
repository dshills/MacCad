# MacCad development builds

Use Xcode or `Scripts/test-maccad.sh` for hosted tests, and reuse `.build/DerivedData` for command-line Debug builds. Both test paths manage their temporary fixtures under `.build/test-scratch`. Run standalone tests and compiler probes through `python3 Scripts/with-maccad-scratch.py <command>`. Write temporary files to its `$TMPDIR` and pass `-module-cache-path "$PWD/.build/scratch-module-cache"` to standalone Swift probes.

For parallel focused hosted tests, run `Scripts/build-occt.sh --ensure` once before starting the runs. Each agent can use `python3 Scripts/with-maccad-scratch.py xcodebuild test` with `-only-testing`, its own absolute temporary `-derivedDataPath` under `.build`, and its own result bundle and log. Reuse each agent's directory for focused retries and remove the temporary directories after verification. Use `Scripts/test-maccad.sh` and the shared `.build/DerivedData` for the integrated full suite.

Reuse one development app bundle for native walkthroughs and use a disposable copy of the document. Quit the instances you start for testing. Keep new scratch builds temporary and run `python3 Scripts/prune-build-cache.py` after a batch of ad hoc probes.

## MacCad documentation

Keep `README.md` short with the project overview, quick start, guide links, and representative screenshots. Put feature instructions and details in the appropriate guide under `docs/`. Link any new guide from the README.

## CAD feature examples

Include a working example with every major CAD feature. Add an editable `.maccad` package under `Examples/` or extend an existing example that clearly demonstrates the feature. In `Examples/README.md`, link the model, show a native MacCad screenshot, and give a short exercise with a specific change and the result users should see. Link to the relevant guide for details. Verify the exercise on a disposable copy in the current build before calling the feature complete.
