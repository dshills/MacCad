"""Small synchronous client for MacCad's local MCP server. Python standard library only."""

import base64
from contextlib import contextmanager
import hashlib
import json
import math
import os
from pathlib import Path
import selectors
import shutil
import subprocess
import sys
import tempfile
import time
from uuid import UUID, uuid5

REPO = Path(__file__).resolve().parents[1]
EXAMPLES = REPO / "Examples"
DEFAULT_APP = REPO / ".build/DerivedData/Build/Products/Debug/MacCad.app"
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
PDF_SIGNATURE = b"%PDF-"


def check_joint_rotation(rotation, axis, degrees):
    """Compare MCP world X/Y/Z angles with a signed turn around a joint axis."""
    x, y, z = (angle / 2 for angle in rotation)
    cx, cy, cz = math.cos(x), math.cos(y), math.cos(z)
    sx, sy, sz = math.sin(x), math.sin(y), math.sin(z)
    # Compose qz * qy * qx. The two signs of a unit quaternion are equivalent.
    actual = (sx*cy*cz - cx*sy*sz, cx*sy*cz + sx*cy*sz,
              cx*cy*sz - sx*sy*cz, cx*cy*cz + sx*sy*sz)
    half = math.radians(degrees) / 2
    scale = math.sin(half) / math.hypot(*axis)
    expected = (*[v * scale for v in axis], math.cos(half))
    error = min(math.dist(actual, expected), math.dist(actual, [-v for v in expected]))
    check(error < 1e-10, f"Expected {degrees}° about {axis}, got XYZ angles {rotation}")


def resolve_executable(path):
    path = Path(path).resolve()
    return path / "Contents/MacOS/MacCad" if path.suffix == ".app" else path


def find_example(spec, examples=EXAMPLES):
    path = Path(spec)
    if path.is_dir():
        return path
    examples = Path(examples)
    direct = examples / str(spec)
    if direct.is_dir():
        return direct
    match, = examples.glob(f"{spec} *.maccad")
    return match


def isolated_env(home, *, background=True):
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))
    if background:
        env["MACCAD_BACKGROUND_TESTS"] = "1"
    return env


def canonical_sha256(value):
    raw = json.dumps(value, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()
    return hashlib.sha256(raw).hexdigest()


def decode_png(result, *, strict=False, optional=False):
    image = next((item for item in result["content"]
                  if item.get("type") == "image" or item.get("mimeType") == "image/png"), None)
    if image is None:
        if optional:
            return None
        raise ValueError("Expected a PNG image in MCP response.")
    if strict and image.get("mimeType") != "image/png":
        raise ValueError(f"Expected image/png, got {image.get('mimeType')!r}")
    png = base64.b64decode(image["data"], validate=strict)
    sig = PNG_SIGNATURE if strict else b"\x89PNG"
    if not png.startswith(sig):
        raise ValueError("Invalid PNG image.")
    return png


def near(actual, expected, tolerance=0.001):
    if not math.isclose(actual, expected, abs_tol=tolerance):
        raise AssertionError(f"Expected {expected}, got {actual}")


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def expect_error(fn, contains=None, *, exc_type=RuntimeError, message="Expected error", case_sensitive=True):
    try:
        fn()
    except exc_type as error:
        if contains is not None:
            text = str(error) if case_sensitive else str(error).lower()
            needles = (contains,) if isinstance(contains, str) else tuple(contains)
            if not any((n if case_sensitive else n.lower()) in text for n in needles):
                raise AssertionError(f"Unexpected error: {error}") from error
        return error
    raise AssertionError(message)


def formula(text, unit="mm"):
    return {"text": text, "lengthUnit": unit}


def param(name, value, kind="length", unit="mm"):
    if isinstance(value, str):
        text = value
    elif kind == "length":
        text = f"{value} {unit}"
    elif kind == "angle":
        text = f"{value} deg"
    else:
        text = str(value)
    return {"name": name, "kind": kind, "formula": formula(text, unit)}


def step(command, alias=None, **arguments):
    result = {"command": "maccad_" + command, "arguments": arguments}
    if alias is not None:
        result["as"] = alias
    return result


class Client:
    def __init__(self, executable, log, *options, timeout=60, env=None):
        self.process = subprocess.Popen(
            [executable, "--mcp", *options], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log, env=env
        )
        self.sequence = 0
        self.timeout = timeout
        self.ready = selectors.DefaultSelector()
        self.ready.register(self.process.stdout, selectors.EVENT_READ)

    def initialize(self, name):
        version = "2025-11-25"
        response = self.request("initialize", protocolVersion=version, capabilities={},
                                clientInfo={"name": name, "version": "1"})
        if response.get("result", {}).get("protocolVersion") != version:
            raise RuntimeError("MacCad did not negotiate the expected MCP protocol.")
        self.send({"method": "notifications/initialized"})

    def send(self, message):
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", **message}, allow_nan=False).encode() + b"\n")
        self.process.stdin.flush()

    def receive(self):
        if not self.ready.select(timeout=self.timeout):
            raise TimeoutError("MacCad did not return an MCP response")
        line = self.process.stdout.readline()
        if not line:
            raise RuntimeError("MacCad exited before sending a response.")
        return json.loads(line)

    def request(self, method, **params):
        self.sequence += 1
        self.send({"method": method, "id": self.sequence, "params": params})
        response = self.receive()
        if response.get("id") != self.sequence:
            raise RuntimeError("Unexpected MCP response ID.")
        return response

    def tool_names(self):
        return {tool["name"] for tool in self.request("tools/list")["result"]["tools"]}

    def call_with_content(self, tool_name, **arguments):
        response = self.request("tools/call", name="maccad_" + tool_name, arguments=arguments)
        if "error" in response:
            raise RuntimeError(response["error"]["message"])
        result = response["result"]
        if result.get("isError"):
            raise RuntimeError(result["content"][0]["text"])
        return result

    def call(self, tool_name, **arguments):
        return self.call_with_content(tool_name, **arguments)["structuredContent"]

    def wait_plan(self, document, plan, expected="ready", *, timeout=120, interval=0.05, compact=False):
        plan_id = plan["planId"] if isinstance(plan, dict) else plan
        args = {"document": document}
        if compact:
            args["compact"] = True
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            status = self.call("plan_status", **args)
            if status["planId"] != plan_id:
                raise RuntimeError(f"Expected plan {plan_id}, got {status['planId']}")
            if status["status"] != "preparing":
                if expected is not None and status["status"] != expected:
                    raise RuntimeError(status.get("message") or str(status))
                return status
            time.sleep(interval)
        raise TimeoutError(f"Plan {plan_id} did not finish within {timeout}s")

    def wait_study(self, document, study, *, timeout=180, interval=0.1):
        study_id = study["studyID"] if isinstance(study, dict) else study
        deadline = time.monotonic() + timeout
        report = study if isinstance(study, dict) and "state" in study else self.call(
            "study_status", document=document, studyID=study_id)
        while report["state"] == "running" and time.monotonic() < deadline:
            time.sleep(interval)
            report = self.call("study_status", document=document, studyID=study_id)
        return report

    def close(self):
        try:
            self.process.stdin.close()
            code = self.process.wait(timeout=15)
            if code:
                raise RuntimeError(f"MacCad exited with status {code}.")
        finally:
            if self.process.poll() is None:
                self.process.kill()
                self.process.wait()
            self.ready.close()
            self.process.stdout.close()

    def __enter__(self):
        return self

    def __exit__(self, kind, *_):
        try:
            self.close()
        except (OSError, RuntimeError, subprocess.TimeoutExpired):
            if kind is None:
                raise


class DocSession:
    """Context manager for an open MacCad MCP document with revision tracking."""

    def __init__(self, client, doc, path=None):
        self.client = client
        self.opened = doc
        self.id = doc["id"]
        self.revision = doc["revision"]
        self.path = Path(path) if path is not None else None
        self.closed = False

    @classmethod
    def new(cls, client, **args):
        return cls(client, client.call("new_document", **args))

    @classmethod
    def open(cls, client, path, *, compact=False):
        args = {"path": str(path)}
        if compact:
            args["compact"] = True
        return cls(client, client.call("open_document", **args), path=path)

    @classmethod
    def open_copy(cls, client, source, directory, name=None, *, compact=True, symlinks=False):
        source = Path(source)
        target = shutil.copytree(source, Path(directory) / (name or source.name), symlinks=symlinks)
        return cls.open(client, target, compact=compact)

    # Plans opened in a new document report that document's revision.
    _NEW_DOCUMENT = frozenset({"restore_snapshot_copy", "recover_turning", "recover_plate", "design_adapter"})
    _NO_TRACK = _NEW_DOCUMENT | {"plan_status", "study_status", "compare_snapshot"}

    def _track(self, tool, args, result):
        if args.get("error") or args.get("schema_error") or args.get("preview") or not isinstance(result, dict):
            return result
        if tool in self._NO_TRACK:
            return result
        if isinstance(result.get("revision"), int):
            self.revision = result["revision"]
        elif isinstance(result.get("document"), dict) and isinstance(result["document"].get("revision"), int):
            self.revision = result["document"]["revision"]
        elif tool == "reference_repair" and args.get("action") == "apply":
            self.revision += 1
        return result

    def call(self, tool, **args):
        return self._track(tool, args, self.client.call(tool, document=self.id, **args))

    def call_with_content(self, tool, **args):
        result = self.client.call_with_content(tool, document=self.id, **args)
        self._track(tool, args, result.get("structuredContent"))
        return result

    def edit(self, tool, **args):
        prev = self.revision
        if "revision" not in args:
            args["revision"] = prev
        result = self.call(tool, **args)
        if args.get("preview") and not args.get("error") and not args.get("schema_error") and isinstance(result, dict):
            key = "sourceRevision" if tool in self._NEW_DOCUMENT and "sourceRevision" in result else "revision"
            if key in result and result[key] != prev:
                raise AssertionError(f"{tool} preview changed revision {prev} -> {result[key]}")
        return result

    def wait_plan(self, plan, expected="ready", *, timeout=120, interval=0.05, compact=False):
        return self.client.wait_plan(self.id, plan, expected, timeout=timeout, interval=interval, compact=compact)

    def preview(self, tool="preview_plan", status="ready", *, timeout=120, interval=0.05, **args):
        return self.wait_plan(self.edit(tool, **args), status, timeout=timeout, interval=interval)

    def apply(self, plan, **args):
        plan_id = plan["planId"] if isinstance(plan, dict) else plan
        return self.call("apply_plan", planId=plan_id, **args)

    def cancel(self, plan):
        plan_id = plan["planId"] if isinstance(plan, dict) else plan
        return self.call("cancel_plan", planId=plan_id)

    def run(self, tool="preview_plan", *, timeout=120, interval=0.05, **args):
        plan = self.preview(tool, "ready", timeout=timeout, interval=interval, **args)
        return plan, self.apply(plan)

    def undo(self):
        return self.edit("history", action="undo")

    def redo(self):
        return self.edit("history", action="redo")

    def model(self):
        return self.call("get_model")

    def manifest(self):
        return self.model()["manifest"]

    def save(self, path=None):
        if path is not None:
            self.path = Path(path)
            return self.call("save_document", path=str(self.path))
        return self.call("save_document")

    def close(self):
        if not self.closed:
            self.closed = True
            return self.call("close_document")

    def reopen(self, path=None, *, save=True, compact=False):
        if save:
            self.save(path)
        elif path is not None:
            self.path = Path(path)
        self.close()
        args = {"path": str(self.path)}
        if compact:
            args["compact"] = True
        opened = self.client.call("open_document", **args)
        self.opened = opened
        self.id = opened["id"]
        self.revision = opened["revision"]
        self.closed = False
        return opened

    def __enter__(self):
        return self

    def __exit__(self, kind, *_):
        if not self.closed:
            try:
                self.close()
            except Exception:
                if kind is None:
                    raise


@contextmanager
def temp_client(executable, *options, name=None, timeout=300, isolate_home=False, background=True,
                scratch_dir=None, prefix=None):
    with tempfile.TemporaryDirectory(prefix=prefix, dir=scratch_dir) as tmp:
        folder = Path(tmp)
        env = isolated_env(folder, background=background) if isolate_home else None
        with Client(str(resolve_executable(executable)), sys.stderr, *options, timeout=timeout, env=env) as client:
            if name is not None:
                client.initialize(name)
            yield client, folder


def check_solids(doc, label):
    assert not doc.opened["rebuildIssues"], str(doc.opened["rebuildIssues"])[:240]
    report=doc.edit("check_assembly",limit=10)
    print(label,report['scopePairCount'],'pairs',report['solidProbes'],'probes',report['overlapCount'],'overlaps',report['complete'])
    if report["overlaps"]:
        print([(row['names'],round(row['volumeMM3'],3)) for row in report["overlaps"]])
    return report['complete'] and report['passed']


def check_poses(client,tmp,model,poses):
    """Apply native motion matrices as rigid features in disposable geometry.

    check_assembly normally operates on the authored solids, even with a
    motion displayed. These discrete samples are not a continuous sweep.
    """
    namespace = UUID(model['documentId'])

    def uid(name):
        return str(uuid5(namespace, name))

    source={out["bodyId"]:f for f in model["features"] for out in f["outputs"]}
    good=True
    for angle,transforms in poses.items():
        features=model["features"].copy()
        for bid,matrix in transforms.items():
            if not any(abs(x)>1e-8 for x in matrix["rotation"]+matrix["translation"]):
                continue
            original=source[bid]
            features.append(dict(id=uid(f'pose{angle}{bid}'), enabled=True, name="Pose "+str(angle),
                                 componentId=original['componentId'],type='transform',parameters=matrix,
                                 inputs=[dict(kind='body',role='target',bodyId=bid,featureId=original['id'])],
                                 outputs=[dict(bodyId=bid,disposition='update',provenanceKey='target/'+bid)]))
        package=dict(model,features=features,documentId=uid(f'pose{angle}'))
        package.pop('compoundMotion')
        target=tmp/f"{angle}.maccad"
        target.mkdir()
        (target/'manifest.json').write_text(json.dumps(package))
        with DocSession.open(client,target,compact=True) as pose:
            good &= check_solids(pose, f'Pose {angle}°')
    assert good
