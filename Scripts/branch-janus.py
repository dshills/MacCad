#!/usr/bin/env python3
"""Branch two Janus key widths, replay one, test both, merge a passing change into a disposable model."""
from pathlib import Path
import json
import shutil
import uuid
import sys
import tempfile
import time

from maccad_mcp import Client


def wait(client, doc, plan, expected="ready"):
    deadline = time.monotonic() + 110
    while time.monotonic() < deadline:
        status = client.call("plan_status", document=doc)
        if plan["planId"] != status["planId"]:
            raise ValueError("The proposed change was replaced.")
        if status["status"] != "preparing":
            if status["status"] != expected:
                raise ValueError(status)
            return status["planId"]
        time.sleep(.15)
    raise TimeoutError("Waiting for plan")


def exercise(client, folder):
    example = Path(__file__).resolve().parents[1] / "Examples/230 Janus Captive Slide.maccad"
    # Use a unique document identity so the temporary copy never shares the example's history.
    package = shutil.copytree(example, folder / example.name)
    path = package / "manifest.json"
    data = json.loads(path.read_text())
    data["documentId"] = str(uuid.uuid4())
    path.write_text(json.dumps(data))
    start = client.call("open_document", path=str(package), compact=True)
    doc = start["id"]

    def call(command, **args):
        return client.call(command, document=doc, **args)

    revision = start["revision"]
    records = []
    try:
        base = call("capture_snapshot", name="Original Janus", revision=revision)["snapshotID"]
        records.append(base)
        for size in ("14.3", "14.4"):
            proposed = call("edit_parameter", revision=revision, action="set", name="key_width",
                            formula={"text": size + " mm", "lengthUnit": "mm"})
            plan = wait(client, doc, proposed)
            saved = call("capture_snapshot", name="Key " + size, planId=plan, parentID=base, revision=revision,
                         rationale="Compare key retention with removal at both tolerance limits.", saveReplay=True)
            records.append(saved["snapshotID"])
            call("cancel_plan", planId=plan)
        _, good, bad = records
        report = call("list_snapshots", regression=True, snapshotIDs=[good, bad], revision=revision)
        verdicts = {item["snapshotID"]: item["regression"]["passed"] for item in report["snapshots"]}
        if verdicts != {good: True, bad: False} or not report["current"]["passed"]:
            raise ValueError(report)
        print("14.3 mm passed. 14.4 mm failed.", flush=True)
        steps = call("compare_snapshot", revision=revision, snapshotID=good, includeReplay=True)["replay"]
        copy = call("restore_snapshot_copy", revision=revision, snapshotID=steps["parentID"])
        replay = client.call("preview_plan", document=copy["id"], revision=copy["revision"], steps=steps["steps"])
        handle = wait(client, copy["id"], replay)
        check = client.call("verify_design", document=copy["id"], revision=copy["revision"],
                            planId=handle, requirements="saved")
        if not check["passed"]:
            raise ValueError(check)
        client.call("cancel_plan", document=copy["id"], planId=handle)
        client.call("save_document", document=copy["id"], path=str(folder / "Replay.maccad"))
        client.call("close_document", document=copy["id"])
        print("Replay on an independent copy passed.", flush=True)
        wait(client, doc, call("merge_snapshot", snapshotID=bad, revision=revision), "failed")
        body = call("design_brief", query="Keeper pin")["items"][0]["id"]
        step = dict(command="maccad_set_body", arguments=dict(body=body, appearance="turnedBrass"))
        local = wait(client, doc, call("preview_plan", revision=revision, steps=[step]))
        revision = call("apply_plan", planId=local)["revision"]
        merge = wait(client, doc, call("merge_snapshot", snapshotID=good, revision=revision))
        revision = call("apply_plan", planId=merge, requirements="saved")["revision"]
        after = call("get_model")["manifest"]
        pin = next(item for item in after["bodies"] if item["id"] == body)
        key = next(item for item in after["parameters"] if item["name"] == "key_width")
        if pin["appearance"] != "turnedBrass" or key["formula"]["text"] != "14.3 mm":
            raise ValueError("The merge did not keep both changes.")
        print("Merged 14.3 mm and kept the local pin finish.", flush=True)
    finally:
        for snapshot in reversed(records):
            call("delete_snapshot", snapshotID=snapshot, revision=revision, confirm=True)
        call("save_document")
        call("close_document")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp, Client(sys.argv[1], sys.stderr, timeout=300) as host:
        host.initialize("Janus design branches")
        exercise(host, Path(temp))
