#!/usr/bin/env python3
"""Limit disposable MacCad development artifacts without touching project data."""

import argparse
from dataclasses import dataclass
import fcntl
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import time
from urllib.parse import unquote, urlsplit


CACHE_LIMIT = 2 * 1024**3
MAX_AGE = 7 * 24 * 60 * 60
XCODE_CACHES = {
    "Intermediates.noindex", "Index.noindex", "ModuleCache.noindex",
    "SDKExplicitPrecompiledModules", "SDKStatCaches.noindex",
}
COMPILED_FILES = {
    ".a", ".air", ".dia", ".dylib", ".metallib", ".o", ".pcm", ".pch",
    ".so", ".swiftdeps", ".swiftmodule", ".swiftdoc", ".swiftsourceinfo",
}
PRESERVED_TYPES = {".maccad", ".step", ".stp", ".stl", ".brep", ".obj", ".xcresult"}
BUILD_PROCESSES = {
    "actool", "clang", "clang++", "cmake", "ld", "metal", "ninja",
    "swift-build", "swift-frontend", "swiftc", "xcodebuild", "xctest",
}
MACH_O = {
    b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xce\xfa\xed\xfe",
    b"\xfe\xed\xfa\xce", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf",
    b"\xbe\xba\xfe\xca", b"\xbf\xba\xfe\xca",
}


@dataclass(frozen=True)
class Artifact:
    path: Path
    directory: bool
    bytes: int
    modified: float
    identity: tuple


def fingerprint(info):
    return info.st_dev, info.st_ino, info.st_mtime_ns, info.st_size


def related(path, protected):
    return any(path.is_relative_to(keep) or keep.is_relative_to(path) for keep in protected)


def candidate(path, directory):
    info = path.lstat()
    if not directory:
        return Artifact(path, False, info.st_blocks * 512, info.st_mtime, fingerprint(info))

    size, modified = 0, info.st_mtime
    for parent, folders, files in os.walk(path, followlinks=False):
        for name in folders + files:
            child = Path(parent) / name
            suffix = child.suffix.lower()
            if suffix == ".app" or suffix in PRESERVED_TYPES or name in {".git", ".agents"}:
                return None
            timestamp = child.lstat()
            modified = max(modified, timestamp.st_mtime)
            if stat.S_ISREG(timestamp.st_mode):
                size += timestamp.st_blocks * 512
    return Artifact(path, True, size, modified, fingerprint(info))


def is_maccad_app(path):
    try:
        with (path / "Contents/Info.plist").open("rb") as source:
            return plistlib.load(source).get("CFBundleIdentifier") == "org.maccad.app"
    except (OSError, ValueError, plistlib.InvalidFileException):
        return False


def is_compiled(path):
    if path.suffix in COMPILED_FILES:
        return True
    if not path.suffix and path.stat().st_mode & 0o111:
        with path.open("rb") as source:
            return source.read(4) in MACH_O
    return False


def artifacts(root, protected):
    for directory, folders, files in os.walk(root, topdown=True, followlinks=False):
        base = Path(directory)
        for name in folders[:]:
            path = base / name
            suffix = path.suffix.lower()
            if (path in protected or path.is_symlink() or suffix in PRESERVED_TYPES
                    or name in {".git", ".agents"} or name.startswith("release-candidate.")):
                folders.remove(name)
                continue
            if suffix == ".app":
                folders.remove(name)
                if path.name != "MacCad.app" or not is_maccad_app(path):
                    continue
            elif name not in XCODE_CACHES and suffix not in {".dsym", ".swiftmodule"}:
                continue
            if related(path, protected):
                continue
            if item := candidate(path, directory=True):
                if name in folders:
                    folders.remove(name)
                yield item
        for name in files:
            path = base / name
            if path.is_symlink() or not path.is_file() or related(path, protected):
                continue
            if is_compiled(path):
                yield candidate(path, directory=False)


def expired(items, *, now, limit=CACHE_LIMIT, max_age=MAX_AGE):
    oldest_first = sorted(items, key=lambda item: (item.modified, item.path))
    total = sum(item.bytes for item in oldest_first)
    for item in oldest_first:
        if total <= limit and now - item.modified <= max_age:
            break
        total -= item.bytes
        yield item


def remove(item, protected):
    if item.path.resolve() != item.path or related(item.path, protected):
        return False
    if fingerprint(item.path.lstat()) != item.identity:
        return False
    if item.directory:
        if candidate(item.path, directory=True) != item:
            return False
        shutil.rmtree(item.path)
    else:
        item.path.unlink()
    return True


def processes():
    return [Path(line.strip()) for line in subprocess.check_output(
        ["/bin/ps", "-axo", "comm="], text=True).splitlines() if line.strip()]


def protected_paths(root, running):
    protected = {
        root / "occt",
        root / "test-scratch",
        root / "DerivedData/Build/Products/Debug/MacCad.app",
        root / "ReleaseData/Build/Products/Release/MacCad.app",
        root / "mac-cad-icon/DerivedData/Build/Products/Debug/MacCad.app",
    }
    for command in running:
        if command.is_absolute() and command.is_relative_to(root):
            protected.add(next((parent for parent in command.parents if parent.suffix == ".app"), command))

    dock = subprocess.run(["/usr/bin/defaults", "export", "com.apple.dock", "-"],
                          capture_output=True, check=False)
    if dock.returncode:
        if b"Domain com.apple.dock does not exist" in dock.stderr:
            return protected
        raise OSError("could not read the Dock's pinned applications")
    for tile in plistlib.loads(dock.stdout).get("persistent-apps", []):
        url = urlsplit(tile.get("tile-data", {}).get("file-data", {}).get("_CFURLString", ""))
        if url.scheme in {"", "file"} and url.path.startswith("/"):
            path = Path(unquote(url.path)).resolve()
            if path.is_relative_to(root):
                protected.add(path)
    return protected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true", help="list eligible artifacts without removing them")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1] / ".build"
    if not root.is_dir() or root.is_symlink():
        return
    try:
        with (root / ".cache-prune.lock").open("a") as lock:
            fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            running = processes()
            if any(command.name in BUILD_PROCESSES for command in running):
                print("MacCad cache cleanup skipped while a build or test host is active.")
                return
            protected = protected_paths(root, running)
            targets = list(expired(artifacts(root, protected), now=time.time()))
            if args.dry_run:
                for item in targets:
                    print(item.path.relative_to(root))
                print(f"Would remove {len(targets)} artifacts ({sum(t.bytes for t in targets) / 1024**2:.0f} MiB).")
                return
            running = processes()
            if any(command.name in BUILD_PROCESSES for command in running):
                print("MacCad cache cleanup skipped because a build started.")
                return
            protected = protected_paths(root, running)
            removed = [item for item in targets if remove(item, protected)]
            if removed:
                print(f"Removed {len(removed)} MacCad build artifacts ({sum(t.bytes for t in removed) / 1024**2:.0f} MiB).")
    except BlockingIOError:
        print("MacCad cache cleanup is already running.")
    except (OSError, ValueError, plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        print(f"Unable to finish MacCad cache cleanup ({error}).")


if __name__ == "__main__":
    main()
