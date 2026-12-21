"""Offscreen, disposable stdio exercise. Run with the Debug executable."""
import json
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Scripts"))
from maccad_mcp import Client, DEFAULT_APP, DocSession, find_example, decode_png, expect_error, isolated_env, resolve_executable, step

URI = "maccad://collaborate/requests"


class Listener(Client):
    notices = 0

    def receive(self):
        while True:
            message = super().receive()
            if message.get("method") != "notifications/resources/updated":
                return message
            assert message["params"] == {"uri": URI}
            self.notices += 1


def exercise(client):
    client.initialize("MacCad-Collaborate")
    tools = client.tool_names()
    assert {"maccad_list_requests", "maccad_test_collaboration", "maccad_propose_for_request"} <= tools
    doc = client.call("new_document", template="Parametric Box")["id"]

    def call(name, **kwargs):
        return client.call(name, document=doc, **kwargs)

    def human(action, **kwargs):
        return call("test_collaboration", action=action, **kwargs)

    initial = call("list_requests")
    assert initial["permission"] == "review" and not initial["requests"]
    revision = initial["revision"]
    area = human("mark", kind="circle", points=[[0, 0], [1, 0], [1, 1], [0, 1]])
    assert not call("live_preview", action="status")["markRead"]
    context = client.call_with_content("get_pointer", document=doc, includeImage=True)
    decode_png(context, strict=True)
    assert call("live_preview", action="status")["markRead"]
    region = context["structuredContent"]
    assert region["state"] == "area" and "pinID" not in region and not region["targets"]
    assert region["areaID"] == area["areaID"] and region["candidateNames"]
    assert region["marks"][0]["kind"] == "circle" and not call("list_requests")["pointerIDs"]
    expect_error(lambda: call("request_from_selection", pinID=region["areaID"], text="Change everything", operationID="no"))
    suggest = dict(action="suggest", areaID=region["areaID"], candidate=1)
    reply = client.call_with_content("live_preview", document=doc, includeImage=True, **suggest)
    decode_png(reply, strict=True)
    hint = reply["structuredContent"]
    assert hint["suggestedCandidate"] == 1 and hint["targets"] == [] and "pinID" not in hint
    assert not call("list_requests")["pointerIDs"]
    mark = human("mark", kind="tap", points=[[0.5, 0.5]])
    expect_error(lambda: call("live_preview", **suggest))
    pointer = client.call_with_content("get_pointer", document=doc, includeImage=True)
    decode_png(pointer, strict=True)
    reading = pointer["structuredContent"]
    assert reading["pinID"] == mark["pinID"] and reading["targets"] == mark["targets"]
    assert reading["state"] == "pointing" and reading["pendingRequests"] == 0
    assert len(reading["targets"][0]["bodySizeMM"]) == 3
    body = mark["targets"][0]["bodyID"]
    send = dict(pinID=mark["pinID"], text="Turn this brass", operationID="finish")
    request = call("request_from_selection", **send)
    assert call("get_pointer")["state"] == "empty"
    assert request["state"] == "queued" and request["pendingRequests"] == 1
    assert request == call("request_from_selection", **send)
    expect_error(lambda: call("request_from_selection", **dict(send, text="Different")))
    request_id = request["requestID"]
    response = client.call_with_content("get_request", document=doc, requestID=request_id, includeImage=True)
    decode_png(response, strict=True)
    assert json.loads(response["content"][0]["text"]) == response["structuredContent"]
    assert call("list_requests", after=request["cursor"])["requests"] == []
    assert client.notices == 0
    print("Tools only: frozen pin, delayed delivery, retry, cursor and annotated image passed")
    assert client.request("resources/subscribe", uri=URI)["result"] == {}
    ack = call("acknowledge_request", requestID=request_id)
    assert ack["state"] == "seen" and ack["pendingRequests"] == 0
    assert call("acknowledge_request", requestID=request_id) == ack
    snapshot = client.request("resources/read", uri=URI)["result"]["contents"][0]
    assert json.loads(snapshot["text"])["documents"][0]["cursor"] == ack["cursor"]
    assert client.notices > 0
    assert client.request("resources/unsubscribe", uri=URI)["result"] == {}
    notices = client.notices
    brass = step("set_body", body=body, appearance="turnedBrass")
    edit = dict(revision=revision, steps=[brass])
    proposal = dict(**edit, requestID=request_id, operationID="preview")
    expect_error(lambda: call("set_body", revision=revision, **brass["arguments"]), "Direct")
    expect_error(lambda: call("preview_plan", **edit), "Direct")
    expect_error(lambda: call("run_autonomous", **edit))
    human("grant", permission="observe")
    expect_error(lambda: call("propose_for_request", **proposal))
    human("grant", permission="review")
    prepared = call("propose_for_request", **proposal)
    assert prepared["state"] == "proposed"
    assert call("propose_for_request", **proposal) == prepared
    for side in ("before", "after"):
        assert call("live_preview", action=side)["view"] == side
    expect_error(lambda: call("apply_plan", planId=prepared["proposalID"]), "designer")
    human("pause")
    assert call("list_requests")["paused"]
    expect_error(lambda: human("accept", proposalID=prepared["proposalID"]))
    human("resume")
    expect_error(lambda: human("accept", proposalID=prepared["proposalID"]))
    fresh = call("propose_for_request", **dict(proposal, operationID="fresh"))
    assert fresh["proposalID"] != prepared["proposalID"]
    changed = human("accept", proposalID=fresh["proposalID"])
    assert changed["revision"] != revision and changed["canUndo"]
    assert call("get_request", requestID=request_id)["state"] == "accepted"
    expect_error(lambda: human("accept", proposalID=fresh["proposalID"]))
    human("undo")
    print("Notifications, Observe, Review, blocked bypasses, pause, fresh approval and undo passed")
    pin = human("mark", kind="tap", points=[[0.5, 0.5]])
    human("pause")
    question = call("request_from_selection", pinID=pin["pinID"], text="Which part?", operationID="question")
    qid = question["requestID"]
    call("acknowledge_request", requestID=qid)
    answer = call("reply_to_request", requestID=qid, text="The box.", operationID="answer")
    assert answer["state"] == "replied" and answer["paused"]
    human("resume")
    human("grant", permission="autonomous", bodies=[body], operations=["set_body"])
    current = call("list_requests")["revision"]
    result = call("run_autonomous", revision=current, steps=[brass])
    assert result["bodyIDs"] == [body] and result["revision"] != current
    assert client.notices == notices
    print("Paused question, unsubscription and scoped autonomous change passed")



def clock(client, directory):
    """Exercise the client-speech path on the same chapter ring as the native demo."""
    clock = DocSession.open_copy(client, find_example("295"), directory)
    initial = clock.manifest()["bodies"]
    ring = next(body for body in initial if body["name"] == "Chapter ring 5")
    clock.call("test_collaboration", action="view", view="Chapter")
    revision = clock.call("get_pointer")["revision"]
    focus = dict(bodies=[ring["id"]], revision=revision)
    expect_error(lambda: clock.call("live_preview", action="focus", **dict(focus, revision=revision+1)))
    tagged = clock.call_with_content("live_preview", action="highlight", includeImage=True, **focus)
    decode_png(tagged, strict=True)
    cue = tagged["structuredContent"]
    assert cue["names"] == [ring["name"]] and cue["pointer"] == "empty" and not cue["canRestore"]
    cue = clock.call("live_preview", action="focus", **focus)
    assert cue["canRestore"] and cue["bodies"] == [ring["id"]]
    assert not clock.call("live_preview", action="restore", animated=False)["bodies"]
    assert clock.manifest()["bodies"] == initial
    print("Live Preview: highlight, animated focus, restore and stale revision checks passed")
    view = clock.call("request_for_view", text="make the lighting cooler", operationID="cool-view")
    assert view["scope"] == "view" and not view["targets"]
    rid = view["requestID"]
    clock.call("acknowledge_request", requestID=rid)
    clock.call("request_progress", requestID=rid, text="Checking the original Studio light")
    grade = clock.call("propose_for_request", requestID=rid, revision=view["revision"],
                       operationID="cooler", warmth=-40, exposureEV=0.1)
    assert grade["state"] == "proposed"
    live = clock.call("get_pointer")
    assert clock.call("live_preview", action="before")["view"] == "before"
    assert clock.call("get_pointer")["liveLight"]["warmth"] == 0
    assert clock.call("live_preview", action="after")["view"] == "after"
    assert live["studio"] and live["liveLight"]["warmth"] == -40
    clock.call("test_collaboration", action="dismiss", requestID=rid)
    assert clock.call("get_pointer")["liveLight"]["warmth"] == 0
    print("View-only Studio proposal, progress, and reversible color adjustment passed")
    # Locate the visible band below XII across different viewport aspect ratios.
    for y in (0.1003, 0.12, 0.14, 0.16, 0.18, 0.20, 0.22, 0.24, 0.26, 0.28, 0.30):
        pin = clock.call("test_collaboration", action="mark", points=[[0.505, y]])
        if pin.get("targets") and pin["targets"][0]["name"] == ring["name"]:
            break
    else:
        raise AssertionError("Chapter ring 5 was not visible at the top of the Chapter view")
    pin = clock.call("get_pointer")
    assert pin["targets"][0]["name"] == "Chapter ring 5"
    target = pin["targets"][0]["bodyID"]
    clock.call("test_collaboration", action="view", view="Breguet")
    instruction = dict(pinID=pin["pinID"], operationID="dial", text="Turn this ring brass.")
    request = clock.call("request_from_selection", **instruction)
    assert request["frame"] == pin["frame"] and request["targets"] == pin["targets"]
    assert len(initial) == 955
    rid = request["requestID"]
    clock.call("acknowledge_request", requestID=rid)
    brass = step("set_body", body=target, appearance="turnedBrass")
    preview = clock.call("propose_for_request", requestID=rid, revision=request["revision"],
                         steps=[brass], operationID="ring-preview")
    assert clock.manifest()["bodies"] == initial
    clock.call("test_collaboration", action="accept", proposalID=preview["proposalID"])
    changed = clock.manifest()["bodies"]
    assert len(changed) == len(initial)
    assert [body["name"] for old, body in zip(initial, changed) if body != old] == [ring["name"]]
    assert next(body for body in changed if body["name"] == ring["name"])["appearance"] == "turnedBrass"
    clock.call("test_collaboration", action="undo")
    assert clock.manifest()["bodies"] == initial
    print("Breguet: delayed client instruction after a camera change, isolated finish and undo passed")


def follow(client):
    client.initialize("MacCad-Live-Preview")
    assert "maccad_live_preview" in client.tool_names()
    part = DocSession.new(client, template="Parametric Box")
    body = part.opened["bodies"][0]["id"]
    status = part.call("live_preview", action="status")
    assert status["permission"] == "follow" and status["pointer"] == "empty"
    assert part.call("live_preview", action="fit", orientation="Front", animated=False)["canRestore"]
    part.call("live_preview", action="restore", animated=False)
    plan = part.preview(steps=[step("set_body", body=body, appearance="turnedBrass")])
    for side in ("before", "after"):
        assert part.call("live_preview", action=side)["view"] == side
    part.apply(plan)
    assert part.call("live_preview", action="status")["bodies"] == [body]
    assert part.manifest()["bodies"][0]["appearance"] == "turnedBrass"
    print("Live Preview: passive monitoring, plan comparison, apply and automatic highlight passed")


if __name__ == "__main__":
    executable = resolve_executable(sys.argv[1] if len(sys.argv) > 1 else DEFAULT_APP)
    with tempfile.TemporaryDirectory() as home:
        env = isolated_env(Path(home))
        with Client(executable, sys.stderr, "--mcp-mode", "preview", env=env, timeout=90) as peer:
            follow(peer)
        env["MACCAD_TEST_COLLABORATION"] = "1"
        with Listener(executable, sys.stderr, "--mcp-mode", "preview", "--mcp-review", env=env, timeout=90) as peer:
            exercise(peer)
            clock(peer, Path(home))
