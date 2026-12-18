#!/usr/bin/env python3
"""Branch two Janus key widths, replay one, test both, merge a passing change into a disposable model."""
import json
import shutil
import sys
import uuid

from maccad_mcp import DocSession, EXAMPLES, formula, step, temp_client


def exercise(client, folder):
    example = EXAMPLES / "230 Janus Captive Slide.maccad"
    # Use a unique document identity so the temporary copy never shares the example's history.
    package = shutil.copytree(example, folder / example.name)
    manifest_path = package / "manifest.json"
    data = json.loads(manifest_path.read_text())
    data["documentId"] = str(uuid.uuid4())
    manifest_path.write_text(json.dumps(data))

    records = []
    with DocSession.open(client, package, compact=True) as s:
        try:
            base = s.edit("capture_snapshot", name="Original Janus")["snapshotID"]
            records.append(base)
            for size in ("14.3", "14.4"):
                plan = s.preview("edit_parameter", timeout=110, interval=0.15, action="set",
                                 name="key_width", formula=formula(size + " mm"))
                saved = s.edit("capture_snapshot", name="Key " + size, planId=plan["planId"], parentID=base,
                               rationale="Compare key retention with removal at both tolerance limits.", saveReplay=True)
                records.append(saved["snapshotID"])
                s.cancel(plan)
            _, good, bad = records
            report = s.edit("list_snapshots", regression=True, snapshotIDs=[good, bad])
            verdicts = {item["snapshotID"]: item["regression"]["passed"] for item in report["snapshots"]}
            if verdicts != {good: True, bad: False} or not report["current"]["passed"]:
                raise ValueError(report)
            print("14.3 mm passed. 14.4 mm failed.", flush=True)
            steps = s.edit("compare_snapshot", snapshotID=good, includeReplay=True)["replay"]
            with DocSession(client, s.edit("restore_snapshot_copy", snapshotID=steps["parentID"])) as copy:
                handle = copy.preview("preview_plan", timeout=110, interval=0.15, steps=steps["steps"])
                check_res = copy.edit("verify_design", planId=handle["planId"], requirements="saved")
                if not check_res["passed"]:
                    raise ValueError(check_res)
                copy.cancel(handle)
                copy.save(folder / "Replay.maccad")
            print("Replay on an independent copy passed.", flush=True)
            s.preview("merge_snapshot", "failed", timeout=110, interval=0.15, snapshotID=bad)
            body = s.call("design_brief", query="Keeper pin")["items"][0]["id"]
            s.run("preview_plan", timeout=110, interval=0.15, steps=[step("set_body", body=body, appearance="turnedBrass")])
            merge = s.preview("merge_snapshot", timeout=110, interval=0.15, snapshotID=good)
            s.apply(merge, requirements="saved")
            after = s.manifest()
            pin = next(item for item in after["bodies"] if item["id"] == body)
            key = next(item for item in after["parameters"] if item["name"] == "key_width")
            if pin["appearance"] != "turnedBrass" or key["formula"]["text"] != "14.3 mm":
                raise ValueError("The merge did not keep both changes.")
            print("Merged 14.3 mm and kept the local pin finish.", flush=True)
        finally:
            for snapshot in reversed(records):
                s.edit("delete_snapshot", snapshotID=snapshot, confirm=True)
            s.save()


if __name__ == "__main__":
    with temp_client(sys.argv[1], name="Janus design branches", timeout=300) as (host, temp):
        exercise(host, temp)
