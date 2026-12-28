"""UI-37 / SCOPE-03. Opt-in windowed smoke test. Pass a built MacCad.app via with-maccad-scratch.py."""
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Scripts"))
from maccad_mcp import Client, isolated_env, resolve_executable

# Exercise Launch Services, including its automatic promotion of accessory apps.
# Only quit editors launched from the disposable bundle.
PROBE = r"""
import AppKit
let bundle = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let server = pid_t(CommandLine.arguments[2])!
func instances() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: "org.maccad.app").filter { $0.bundleURL == bundle }
}
func visible(_ pid: pid_t) -> Bool {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return windows.contains { window in
        guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
              window[kCGWindowLayer as String] as? Int == 0,
              (window[kCGWindowAlpha as String] as? Double ?? 0) > 0,
              let bounds = window[kCGWindowBounds as String] as? [String: Double] else { return false }
        return (bounds["Width"] ?? 0) > 300 && (bounds["Height"] ?? 0) > 200
    }
}
func waitFor(_ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(12)
    while !condition() {
        if Date() >= deadline { return false }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    return true
}
func report() {
    for app in instances() {
        print("pid", app.processIdentifier, "policy", app.activationPolicy.rawValue, "visible", visible(app.processIdentifier))
    }
}
func verify() throws -> Bool {
    defer {
        for app in instances() where app.processIdentifier != server { app.terminate() }
    }
    guard let host = instances().first, host.processIdentifier == server,
          host.activationPolicy == .accessory, !visible(server) else { report(); return false }
    var editor: pid_t?
    for _ in 0..<2 {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [bundle.path]
        try open.run()
        open.waitUntilExit()
        guard open.terminationStatus == 0, waitFor({
            let apps = instances()
            return apps.count == 2 && host.activationPolicy == .accessory && !visible(server) &&
                apps.contains { $0.activationPolicy == .regular && visible($0.processIdentifier) }
        }) else { report(); return false }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        report()
        guard instances().count == 2, host.activationPolicy == .accessory, !visible(server),
              let pid = instances().first(where: { $0.activationPolicy == .regular })?.processIdentifier,
              visible(pid), editor == nil || editor == pid else { return false }
        editor = pid
    }
    return true
}
guard try verify(), waitFor({ instances().allSatisfy { $0.processIdentifier == server } }) else { exit(1) }
"""

scratch = Path(os.environ["MACCAD_TEST_SCRATCH"])
bundle = scratch / "MacCad.app"
subprocess.run(["ditto", sys.argv[1], bundle], check=True)
with Client(resolve_executable(bundle), sys.stderr, "--mcp-mode", "headless",
            env=isolated_env(scratch, background=False)) as client:
    client.initialize("Dock regression")
    model = client.call("new_document", template="Parametric Box")
    state = client.call("list_documents", compact=True, includePresentation=True)
    assert state["mode"] == "headless" and state["documents"][0]["id"] == model["id"]
    subprocess.run(["swift", "-module-cache-path", ROOT / ".build/scratch-module-cache", "-",
                    bundle, str(client.process.pid)], input=PROBE, text=True, check=True)
    assert client.call("list_documents", compact=True, includePresentation=True) == state
    print("Two normal opens reused one visible editor. The headless document stayed private and connected.")
