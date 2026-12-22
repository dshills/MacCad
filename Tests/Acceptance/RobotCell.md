# Volta · Robotics and automation

[Modeling contract](../../specs/requirements/modeling.md) · [Examples 340–346](../../Examples/collections/robotics.md) · [Native walkthrough](../../docs/robot-cell.md) · [MCP](../../docs/mcp.md#rehearse-a-robot-cell)

Build MacCad in Debug. Run the hosted RobotKinematicsTests, RobotRoutingTests, RobotCellTests, RobotPlaybackTests and LearningGalleryTests. With the built app, run the following checks.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/example-catalog.py
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-robot-cell.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad \
  --renders .build/volta42/poses
```

The harness checks the default catalog and thumbnail, then uses the motion catalog to open disposable copies in an isolated host. Confirm the original manifest bytes match after each run.

| Requirement | Expected result |
| --- | --- |
| MOD-97 | Forward evaluation of the inverse solution reaches [635, 0, 540] mm within 0.01 mm. Reject an unreachable point. Distinguish an arm's structural limits from a singular pose. Jog 341 to [220, 120, 210] mm. |
| MOD-98 | Plan all 32 consecutive Volta moves with a 5 mm gap. Expect direct paths. Check a synthetic thin obstacle between output poses, a valid detour and blocked endpoints. Scrub and replay the planned move. |
| MOD-99 | In 343, verify the moving terminal changes the line's path and preserves cut length. The cable clears the drive block by at least 1 mm. A 200 mm cut is too short. Check coincident supports and service warnings in hosted tests. |
| MOD-100 | Add a door input to 341. Preview, save, reject a stale revision, reopen and hold at zero until signaled. Remove the setup and undo. In 342 both fingers travel 16 mm at 1 s. In 346 the door travels 555 mm by 9.8 s. |
| MOD-101 | Verify the SCARA's second nest, 344's 210 mm index and 345's insertion at 4.9 s. Seek 346 backward from inspection through the second grip, seated billet and initial pickup. Compare rendered body transforms with load centers. Closing restores model geometry and revision. |
| MOD-102 | Check 346 at 128 samples with 5 and 10 mm margins. Only the latter reports a shortfall. At 256 samples expect 9 mm minimum proxy clearance, no singular flags and no cable warnings. Inspect the four native exports at 0, 4.2, 10.5 and 20.3 seconds. |

Local Debug verification for build 45 passed all 22 focused tests and all seven MCP exercises. The integrated Xcode run passed 2,199 tests with five opt-in skips and zero failures. It reused the existing compiled Metal library. The shader source was unchanged. This record covers simulated motion using fixed keepouts and link capsules. It does not certify the cell for physical operation.
