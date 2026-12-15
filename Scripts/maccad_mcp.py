"""Small synchronous client for MacCad's local MCP server. Python standard library only."""

import json
import selectors
import subprocess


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
