# MacCad product and engineering specification

This is the index of MacCad's product contract. It holds the purpose, scope decisions, and glossary, and links to one file per requirement area. For what to work on next, see the [roadmap](PLAN.md).

## Purpose

MacCad is an offline, native macOS application for creating and editing precise mechanical parts for individual designers, machinists, and makers. Its primary workflow is to draw a dimensioned sketch, build a solid, revise an earlier dimension without losing downstream design intent, and exchange the resulting geometry as STEP.

## 1. Scope and release decisions

| ID | Requirement |
| --- | --- |
| PLAT-01 | The release shall run natively on Apple Silicon Macs with macOS 15.0 or later. It shall provide native macOS document windows, controls, menus, and file dialogs. |
| PLAT-02 | Creating, editing, saving, recovering, importing, and exporting documents shall work without a network connection, account, or server. MacCad shall send no document content, telemetry, or crash reports to a service. |
| PLAT-03 | The initial distribution shall be a Developer ID–signed and notarized direct download with embedded dependencies. A clean supported Mac shall launch the app without Homebrew, developer tools, or a separate OCCT installation. The release shall include third-party notices and a documented, verified redistribution route for the pinned OCCT build and bundled libraries. |
| SCOPE-01 | A document shall contain an ordered parametric feature history and zero or more named solid bodies. Support multiple independent bodies per document and explicit references to earlier active bodies. |
| SCOPE-02 | Open native MacCad packages. Exchange solids as STEP and export binary STL. Export single-body shop drawings as PDF, SVG, and DXF and exploded assembly sheets as PDF. Import and export planar sketch geometry as bounded ASCII DXF. |
| SCOPE-03 | Local Model Context Protocol (MCP) is MacCad's AI interface. Offer access to the MacCad feature set through native document, modeling, inspection, presentation, and exchange workflows. Reuse native validation, Preview and Apply, and Undo for equivalent model operations. The client shall start MacCad with `--mcp` and communicate through standard input and output. |

[Script Studio and the Python API](specs/requirements/scripting.md) · SCR-01–06

### Out of scope

Linked external parts, screw-drive and coupled assembly joints, dimensioned multi-body and multi-page drawings, custom dimension placement, sheet metal with intersecting bend axes, tapered and multi-start fastening threads, tolerance-class certification, animation, simulation, arbitrary embedded executable plugins, collaboration, cloud storage, and specialized surface modeling are deferred. Imported STEP assembly instances become bodies in a part document. Import of drawing DXF, DWG, IGES, Parasolid, 3MF, and STL is deferred.

The reference workload and response targets in [Section 11](specs/requirements/acceptance.md) define the 1.0 size envelope for interactive performance.

## Requirement areas

Each area file holds the full requirement text. Requirement IDs are stable and are cited in code, tests, and acceptance records, so never renumber or reuse one. Add a new requirement to its area file with the next free ID.

| § | Area | IDs | File |
| --- | --- | --- | --- |
| 2 | Workspace and interaction | UI-01 … UI-39 | [workspace.md](specs/requirements/workspace.md) |
| 3 | Units, precision, and datum geometry | GEO-01 … GEO-05 | [units-and-geometry.md](specs/requirements/units-and-geometry.md) |
| 4 | Sketching and constraint solving | SK-01 … SK-54 | [sketch.md](specs/requirements/sketch.md) |
| 5 | Modeling commands | MOD-01 … MOD-173 | [modeling.md](specs/requirements/modeling.md) |
| 6 | Document transactions and feature history | HIST-01 … HIST-28 | [feature-history.md](specs/requirements/feature-history.md) |
| 7 | Native file format, saving, and recovery | FILE-01 … FILE-11 | [file-format.md](specs/requirements/file-format.md) |
| 8 | Import, export, and associative shop drawings | XCHG-01 … XCHG-11, DRAW-01 … DRAW-22 | [exchange-and-drawings.md](specs/requirements/exchange-and-drawings.md) |
| 9 | Implementation constraints, build boundaries, and ownership invariants | ARCH-01 … ARCH-06 | [architecture.md](specs/requirements/architecture.md) |
| 10 | Failure and user feedback | — | [failures.md](specs/requirements/failures.md) |
| 11 | Acceptance criteria, release gates, and performance fixtures | AT-01 … AT-14 | [acceptance.md](specs/requirements/acceptance.md) |

The [verification catalog](specs/verification.md) lists how to check each shipped workflow and maps requirement families to their evidence. Product proposals that are not yet part of the contract live in [specs/proposals](specs/proposals/). The finished 1.0 milestones are in [specs/history](specs/history/1.0-build-plan.md).

## Glossary

- STEP is the Standard for the Exchange of Product Model Data. AP203, AP214, and AP242 identify application protocols. STL is a stereolithography triangle mesh file.
- CAD means computer-aided design. ID is an identifier, and UUID is a universally unique identifier. JSON is JavaScript Object Notation. UTF-8 is the 8-bit Unicode Transformation Format. SHA-256 is the standard 256-bit hash function used for file integrity. ASCII is the American Standard Code for Information Interchange. MiB and GiB are mebibytes and gibibytes.
- IEEE is the Institute of Electrical and Electronics Engineers. XY, XZ, and YZ name datum planes spanned by their two named axes. M2 is the reference Apple chip, RAM is random-access memory, and AC power is wall power from the electrical mains.
- DWG, DXF, IGES, and 3MF name drawing, exchange, or mesh formats considered out of scope. NIST is the U.S. National Institute of Standards and Technology. SAS in an OCCT link names the French corporate form of the upstream publisher.
- Requirement identifiers start with PLAT (platform), SCOPE (release scope), UI (user interaction), GEO (geometry), SK (sketch), MOD (modeling), HIST (history), FILE (persistence), XCHG (exchange), ARCH (architecture), or AT (acceptance test). M1, M2, M3, and M4 identify implementation milestones when used as row labels. CASCADE is part of the Open CASCADE product name.

## Reference material

- Metric thread profile and fit terminology. [Bossard metric ISO threads](https://www.bossard.com/ch-en/knowledge-hub/resources/technical-information/metric-iso-threads/)
- OCCT release and macOS platform details. [OCCT 8.0.2 release](https://github.com/Open-Cascade-SAS/OCCT/releases/tag/V8_0_2) · [OCCT platform requirements](https://occt3d.com/dev/doc/overview/html/)
- STEP coverage and validation fixtures. [OCCT STEP translator](https://occt3d.com/dev/doc/overview/html/occt_user_guides__step.html) · [NIST STEP test cases](https://www.nist.gov/ctl/smart-connected-systems-division/smart-connected-manufacturing-systems-group/mbe-pmi-0)
- Redistribution and native packaging. [OCCT distribution guidance](https://github.com/Open-Cascade-SAS/OCCT/discussions/1748) · [Apple macOS distribution](https://developer.apple.com/macos/distribution/)
