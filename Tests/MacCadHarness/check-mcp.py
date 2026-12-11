"""Exercise the MacCad app across the actual MCP stdio transport."""

import json
import math
import os
from pathlib import Path
import selectors
import subprocess
import sys
from uuid import uuid4
from xml.etree import ElementTree


class Client:
    def __init__(self, executable, log):
        self.process = subprocess.Popen(
            [executable, "--mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log
        )
        self.sequence = 0
        self.ready = selectors.DefaultSelector()
        self.ready.register(self.process.stdout, selectors.EVENT_READ)

    def send(self, message):
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", **message}).encode() + b"\n")
        self.process.stdin.flush()

    def receive(self):
        if not self.ready.select(timeout=60):
            raise TimeoutError("MacCad did not return an MCP response")
        return json.loads(self.process.stdout.readline())

    def request(self, method, **params):
        self.sequence += 1
        self.send({"method": method, "id": self.sequence, "params": params})
        response = self.receive()
        assert response["id"] == self.sequence, response
        return response

    def call(self, tool_name, *, error=False, **arguments):
        response = self.request("tools/call", name="maccad_" + tool_name, arguments=arguments)
        result = response["result"]
        assert bool(result.get("isError", False)) == error, response
        return result["content"][0]["text"] if error else result["structuredContent"]

    def close(self):
        self.process.stdin.close()
        try:
            assert self.process.wait(timeout=15) == 0
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
            raise
        finally:
            self.ready.close()
            self.process.stdout.close()


def check(client, scratch):
    client.process.stdin.write(b"{broken json}\n")
    client.process.stdin.flush()
    assert client.receive()["error"]["code"] == -32700
    assert client.request("tools/list")["error"]["code"] == -32002
    initialized = client.request("initialize", protocolVersion="2025-11-25",
                                 capabilities={}, clientInfo={"name": "MacCad harness", "version": "1"})
    assert initialized["result"]["protocolVersion"] == "2025-11-25"
    client.send({"method": "notifications/initialized"})
    tools = client.request("tools/list")["result"]["tools"]
    assert any(tool["name"] == "maccad_edit_feature" for tool in tools)
    assert client.call("list_documents") == {"documents": []}

    new = client.call("new_document")
    document = new["id"]
    profile = client.call("create_sketch", document=document, revision=0, plane="XY",
                          shape="rectangle", width=30, height=20)
    sketch = profile["feature"]["id"]
    params = client.call("set_parameters", document=document, revision=profile["revision"],
                         parameters=[{"name": "height", "kind": "length", "formula": {"text": "10 mm", "lengthUnit": "mm"}}])
    assert "revision" in client.call("extrude", error=True, document=document, revision=0, sketch=sketch, distance=10)
    preview = client.call("extrude", document=document, revision=params["revision"], sketch=sketch, distance=10, preview=True)
    assert preview["preview"] and math.isclose(preview["bodies"][0]["volumeMM3"], 6000)
    assert not client.call("get_model", document=document)["document"]["bodies"]
    extrusion = client.call("extrude", document=document, revision=params["revision"], sketch=sketch,
                            distance=10, distanceFormula="height")
    (body,) = extrusion["bodies"]
    assert math.isclose(body["volumeMM3"], 6000)
    body_id = body["id"]
    updated = client.call("set_parameters", document=document, revision=extrusion["revision"],
                          parameters=[{"name": "height", "kind": "length", "formula": {"text": "12 mm", "lengthUnit": "mm"}}])
    assert math.isclose(updated["bodies"][0]["volumeMM3"], 7200)

    topo = client.call("get_topology", document=document, body=body_id, kind="face", limit=2)
    assert topo["total"] == 6 and len(topo["items"]) == 2
    all_faces = client.call("get_topology", document=document, body=body_id, kind="face")["items"]
    (reference,) = [face["reference"] for face in all_faces if face.get("extrusionCap") == "end"]
    face = client.call("measure", document=document, kind="area", body=body_id, reference=reference)
    assert face["areaMM2"] > 0
    selected = client.call("select", document=document, body=body_id)
    assert selected["selectedBody"] == body_id
    client.call("set_view", document=document, orientation="Top", projection="Orthographic", blueprintSplit=.5,
                section={"axis": "z", "offset": 5}, fit="all")
    client.call("set_view", document=document, section=None)

    # A general modeling command uses the same native Feature record as the UI.
    shell = client.call("edit_feature", document=document, revision=updated["revision"], action="append",
                        feature={"type": "shell", "name": "Open-top shell",
                                 "inputs": [{"role": "target", "kind": "body",
                                             "bodyId": body_id, "featureId": body["featureID"]},
                                            {"role": "support", "kind": "subshape", "subshapeType": "face",
                                             "bodyId": body_id, "featureId": body["featureID"],
                                             "provenanceKey": reference}],
                                 "parameters": {"thickness": 2}})
    assert shell["bodies"][0]["volumeMM3"] < 7200
    undone = client.call("history", document=document, revision=shell["revision"], action="undo")
    assert math.isclose(undone["bodies"][0]["volumeMM3"], 7200)
    redone = client.call("history", document=document, revision=undone["revision"], action="redo")
    assert math.isclose(redone["bodies"][0]["volumeMM3"], shell["bodies"][0]["volumeMM3"])
    assert client.call("get_model", document=document)["featureStates"][-1]["state"] == "Valid"

    model_path = scratch / "MCP Enclosure.maccad"
    client.call("save_document", document=document, path=str(model_path))
    client.call("close_document", document=document)
    reopened = client.call("open_document", path=str(model_path))
    assert math.isclose(reopened["bodies"][0]["volumeMM3"], shell["bodies"][0]["volumeMM3"])
    step = scratch / "MCP Enclosure.step"
    client.call("export_model", document=reopened["id"], path=str(step), format="step")
    contents = step.read_bytes()
    assert contents.startswith(b"ISO-10303-21;")
    client.call("export_model", error=True, document=reopened["id"], path=str(step), format="step")
    assert step.read_bytes() == contents
    pdf_path = scratch / "MCP Drawing.pdf"
    client.call("shop_drawing", document=reopened["id"], body=body_id, action="export", path=str(pdf_path))
    assert pdf_path.read_bytes().startswith(b"%PDF-")
    client.call("close_document", document=reopened["id"])

    imported = client.call("new_document")
    imported = client.call("import_step", document=imported["id"], revision=0, path=str(step))
    assert len(imported["bodies"]) == 1
    client.call("save_document", document=imported["id"], path=str(scratch / "MCP Import.maccad"))
    client.call("close_document", document=imported["id"])

    threaded = check_thread(client, scratch)
    client.call("close_document", document=threaded)
    check_pocket(client, scratch)
    assert client.call("list_documents") == {"documents": []}


def check_thread(client, scratch):
    document = client.call("new_document")["id"]
    profile = client.call("create_sketch", document=document, revision=0, plane="XY", shape="circle", radius=5)
    stock = client.call("extrude", document=document, revision=profile["revision"], sketch=profile["feature"]["id"], distance=6)
    (body,) = stock["bodies"]
    faces = client.call("get_topology", document=document, body=body["id"], kind="face")["items"]
    edges = client.call("get_topology", document=document, body=body["id"], kind="edge")["items"]
    (wall,) = [face["reference"] for face in faces if face["surface"] == "cylinder"]
    (rim,) = [edge["reference"] for edge in edges if edge["curve"] == "circle" and abs(edge["centerMM"][2]) < 1e-7]
    version = {"bodyId": body["id"], "featureId": body["featureID"]}
    result = client.call("edit_feature", document=document, revision=stock["revision"], action="append",
                         feature={"type": "thread", "name": "M10 × 1.5 thread",
                                  "inputs": [{"role": "target", "kind": "body", **version},
                                             {"role": "support", "kind": "subshape", "subshapeType": "face",
                                              "provenanceKey": wall, **version},
                                             {"role": "edge", "kind": "subshape", "subshapeType": "edge",
                                              "provenanceKey": rim, **version}],
                                  "parameters": {"nominalDiameter": 10, "pitch": 1.5, "length": 6}})
    assert math.isclose(result["bodies"][0]["volumeMM3"], math.pi * 25 * 6 - 83.9075640312, abs_tol=.02)
    client.call("save_document", document=document, path=str(scratch / "MCP Thread.maccad"))
    pdf_path = scratch / "MCP Thread Drawing.pdf"
    drawing = {"document": document, "body": body["id"], "action": "export", "path": str(pdf_path),
               "settings": {"bodyId": body["id"], "sectionFraction": 0.5, "paperSize": "Tabloid",
                            "hiddenEdges": True, "isometricView": True}}
    exported = client.call("shop_drawing", **drawing)
    assert exported == {"path": str(pdf_path), "revision": result["revision"]}
    contents = pdf_path.read_bytes()
    assert contents.startswith(b"%PDF-") and contents.rstrip().endswith(b"%%EOF")
    client.call("shop_drawing", error=True, **drawing)
    assert pdf_path.read_bytes() == contents
    return document


def create_pocket_part(client):
    document = client.call("new_document")["id"]
    base = client.call("create_sketch", document=document, revision=0, plane="XY", shape="rectangle", width=80, height=60)
    named = client.call("set_parameters", document=document, revision=base["revision"],
                        parameters=[{"name": "pocket_depth", "kind": "length",
                                     "formula": {"text": "8 mm", "lengthUnit": "mm"}}])
    stock = client.call("extrude", document=document, revision=named["revision"], sketch=base["feature"]["id"],
                        distance=20, name="Stock")
    (body,) = stock["bodies"]
    faces = client.call("get_topology", document=document, body=body["id"], kind="face")["items"]
    (top,) = [face["reference"] for face in faces if face.get("extrusionCap") == "end"]
    temporary = client.call("create_sketch", document=document, revision=stock["revision"], plane="XY", shape="rectangle",
                            origin=[18, 16], width=32, height=20, name="Pocket outline")
    feature = temporary["feature"]
    feature["inputs"] = [{"role": "support", "kind": "subshape", "subshapeType": "face", "provenanceKey": top,
                          "bodyId": body["id"], "featureId": body["featureID"]}]
    feature["parameters"]["frame"]["origin"] = [0, 0, 20]
    supported = client.call("edit_feature", document=document, revision=temporary["revision"], action="replace",
                            featureID=feature["id"], feature=feature)
    cut = client.call("extrude", document=document, revision=supported["revision"], sketch=feature["id"], distance=8,
                      direction="reverse", mode="cut", target=body["id"], distanceFormula="pocket_depth",
                      name="Mounting recess")
    assert math.isclose(cut["bodies"][0]["volumeMM3"], 90880)
    return document, body["id"], cut, feature["parameters"]["entities"][0]["id"]


def check_pocket(client, scratch):
    document, body, cut, edge = create_pocket_part(client)
    cut_id = cut["feature"]["id"]
    dimensions = [
        {"id": str(uuid4()), "view": "top", "kind": "width", "cutId": cut_id, "edgeId": edge},
        {"id": str(uuid4()), "view": "front", "kind": "depth", "cutId": cut_id},
    ]
    settings = {"bodyId": body, "sectionFraction": 0.5, "pocketDimensions": dimensions}
    saved = client.call("shop_drawing", document=document, body=body, action="saveLayout",
                        revision=cut["revision"], settings=settings)
    assert saved["settings"]["pocketDimensions"] == dimensions
    requests = []
    for extension in ("pdf", "svg", "dxf"):
        output = scratch / f"MCP Pocket Drawing.{extension}"
        request = {"document": document, "body": body, "action": "export", "path": str(output)}
        client.call("shop_drawing", **request)
        requests.append((request, output, output.read_bytes()))
    assert requests[0][2].startswith(b"%PDF-")
    svg = ElementTree.fromstring(requests[1][2])
    assert svg.get("width") == "420mm"
    assert any("PD2" in (element.text or "") for element in svg.iter("{http://www.w3.org/2000/svg}text"))
    dxf = requests[2][2].replace(b"\r\n", b"\n")
    assert b"$INSUNITS\n70\n4" in dxf and b"PD2" in dxf
    suppressed = client.call("edit_feature", document=document, revision=saved["revision"],
                             action="suppress", featureID=cut_id)
    for request, output, exported in requests:
        issue = client.call("shop_drawing", error=True, overwrite=True, **request)
        assert "PD1" in issue and "PD2" in issue, issue
        assert output.read_bytes() == exported
    restored = client.call("history", document=document, revision=suppressed["revision"], action="undo")
    for request, _, _ in requests:
        client.call("shop_drawing", overwrite=True, **request)
    assert client.call("get_model", document=document)["manifest"]["shopDrawings"][0]["pocketDimensions"] == dimensions
    assert restored["revision"] > saved["revision"]
    client.call("save_document", document=document, path=str(scratch / "MCP Pocket.maccad"))
    client.call("close_document", document=document)


if __name__ == "__main__":
    executable = Path(sys.argv[1]).resolve()
    scratch = Path(os.environ["TMPDIR"])
    log_path = scratch / "mcp-app.log"
    with log_path.open("wb") as log:
        client = Client(executable, log)
        try:
            check(client, scratch)
            client.close()
        except BaseException:
            if client.process.poll() is None:
                client.process.kill()
            client.process.wait()
            print(log_path.read_text(errors="replace")[-4000:], file=sys.stderr)
            raise
    print("MacCad MCP verified: model, topology, history, viewport, threading, pocket dimensions, native save, STEP, PDF, SVG and DXF")
