# Vettore · Digital Factory

[Modeling contract](../../specs/requirements/modeling.md) · [Guide](../../docs/digital-factory.md) · [Examples 347–353](../../Examples/collections/factory.md)

Run the hosted FactoryStockTests, FactoryProgramTests, FactoryCollisionTests, FactorySessionTests and LearningGalleryTests. To capture the native controls, set the test process environment variable `MACCAD_FACTORY_CAPTURE` to an existing folder. Run the native host on disposable copies.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/example-catalog.py
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-factory.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad \
  --renders .build/factory43
```

The first host checks discovery and a gallery image. The motion host checks that the source manifests are unchanged after every exercise. Inspect the native images for the pocket floor, four open holes, clear bore, threaded lip and gauge position.

| Requirement | Acceptance |
| --- | --- |
| MOD-103 | Rewind a partially milled pocket to a full block. At 96 sectors expect about 45,494.42 mm³ removed on 349 and 116,481.64 mm³ on both 352 and 353. Require identical finished binary STL files from the two barrel programs. Reject open surfaces. |
| MOD-104 | Find the obstacle between clear end poses and reject an incomplete search as unresolved. Check all seven rigs. With the saved allowances 347, 348, 350 and 351 clear. Expect raw stock contact at 0.55 s on 349, around 1.699 s on 352 and 6.459 s on parallel 353. Override 347 with an empty allowance list and verify all three contacts at clamp. |
| MOD-105 | Change a 60 mm billet to 56 mm for 12 mm of jaw travel, and an 80 mm block to 72 mm for 16 mm of vise travel. Reject a 90 mm blank in the 80 mm chuck. Check the gripped world position after the loader transfer. |
| MOD-106 | Verify 67 operations on Vettore. Compare 41.69 s serial with 38.49 s parallel. Confirm continuity at transfer in 350, stop at a missing input, supply it, resume and rewind. Compare cutting progress with the actual axis between unequal station completions. |
| MOD-107 | In 349 deliberately reduce reach, radius and access, and request more material than available. Require all four issue codes. In 351, check all six readings on the 60 mm billet. At 59 mm only the four radial readings fail. |
| MOD-108 | Rank a shorter valid program above the original and keep an infeasible alternative out of first place. Verify preview isolation, edits, stale revision rejection, reopen, clear and undo. Test play, pause, seek, signals, close, contacts, collision, export, inspect, study and compare. |

## Extended sweep

The first cutter contact ends the default sweep. To check the rest of the programmed motion, run the optional extended test. Allow several minutes for exact solid probes.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-factory.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad \
  --models 352 353 --deep
```

For this run only, add the raw billet against each carbide insert, insert nose, boring bar, boring insert and three counterspindle pads to the saved allowances. On Vettore also exclude the three optical probe components against that same billet. These pairs interact with material removed on earlier passes or intentionally contact the stock. All other tool-to-machine checks remain enabled. The command uses a 65,536-probe budget and requires coverage through the end of each cycle.

Check **Lift turn** for the jaw shoulder against the insert and **Park turret** for the boring insert against the ram. These are mid-move regressions that endpoint inspection alone missed. A clear result is scoped to the rigid solids, motion, allowances and clearance requested. It does not check cutting forces, controller behavior or arbitrary deformations.


### Local verification · build 46

The hosted suite passed 2,213 tests with five opt-in checks skipped. After the two geometry corrections, the native MCP walkthrough produced identical 305,584-byte stock STLs for 352 and 353. The extended MCP runs cleared 23.64 s on 352 with 13,597 probes and 38.49 s on 353 with 13,872 probes. They excluded 17 and 20 extra original-stock pairs respectively. The saved programs retain the default first contacts at 1.6988 s and 6.4588 s.
