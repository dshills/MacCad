#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
source Dependencies/occt.env
work="$root/.build/occt"
archive="$work/source.tar.gz"
mkdir -p "$work"

if [[ ! -f "$archive" ]]; then
    download="$(mktemp "$work/download.XXXXXX")"
    trap 'rm -f "$download"' EXIT
    curl --fail --location --silent --show-error --retry 2 \
        "https://codeload.github.com/Open-Cascade-SAS/OCCT/tar.gz/$OCCT_COMMIT" -o "$download"
    printf '%s  %s\n' "$OCCT_SHA256" "$download" | shasum -a 256 -c -
    mv "$download" "$archive"
    trap - EXIT
fi
printf '%s  %s\n' "$OCCT_SHA256" "$archive" | shasum -a 256 -c -
if [[ ! -f "$work/source/.maccad-source-sha256" ]] ||
   [[ "$(cat "$work/source/.maccad-source-sha256")" != "$OCCT_SHA256" ]]; then
    unpacked="$(mktemp -d "$work/source.XXXXXX")"
    trap 'rm -rf "$unpacked"' EXIT
    tar -xzf "$archive" -C "$unpacked" --strip-components=1
    printf '%s\n' "$OCCT_SHA256" > "$unpacked/.maccad-source-sha256"
    rm -rf "$work/source" "$work/build" "$work/install"
    mv "$unpacked" "$work/source"
    trap - EXIT
fi

cmake -S "$work/source" -B "$work/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 -DCMAKE_INSTALL_PREFIX="$work/install" \
    -DCMAKE_INSTALL_RPATH=@loader_path -DINSTALL_NAME_DIR=@rpath \
    -DINSTALL_DIR_LIB=lib -DINSTALL_DIR_INCLUDE=include -DINSTALL_DIR_RESOURCE=resources \
    -DCMAKE_EXPORT_NO_PACKAGE_REGISTRY=ON \
    -DBUILD_MODULE_FoundationClasses=OFF -DBUILD_MODULE_ModelingData=OFF \
    -DBUILD_MODULE_ModelingAlgorithms=OFF -DBUILD_MODULE_Visualization=OFF \
    -DBUILD_MODULE_ApplicationFramework=OFF -DBUILD_MODULE_DataExchange=OFF \
    -DBUILD_MODULE_Draw=OFF '-DBUILD_ADDITIONAL_TOOLKITS=TKPrim TKMesh TKDESTEP TKFillet' \
    -DBUILD_USE_PCH=ON -DUSE_FREETYPE=OFF -DUSE_OPENGL=OFF \
    -DUSE_TCL=OFF -DUSE_TK=OFF -DUSE_TBB=OFF -DUSE_RAPIDJSON=OFF
cmake --build "$work/build" --parallel "${MACCAD_BUILD_JOBS:-8}"
cmake --install "$work/build"

{
    printf 'OCCT %s (%s)\nSource archive SHA-256: %s\n' "$OCCT_VERSION" "$OCCT_COMMIT" "$OCCT_SHA256"
    xcrun clang++ --version
    printf '\nCMake settings\n'
    grep -E '^(BUILD_|USE_|CMAKE_OSX_|CMAKE_BUILD_TYPE|INSTALL_NAME_DIR|CMAKE_INSTALL_RPATH)[^/]*=' "$work/build/CMakeCache.txt"
    printf '\nInstalled libraries\n'
    find "$work/install/lib" -maxdepth 1 -type f -name '*.dylib' -exec basename {} \; | LC_ALL=C sort
    printf '\nInstalled resources\n'
    (cd "$work/install" && find resources -type f | LC_ALL=C sort)
} > "$work/install/build-inventory.txt"
