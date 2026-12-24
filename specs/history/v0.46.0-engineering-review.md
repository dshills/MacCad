# MacCad 0.46.0 · Engineering review

A designer widening a removable battery should see which rails it hits before committing a change. The same question from an MCP agent should return the same pair identities, volumes and evidence.

| Slice | Acceptance |
| --- | --- |
| Interference | Explain positive overlaps and isolate a section. Require a reason for intentional overlaps. A geometry change invalidates the approval and raw collision checks always retain the hit. |
| Live feedback | Compare a settled preview with the current assembly. Recheck incident pairs of changed solids including indirect changes. Measure the collision phase separately from rebuild time, aiming for under 100 ms for a single body on the development Mac. |
| Tolerances | Resolve saved face pairs, mixed distributions and shared process variation. Report worst case separately from estimated yield. |
| Service | Verify multi-part removal paths and reverse installation, with blockers at intermediate stages. |
| Manufacturing | Identify thin features, blind floors, blocked tool entries and missing clearance-hole hardware. Expose assumptions and corrective actions. |
| MCP | Provide revision-guarded review, alternatives, verification and inspection images. Preview checks must leave the original model untouched. |

Use an editable Falco Pro II, battery extraction, a deliberate battery interference, hinge fits and a driven rotor study as end-to-end checks. Record what was tested separately from manufacturing or flight qualification.
