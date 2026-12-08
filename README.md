# MacCad

MacCad is a native macOS mechanical CAD project. Phase 1 opens an OCCT-generated box in a Metal viewport and exports and opens self-contained STEP files. The app targets Apple Silicon and macOS 15 or later.

## Build and test

Install Xcode with the macOS and Metal toolchains, CMake, and Ninja. The Xcode project is checked in. XcodeGen is needed only to regenerate it after changing `project.yml`.

```sh
Scripts/build-occt.sh
Scripts/test-maccad.sh
open .build/DerivedData/Build/Products/Debug/MacCad.app
```

The first build downloads the pinned OCCT 8.0.2 source archive from GitHub and verifies its SHA-256 against `Dependencies/occt.env`. Later builds reuse the verified archive. Set `MACCAD_BUILD_JOBS` to control Ninja parallelism. The app bundle includes the OCCT libraries, runtime resources, build inventory, and notices.

MacCad opens a 60 × 40 × 25 mm box. Choose **Export STEP**, then **Open STEP** and select the exported file. Both windows should report one solid with a volume of 60,000 mm³. Drag to orbit, Shift-drag or right-drag to pan, and scroll or pinch to zoom. Standard views are in the **View** menu.

The hosted tests check B-rep and AP242 STEP round trips, solid dimensions and volume, cancellation and native handle release, atomic export failure, and pixels produced by the Metal viewport renderer.

## Dependency and distribution decisions

The development build uses ad hoc local signing. OCCT is dynamically linked and its LGPL 2.1 license and OCCT exception are bundled. Before distributing a signed release, verify the chosen LGPL route with the shipped code-signing and library replacement behavior and provide the corresponding source and notices. If that route cannot be satisfied for the shipped artifact, resolve commercial OCCT terms before release. The planned sketch solver uses application-owned native code and the system Accelerate framework. [OCCT redistribution guidance](https://github.com/Open-Cascade-SAS/OCCT/discussions/1748)

See [SPEC.md](SPEC.md) for the product contract and [PLAN.md](PLAN.md) for the implementation milestones.
