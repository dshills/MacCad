#!/usr/bin/env python3
"""Exercise the native help, examples and tours via MCP in a disposable offscreen session."""
import argparse
import base64
import math
import os
from pathlib import Path
import sys
import tempfile
import time

from maccad_mcp import Client


def illustrated(client, tool, **args):
    result = client.call_with_content(tool, action="read", image=True, **args)
    image = next(block for block in result["content"] if block["type"] == "image")
    assert image["mimeType"] == "image/png"
    assert base64.b64decode(image["data"], validate=True).startswith(b"\x89PNG\r\n\x1a\n")
    return result["structuredContent"]


def close(client, document, directory):
    model = next(doc for doc in client.call("list_documents", compact=True)["documents"] if doc["id"] == document)
    assert model["path"] is None, model
    if model["dirty"]:
        client.call("save_document", document=document, path=str(directory / (document + ".maccad")))
    assert client.call("close_document", document=document)["closed"] == document


def catalog(client, directory):
    preferences = client.call("help", action="preferences")
    assert not preferences["visible"]
    for launch in (not preferences["showOnLaunch"], preferences["showOnLaunch"]):
        assert client.call("help", action="preferences", showOnLaunch=launch)["showOnLaunch"] == launch
    for page in ("welcome", "help", "gallery", "tours"):
        assert client.call("help", action="show", page=page)["visible"]
    assert client.call("examples", action="show", example=273)["visible"]
    assert not client.call("help", action="close")["visible"]
    assert not client.call("help", action="preferences")["visible"]
    results = client.call("help", action="search", query="hollow out a solid")
    assert results["articles"][0]["id"] == "shell", results
    assert illustrated(client, "help", article="shell")["article"]["id"] == "shell"
    assert illustrated(client, "help", article="leonardo")["article"]["example"] == 276
    page = client.call("examples", action="list", limit=2, offset=1)
    assert page["total"] >= 274 and [row["id"] for row in page["examples"]] == [2, 3]
    cars = client.call("examples", action="list", query="grand maranello", tag="Suspension", difficulty="Advanced")
    assert [row["id"] for row in cars["examples"]] == [273]
    car = illustrated(client, "examples", example=273)["example"]
    assert car["bodyCount"] == 895 and "500 N" in car["exercise"]
    path = Path(client.call("examples", action="copy", example=247, directory=str(directory))["path"])
    assert directory.resolve() in path.resolve().parents
    assert {int(f.parent.name.split()[0]) for f in path.parent.glob("*.maccad/manifest.json")} == {245, 246, 247}
    for action in ("open", "teach"):
        result = client.call("examples", action=action, example=2)
        model, status = result["model"], result["status"]
        assert model["activeBodyCount"] == 1 and not model["rebuildIssues"], model
        document = model["id"]
        if action == "teach":
            assert status["exerciseID"] == 2 and "bore_diameter" in status["instruction"], status
            assert not client.call("tour", action="exit", document=document)["status"]["active"]
        else:
            assert not status["active"], status
        assert client.call("help", action="context", document=document)["article"]["id"]
        close(client, document, directory)
    print("Illustrated help, context, gallery, linked project, practice and exercise verified", flush=True)


def guides(client):
    return {tour["id"]: tour for tour in client.call("tour", action="list")["tours"]}


def perform(client, document):
    # A sketch solve, preview or commit may still be running when perform returns.
    deadline = time.monotonic() + 30
    last = None
    while True:
        result = client.call("tour", action="status", document=document)
        status, model = result["status"], result["model"]
        title = status.get("actionTitle")
        if status["complete"] and last:
            return status
        if title and title != last:
            # Finish Sketch, Preview Extrusion and Apply are separate real commands.
            last = title
            client.call("tour", action="perform", document=document, revision=model["revision"])
        if time.monotonic() >= deadline:
            raise TimeoutError(f"Waiting for a tour command after {last}: {result}")
        time.sleep(0.05)


def first_part(client, directory):
    result = client.call("tour", action="start", tour="firstPart")
    document = result["model"]["id"]
    assert result["status"]["step"] == 1 and not result["status"]["complete"]

    def control(action):
        return client.call("tour", action=action, document=document)["status"]

    try:
        client.call("tour", action="perform", document=document, revision=result["model"]["revision"] + 1)
    except RuntimeError as error:
        assert "revision" in str(error).lower(), str(error)
    else:
        raise AssertionError("A stale tour action changed the practice document")
    assert not control("status")["complete"]
    jumped = client.call("tour", action="jump", document=document, step=5)["status"]
    assert jumped["step"] == 5 and jumped["returnStep"] == 1
    assert control("back")["step"] == 1
    status = control("skip")
    assert status["step"] == 2
    assert control("pause")["paused"]
    assert control("resume")["active"]
    assert control("exit")["hidden"]
    assert guides(client)["firstPart"]["savedStep"] == 2
    resumed = client.call("tour", action="resume", tour="firstPart")
    assert resumed["model"]["id"] == document
    status = resumed["status"]
    assert status["step"] == 2 and not status["hidden"]
    assert status["exploring"] and status["suggestedStep"] == 1
    assert control("follow")["step"] == 1
    for step in range(1, 7):
        status = control("status")
        assert status["step"] == step and status["active"], status
        perform(client, document)
        status = control("next")
    assert not status["active"] and guides(client)["firstPart"].get("savedStep") is None
    body, = client.call("get_model", document=document)["document"]["bodies"]
    assert math.isclose(body["volumeMM3"], (60 * 40 - math.pi * 5**2) * 8, rel_tol=1e-5), body
    close(client, document, directory)
    print("Dismiss, resume, finish and save a dimensioned first part verified", flush=True)


def model_tours(client, directory):
    actions = {"denebola": "Recall Open web", "ascari": "Recall Parabolica", "regent": "Recall Feed train",
               "lesmo": "Recall Cascade", "maranello": "Recall Officina", "imperial": "Recall Royal",
               "leonardo": "Recall Stroke", "spindle": "Select Housing"}
    assert set(guides(client)) >= set(actions) | {"firstPart"}
    for name, title in actions.items():
        if name == "denebola":
            result = client.call("examples", action="teach", example=213)
        else:
            result = client.call("tour", action="start", tour=name)
        model, status = result["model"], result["status"]
        assert model["activeBodyCount"] > 0 and not model["rebuildIssues"], model
        document = model["id"]
        assert status["tour"] == name and status["actionTitle"] == title, status
        perform(client, document)
        assert client.call("tour", action="next", document=document)["status"]["step"] == 2
        assert client.call("tour", action="back", document=document)["status"]["step"] == 1
        def explore(step):
            client.call("tour", action="jump", document=document, step=step)
            state = perform(client, document)
            assert state["complete"] and state["step"] == step, state

        if name in ("regent", "imperial"):
            explore(2)
            explore(3)
            client.call("motor", action="close", document=document)
            if name == "imperial":
                for step in (5, 6, 7):
                    explore(step)
        elif name == "leonardo":
            explore(2)
            assert client.call("help", action="context", document=document)["article"]["id"] == "leonardo"
            explore(3)
            paused = client.call("linkage", document=document, revision=model["revision"], play=False)
            assert not paused["playing"] and paused["complete"]
            assert not client.call("tour", action="exit", document=document)["status"]["active"]
            resumed = client.call("tour", action="resume", tour=name)
            assert resumed["model"]["id"] == document and resumed["status"]["step"] == 3
            explore(4)
            inspection = client.call("tour", action="jump", document=document, step=5)["status"]
            assert inspection["useToolsDirectly"] and "maccad_linkage" in inspection["tools"]
            explore(7)
        elif name == "ascari":
            explore(2)
            explore(3)
            client.call("suspension", action="close", document=document, revision=model["revision"])
        elif name == "maranello":
            explore(2)
            explore(3)
        elif name == "spindle":
            explore(2)
        elif name == "lesmo":
            explore(2)
        elif name == "denebola":
            explore(3)
        assert not client.call("tour", action="exit", document=document)["status"]["active"]
        close(client, document, directory)
        print(name, title, "verified", flush=True)


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run verification with Python assertions enabled.")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=os.environ["MACCAD_TEST_SCRATCH"]) as temporary:
        home = Path(temporary).resolve()
        env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), MACCAD_BACKGROUND_TESTS="1")
        with Client(str(args.executable.resolve()), sys.stderr, env=env, timeout=180) as host:
            host.initialize("MacCad Learning")
            tools = {tool["name"] for tool in host.request("tools/list")["result"]["tools"]}
            assert {"maccad_help", "maccad_examples", "maccad_tour"} <= tools
            for name, info in guides(host).items():
                lesson = host.call("tour", action="read", tour=name)
                assert len(lesson["steps"]) == info["total"]
                for step in lesson["steps"]:
                    assert step["tools"] and set(step["tools"]) <= tools, step
            catalog(host, home)
            first_part(host, home)
            model_tours(host, home)
            assert not host.call("list_documents", compact=True)["documents"]
