# MacCad roadmap

**Current release:** [MacCad 0.31.0](docs/whats-new.md#maccad-0310), build 34, December 2026. **Next:** 0.32.0 · Collaborate.

This file is the short list of what is in flight and what comes next. Keep it short. Detail lives in the files below.

| To find | Look in |
| --- | --- |
| What MacCad must do, by requirement ID | [SPEC.md](SPEC.md) and its area files in [specs/requirements](specs/requirements/) |
| How to verify a shipped workflow | [Verification catalog](specs/verification.md) and [Tests/Acceptance](Tests/Acceptance/) |
| Proposals for future releases | [specs/proposals](specs/proposals/) |
| What shipped in each release | [What’s new](docs/whats-new.md) |
| Finished plans and logs | [1.0 build plan](specs/history/1.0-build-plan.md) · [Parity and milestone log](specs/history/parity-and-milestones.md) · [0.22–0.25 release checks](specs/history/release-checks.md) |

## Now · 0.32.0 Collaborate

Let someone direct a design by pointing and speaking, without knowing feature names or CAD commands. MacCad supplies the geometry, highlighting, and engineering checks. The connected agent interprets the request. [Proposal](specs/proposals/v0.32.0-collaborate.md)

Try the [pointing workflow](specs/proposals/v0.32.0-collaborate.md#point-in-maccad-talk-in-chat) with Breguet on the local build. Verify each step against the [release checks](specs/proposals/v0.32.0-collaborate.md#release-checks).

- [ ] **Requests and permissions.** Pin immediately in Interactive. Test delayed speech and enforce Observe, Review and Autonomous across direct edits and plans.
- [ ] **Early visual prototype.** Tap a part in the companion window. Keep its numbered highlight tied to the captured view as the camera moves.
- [ ] **Approval and undo.** Preview Turned Brass on Breguet’s Chapter ring 5, accept and undo. Automate pause, duplicate delivery, stale targets, revalidation and disconnect checks.
- [ ] **Mark and speak.** Verify area hints, explicit pins and arrows in MacCad with speech and text handled by the connected AI client.
- [ ] **Engineering and presentation.** Verify dimensions, fit, gear changes and lighting. Test tools-only delivery and optional subscriptions.
- [ ] **Rendering and demo.** Measure local feedback during rebuilds and film the verified clock workflow.

## Open items

- [ ] **Verify Blueprint on a physical Retina display.** Repeat the countersunk flange and rounded enclosure walkthroughs at fit and close zoom. Check smooth orbiting, occlusion, divider clipping and leaders following visible geometry. The [existing checks](Tests/Acceptance/Phase-3.md#blueprint-close-up-picks-and-leaders) cover a native 1× display and offscreen 1× and 2× rendering.
- [ ] **Reconcile native and MCP workflows.** Compare the native menus, panels, operation registry, and file formats against the public MCP schema and real stdio results. Record each missing or partial workflow and continue until its native equivalence is verified. [Earlier parity log](specs/history/parity-and-milestones.md#local-mcp-parity-backlog)
- [ ] **Refresh the specification’s scope.** The [out-of-scope list](SPEC.md#out-of-scope) still reflects the 1.0 decisions and names features that have since shipped, such as screw-drive joints, sheet metal, motion, and 3MF. Update it with the owner and add requirements for shipped areas the contract does not yet cover.
- [ ] **Refresh the release qualification record.** [Phase 4](Tests/Acceptance/Phase-4.md) predates the notarized releases. Record the current state of the reference-hardware performance gates (AT-09, AT-10) and the clean-Mac check (AT-11).

## Later · candidates

The [competitive gap analysis](specs/proposals/competitive-gap-analysis.md#5-recommended-implementation-sequence) (December 14, 2026) ranks the next candidates: verified 3MF with slicer handoff, a contact-limited Move Joint, Studio shot lists, edge-based sheet flanges, flexible drawing sets, editable text and mounting details, mesh references and local STEP edits, HDR environments with GLB/USDZ, and richer joints. Some may have shipped since. Check [What’s new](docs/whats-new.md) before picking one up, then promote it here with an acceptance check.

## Keeping this roadmap current

- Each item names its outcome and how it will be verified, with a link to the acceptance record or proposal. Aim to keep this file under about 8 KB.
- Start a release with a proposal in `specs/proposals/`, then list its slices under **Now**.
- When an item ships, delete it here. Describe it for users in [What’s new](docs/whats-new.md), add or update requirements in the matching area file, and add its checks to the [verification catalog](specs/verification.md). Move engineering notes worth keeping to `specs/history/`.
