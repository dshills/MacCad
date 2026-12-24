#!/bin/bash
set -euo pipefail
frameworks="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$frameworks" "$resources/OCCT" "$resources/Notices"

source "$SRCROOT/Dependencies/occt.env"
patch_sha="$(shasum -a 256 "$SRCROOT/$OCCT_PATCH" | cut -d ' ' -f 1)"
spline_sha="$(shasum -a 256 "$SRCROOT/$OCCT_SPLINE_PATCH" | cut -d ' ' -f 1)"
vertex_sha="$(shasum -a 256 "$SRCROOT/$OCCT_VERTEX_PATCH" | cut -d ' ' -f 1)"
if [[ ! -f "$MACCAD_OCCT/build-inventory.txt" ]] ||
   ! grep -Fxq "Source archive SHA-256: $OCCT_SHA256" "$MACCAD_OCCT/build-inventory.txt" ||
   ! grep -Fxq "Surface adaptor patch SHA-256: $patch_sha" "$MACCAD_OCCT/build-inventory.txt" ||
   ! grep -Fxq "Spline evaluation patch SHA-256: $spline_sha" "$MACCAD_OCCT/build-inventory.txt" ||
   ! grep -Fxq "Intersection vertices patch SHA-256: $vertex_sha" "$MACCAD_OCCT/build-inventory.txt"; then
    echo "error: Run Scripts/build-occt.sh to build the current pinned OCCT dependency."
    exit 1
fi

cp "$BUILT_PRODUCTS_DIR/libMacCadGeometry.dylib" "$frameworks/"
for library in "$MACCAD_OCCT"/lib/libTK*.8.0.dylib; do
    cp -L "$library" "$frameworks/"
done
rsync -a --delete "$MACCAD_OCCT/resources/" "$resources/OCCT/"
cp "$MACCAD_OCCT/build-inventory.txt" "$resources/OCCT/"
cp "$SRCROOT/Dependencies/OCCT.txt" "$resources/Notices/"
cp "$SRCROOT/.build/occt/source/LICENSE_LGPL_21.txt" "$resources/Notices/"
cp "$SRCROOT/.build/occt/source/OCCT_LGPL_EXCEPTION.txt" "$resources/Notices/"

if [[ "$CODE_SIGNING_ALLOWED" != NO ]]; then
    for library in "$frameworks"/libMacCadGeometry.dylib "$frameworks"/libTK*.8.0.dylib; do
        codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$library"
    done
fi
