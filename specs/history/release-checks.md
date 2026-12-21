[← Roadmap](../../PLAN.md)

# Release verification checklists, 0.22–0.25 (finished)

Per-release verification notes that lived in the plan. Later releases record theirs in [What’s new](../../docs/whats-new.md) and the acceptance records under `Tests/Acceptance/`.

## v0.22.0 · Mechanism design

[Leonardo](../../docs/leonardo.md) demonstrates driven closed loops, linkage dynamics, a parametric skeleton, structural frame cuts and flexible rigging. [Vinci](../../Examples/README.md#277-vinci-rocker) demonstrates inverse linkage design. Use [the MCP exercise](../../docs/mcp.md#drive-leonardo-through-mcp) to check both workflows on disposable documents.

## v0.23.0 · Surface and shape design

[Portofino](../../docs/portofino.md) combines linked beam dimensions, NURBS panels, sculpted upholstery and a bounded search over real wall solids. [Seabird](../../docs/professional-surfaces.md) exercises independent sheets and associative rim continuity. [Levante](../../docs/sculpt.md) demonstrates subdivision and deformation. [Brezza](../../docs/reverse-engineering.md) fits and measures an editable panel against a reference mesh.

Run the four native exercises in `Scripts/verify-{portofino,seabird,sculpt,scan}.py` with the Debug executable using the project scratch wrapper. Check the full and spatial [MCP catalogs](../../docs/mcp.md#fair-a-deck-through-mcp), including preview, revision checks, rebuild and reopen. Keep the current Leonardo film as the project hero.

## v0.24.0 · Precision engineering

The [Astronomical Regulator](../../docs/astronomical-regulator.md) exercises stepped motion, oscillation, Gregorian registers, two configurations and six Studio views. Use [the precision exercises](../../Examples/README.md#precision-exercises) to check the other modeling changes. Compare linked profiles after refreshing the source, check both surface rims after reopening, and verify a STEP bore edit against an unchanged neighbor.

Run the integrated Xcode suite, then use the project scratch wrapper with the release executable for the MCP harness and the seven native scripts named `Scripts/verify-{context,full-round,seabird,recognition,table,structural,regulator}.py`. Verify the packaged gallery has 282 models and the full MCP catalog exposes 252 tools. Treat thermal and modal results as mesh-dependent estimates.

## v0.25.0 · Project engineering

Use the [Universal Dividing Head](../../docs/project-engineering.md) to verify 37 unique stops, wrap, tilt, quill travel and a 20 mm spindle extension through a save and reopen. Check the [project workflow](../../docs/mcp.md#review-a-project-with-mcp) on Imperial, including rollback, a stale source, a damaged checkpoint and a linked stack drill. Chertan and Kraz should reject a 76 mm pitch circle and accept 77.8 mm.

Run the integrated suite, the full MCP harness and the six native scripts named `Scripts/verify-{project,dividing-head,assembly-context,reference-repair,sketch-definition,rotor}.py` against disposable copies. Verify 283 examples in the signed bundle, 254 tools in the full catalog and the printable guide’s 44 chapter links.
