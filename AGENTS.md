# MacCad development builds

Use Xcode or `Scripts/test-maccad.sh` for hosted tests, and reuse `.build/DerivedData` for command-line Debug builds. Both test paths manage their temporary fixtures under `.build/test-scratch`. Run standalone tests and compiler probes through `python3 Scripts/with-maccad-scratch.py <command>`. Write temporary files to its `$TMPDIR` and pass `-module-cache-path "$PWD/.build/scratch-module-cache"` to standalone Swift probes.

Reuse one development app bundle for native walkthroughs and use a disposable copy of the document. Quit the instances you start for testing. Keep new scratch builds temporary and run `python3 Scripts/prune-build-cache.py` after a batch of ad hoc probes.
