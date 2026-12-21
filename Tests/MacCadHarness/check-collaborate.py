"""Offscreen, disposable stdio exercise. Run with the Debug executable."""
import json
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Scripts"))
from maccad_mcp import Client, DEFAULT_APP, decode_png, expect_error, isolated_env, resolve_executable, step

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
    mark = human("mark", kind="tap", points=[[0.5, 0.5]])
    body = mark["targets"][0]["bodyID"]
    send = dict(pinID=mark["pinID"], text="Turn this brass", operationID="finish")
    request = call("request_from_selection", **send)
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


if __name__ == "__main__":
    executable = resolve_executable(sys.argv[1] if len(sys.argv) > 1 else DEFAULT_APP)
    with tempfile.TemporaryDirectory() as home:
        env = isolated_env(Path(home))
        env["MACCAD_TEST_COLLABORATION"] = "1"
        with Listener(executable, sys.stderr, "--mcp-mode", "collaborate", env=env, timeout=90) as peer:
            exercise(peer)
