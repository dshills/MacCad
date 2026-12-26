#!/usr/bin/env python3
"""MOD-162–167. Exercise two local stdio MCP servers on an isolated copy of Argento II."""
import argparse
from contextlib import contextmanager
import hashlib
import json
from pathlib import Path
import selectors
import shutil
import subprocess
import time

from maccad_mcp import DEFAULT_APP, EXAMPLES, DocSession, check, expect_error, isolated_env, param, temp_client


@contextmanager
def poly_server(executable, root):
    """Use an empty temporary MacPoly project. Never attach to an artist's session."""
    with subprocess.Popen([str(executable), "mcp", "--all-tools"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          env=isolated_env(root), cwd=root) as proc, selectors.DefaultSelector() as ready:
        ready.register(proc.stdout, selectors.EVENT_READ)
        counter = 0

        def rpc(method, **params):
            nonlocal counter
            counter += 1
            req = dict(jsonrpc="2.0", method=method, params=params)
            if method != "notifications/initialized":
                req["id"] = counter
            proc.stdin.write(json.dumps(req).encode() + b"\n")
            proc.stdin.flush()
            if "id" not in req:
                return
            while ready.select(timeout=90):
                line = proc.stdout.readline()
                if not line:
                    raise RuntimeError("MacPoly closed its MCP stream.")
                reply = json.loads(line)
                if "id" not in reply:
                    continue
                check(reply["id"] == counter, "Unexpected MacPoly reply")
                if "error" in reply:
                    raise RuntimeError(reply["error"]["message"])
                return reply["result"]
            raise TimeoutError("No response from MacPoly")

        def call(tool, **args):
            result = rpc("tools/call", name=tool, arguments=args)
            text = result["content"][0]["text"]
            if result.get("isError"):
                raise RuntimeError(text)
            return json.loads(text)

        try:
            rpc("initialize", protocolVersion="2025-03-26", capabilities={},
                clientInfo={"name":"MacCad Live Link", "version":"1"})
            rpc("notifications/initialized")
            call("scene_new", template="empty")
            yield call
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()


def wait_for_link(doc, previous):
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        state = doc.call("macpoly", action="status")
        if state.get("issue"):
            raise RuntimeError(state["issue"])
        if state["current"] and state["linkRevision"] != previous:
            return state
        time.sleep(0.1)
    raise TimeoutError("The link did not follow the document edit")


def part(status, name):
    return next(row for row in status["parts"] if row["name"] == name)


def save_studio(call, doc, path, folder):
    """Preserve both editable documents, the link and a native render from each app."""
    gallery = next(v for v in doc.call("saved_view", action="list")["views"] if v["name"] == "Argento II")
    doc.call("saved_view", action="recall", viewID=gallery["id"])
    doc.call("export_image", subject="studio", resolution="hd", path=str(folder/"MacCad.png"))
    doc.save()
    shutil.copytree(doc.path, folder/"Teal.maccad")
    shutil.copyfile(path, folder/"Teal.cadlink")
    before = call("cad_link_status")
    staged = call("cad_link_studio", view="hero")
    check(staged["revision"] == before["revision"] and staged["parts"] == before["parts"], "Studio changed the linked revision")
    call("scene_save", path=str(folder/"Teal.macpoly"))
    call("scene_new", template="empty")
    call("scene_open", path=str(folder/"Teal.macpoly"))
    restored = call("cad_link_status")
    check(all(restored[key] == before[key] for key in ("linkID", "revision", "parts", "frameCount")),
          "Reopening the studio scene changed the linked camera or motion")
    refreshed = call("cad_link_refresh", path=str(folder/"Teal.cadlink"))
    check(refreshed["revision"] == restored["revision"] and refreshed["parts"] == restored["parts"],
          "The saved scene could not reconnect to the matching link")
    call("render_frame", width=1440, height=960, engine="pathtracer", spp=48, bounces=6,
         denoise=True, outputPath=str(folder/"MacPoly.png"), includeBase64Image=False)
    print("Saved both editable projects and native renders in", folder)


def exercise(doc, call, tmp, evidence):
    def cad(action, **kwargs):
        return doc.edit("macpoly", action=action, **kwargs)

    path, reply = tmp/"Argento.cadlink", tmp/"Review.cadreturn"
    status = cad("status")
    palm = next(row["id"] for row in status["sculptBodies"] if row["name"] == "Palm rest")
    initial = cad("connect", path=str(path), motion=True, sculptBody=palm)
    scene = call("cad_link_load", path=str(path))
    check(len(scene["parts"]) == initial["parts"] == 793 and initial["frames"] == scene["frameCount"] == 97, "Incomplete clip")
    check(scene["revision"] == initial["linkRevision"], "MacPoly read another snapshot")
    deck = part(scene, "Magnesium deck")["id"]
    expect_error(lambda: call("cad_link_sculpt", id=deck, amountMM=1))
    call("cad_link_finish", id=deck, color=[0.14, 0.51, 0.56], metallic=0.67, roughness=0.32)
    call("cad_link_sculpt", id=palm, amountMM=1.5)
    check(part(call("cad_link_status"), "Palm rest")["sculptAmountMM"] == 1.5, "Uniform handle")
    controls = [0.5, 1.0, 2.0, 2.5]
    call("cad_link_sculpt", id=palm, controlsMM=controls)
    call("cad_link_return", path=str(tmp/"Early.cadreturn"))
    print("Linked", initial["parts"], "parts and", initial["frames"], "frames. Fixed deck rejected sculpting.")

    doc.edit("set_parameters", parameters=[param("shade_depth", 8.4)])
    state = wait_for_link(doc, initial["linkRevision"])
    expect_error(lambda: cad("review", path=str(tmp/"Early.cadreturn")), "another link or revision")
    updated = call("cad_link_refresh", path=str(path))
    check(updated["revision"] == state["linkRevision"], "Missed shade change")
    check(part(updated, "Palm rest")["controlsMM"] == controls and part(updated,"Magnesium deck")["finishOverridden"],
          "Local art direction was lost")
    print("Shade extended 6 mm. Rejected stale return. Local grip and deck edits survived refresh.")
    call("cad_link_return", path=str(reply))
    if evidence:
        shutil.copyfile(path, evidence/"Before.cadlink")
        shutil.copyfile(reply, evidence/"Review.cadreturn")
    check(len(json.loads(reply.read_bytes())["edits"]) == 2, "Unedited parts in return")
    revision = doc.revision
    before = doc.manifest()
    review = cad("review", path=str(reply))
    check(doc.revision == revision and doc.manifest() == before, "Review mutated the CAD copy")
    check(review["fit"]["maxMM"] < 0.0001 and review["finishCount"] == 1, "Wrong fit or finish count")
    print("Dry run", review["fit"])
    cad("apply", reviewToken=review["reviewToken"])
    wait_for_link(doc, state["linkRevision"])
    if evidence:
        shutil.copyfile(path, evidence/"Accepted.cadlink")
    accepted = json.loads(path.read_bytes())
    check(accepted["acceptedSHA256"] == hashlib.sha256(reply.read_bytes()).hexdigest(), "Return receipt mismatch")
    check(accepted["acceptedRevision"] == state["linkRevision"], "Receipt refers to the wrong revision")
    applied = doc.manifest()
    check(applied["features"] != before["features"] and applied["bodies"] != before["bodies"], "Lost the edits")
    final = call("cad_link_refresh", path=str(path))
    check(part(final,"Palm rest")["sculptAmountMM"] == 0 and not part(final,"Magnesium deck")["finishOverridden"],
          "Applied adjustments should now be the new baseline")
    check(call("cad_link_status")["revision"] == accepted["revision"], "MacPoly did not accept the new solid")
    cad("disconnect")
    doc.undo()
    undone = doc.manifest()
    check(undone["features"] == before["features"] and undone["bodies"] == before["bodies"], "Return must be a single undo")
    doc.redo()
    doc.reopen(compact=True)
    restored = doc.manifest()
    check(restored["features"] == applied["features"] and restored["bodies"] == applied["bodies"], "Reopen changed the design")
    resumed = cad("resume", path=str(path), sculptBody=palm, motion=True)
    check(resumed["linkID"] == initial["linkID"] and resumed["current"], "Did not resume the same link")
    doc.edit("set_parameters", parameters=[param("shade_depth", 2.4)])
    state = wait_for_link(doc, resumed["linkRevision"])
    poly = call("cad_link_refresh", path=str(path))
    check(poly["revision"] == state["linkRevision"], "Resumed assembly failed to refresh")
    cad("disconnect")
    print("New grip and finish accepted once. Undo, redo, save/reopen, resume and refresh passed.")
    if evidence:
        save_studio(call, doc, path, evidence.resolve())
    else:
        # The final shade edit must be saved on the disposable copy before closing.
        doc.save()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("macpoly", type=Path, help="Path to the Live Link macpoly CLI")
    parser.add_argument("--maccad", type=Path, default=DEFAULT_APP)
    parser.add_argument("--evidence", type=Path, help="New directory for linked projects, snapshots and two studio renders")
    args = parser.parse_args()
    if args.evidence:
        args.evidence.mkdir()
    source = EXAMPLES/"358 Argento II.maccad"
    original = (source/"manifest.json").read_bytes()
    with temp_client(args.maccad, "--mcp-mode", "headless", name="MacPoly", isolate_home=True) as (client, tmp):
        with DocSession.open_copy(client,source,tmp) as doc, poly_server(args.macpoly.resolve(),tmp) as poly:
            exercise(doc,poly,tmp,args.evidence)
    check(original == (source/"manifest.json").read_bytes(), "Source changed")
