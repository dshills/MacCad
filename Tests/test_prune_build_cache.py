import importlib.util
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "Scripts/prune-build-cache.py"
spec = importlib.util.spec_from_file_location("prune_build_cache", SCRIPT)
cache = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = cache
spec.loader.exec_module(cache)


class BuildCacheTests(unittest.TestCase):
    def setUp(self):
        build = SCRIPT.parents[1] / ".build"
        build.mkdir(exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=build)
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()

    def write(self, path, data=b"fixture"):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        return path

    def app(self, directory, identifier="org.maccad.app"):
        path = self.root / directory / "MacCad.app"
        self.write(path / "Contents/Info.plist", plistlib.dumps({"CFBundleIdentifier": identifier}))
        self.write(path / "Contents/MacOS/MacCad")
        return path

    def test_only_disposable_artifacts_are_selected(self):
        old_app = self.app("old-walkthrough")
        pinned_app = self.app("pinned")
        running_app = self.app("running")
        other_app = self.app("other-app", "com.example.other")
        self.app("release-candidate.abc")
        pcm = self.write(self.root / "scratch/compiler.pcm")
        self.write(self.root / "scratch/part.obj")
        self.write(self.root / "scratch/Reused.maccad/geometry/shape.o")
        self.write(self.root / "scratch/ModuleCache.noindex/Retained.maccad/manifest.json")
        self.write(self.root / "scratch/test.log")
        self.write(self.root / "scratch/part.swift")
        self.write(self.root / "occt/install/lib/libTKernel.dylib")
        self.write(self.root / "test-scratch/run-active/compiler.pcm")
        self.write(self.root / "DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad")
        (self.root / "scratch/linked-cache").symlink_to(other_app, target_is_directory=True)

        dock = {"persistent-apps": [{"tile-data": {"file-data": {"_CFURLString": pinned_app.as_uri()}}}]}
        with patch.object(cache.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, plistlib.dumps(dock))):
            protected = cache.protected_paths(self.root, [running_app / "Contents/MacOS/MacCad"])
        self.assertEqual({item.path for item in cache.artifacts(self.root, protected)}, {old_app, pcm})

    def test_cap_prunes_oldest_first_and_age_also_applies_under_cap(self):
        now = 1_000
        old, recent, new = [
            cache.Artifact(self.root / name, False, 10, now - age, ())
            for name, age in [("old", 200), ("recent", 5), ("new", 2)]
        ]
        items = [new, recent, old]
        self.assertEqual(list(cache.expired(iter(items), now=now, limit=10, max_age=500)), [old, recent])
        self.assertEqual(list(cache.expired(items, now=now, limit=30, max_age=100)), [old])

    def test_recheck_protects_newly_pinned_apps_and_changed_cache_files(self):
        app = self.app("scratch")
        output = self.write(self.root / "scratch/state.pcm")
        app_snapshot = cache.candidate(app, directory=True)
        file_snapshot = cache.candidate(output, directory=False)

        self.assertFalse(cache.remove(app_snapshot, {app}))
        output.write_bytes(b"now being rebuilt")
        self.assertFalse(cache.remove(file_snapshot, set()))
        os.utime(output, (1, 1))
        self.assertTrue(cache.remove(cache.candidate(output, directory=False), set()))
        self.assertTrue(app.is_dir())


if __name__ == "__main__":
    unittest.main()
