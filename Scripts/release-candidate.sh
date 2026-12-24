#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -gt 1 || (${1:-} != "" && "$1" != "--notarize") ]]; then
    echo "Usage: $0 [--notarize]" >&2
    exit 2
fi
notarize="${1:-}"
if [[ "$notarize" == "--notarize" ]]; then
    : "${MACCAD_DEVELOPER_ID:?Set the authorized Developer ID Application identity.}"
    : "${MACCAD_NOTARY_PROFILE:?Set the existing notarytool keychain profile name.}"
    [[ "$MACCAD_DEVELOPER_ID" == 'Developer ID Application: '* ]]
    identity="$MACCAD_DEVELOPER_ID"
    timestamp=--timestamp
    signing=developer-id-notarized
else
    : "${MACCAD_DEVELOPMENT_ID:?Set an authorized Apple Development signing identity for the internal hardened build.}"
    identity="$MACCAD_DEVELOPMENT_ID"
    timestamp=--timestamp=none
    signing=internal-apple-development
fi
identities="$(security find-identity -v -p codesigning)"
if [[ "$notarize" == "--notarize" ]]; then
    available="$(printf '%s\n' "$identities" | grep ' "Developer ID Application:' || true)"
else
    available="$(printf '%s\n' "$identities" | grep ' "Apple Development:' || true)"
fi
if [[ -z "$available" ]] || ! printf '%s\n' "$available" | grep -F -- "$identity" >/dev/null; then
    echo "The requested signing identity is unavailable." >&2
    exit 1
fi

source Dependencies/occt.env
Scripts/build-occt.sh --ensure
printf '%s  %s\n' "$OCCT_SHA256" .build/occt/source.tar.gz | shasum -a 256 -c -
(cd Tests/Fixtures/Performance && shasum -a 256 -c SHA256SUMS)
output="$(mktemp -d "$PWD/.build/release-candidate.XXXXXX")"
derived="$PWD/.build/ReleaseData"
xcodebuild -project MacCad.xcodeproj -scheme MacCad -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" COMPILER_INDEX_STORE_ENABLE=NO build > "$output/build.log" 2>&1 || {
    tail -40 "$output/build.log" >&2
    exit 1
}
built_app="$derived/Build/Products/Release/MacCad.app"
app="$output/MacCad.app"
cp .build/occt/source.tar.gz "$output/OCCT-$OCCT_VERSION-source.tar.gz"
cp "$OCCT_PATCH" "$output/OCCT-$OCCT_VERSION-surface-adaptor.patch"
cp "$OCCT_SPLINE_PATCH" "$output/OCCT-$OCCT_VERSION-spline-evaluation.patch"
cp "$OCCT_VERTEX_PATCH" "$output/OCCT-$OCCT_VERSION-intersection-vertices.patch"
cp Tests/Fixtures/Performance/SHA256SUMS "$output/Fixture-SHA256SUMS"
git ls-files -z --cached --others --exclude-standard -- Sources Config Dependencies project.yml MacCad.xcodeproj/project.pbxproj Scripts |
    xargs -0 shasum -a 256 > "$output/Source-SHA256SUMS"
# Keep the complete Xcode build and its crash symbols locally. Strip only
# local symbols from the staged executable, before applying Developer ID.
ditto "$built_app" "$app"
symbols="$output/MacCad.app.dSYM"
ditto "$built_app.dSYM" "$symbols"
executable="$app/Contents/MacOS/MacCad"
xcrun strip -x "$executable"
uuid="$(xcrun dwarfdump --uuid "$executable" | awk '{print $2}')"
[[ -n "$uuid" && "$uuid" == "$(xcrun dwarfdump --uuid "$symbols" | awk '{print $2}')" ]]
for library in "$app/Contents/Frameworks/"*.dylib; do
    codesign --force --options runtime "$timestamp" --sign "$identity" "$library"
done
codesign --force --options runtime "$timestamp" --sign "$identity" "$app"
if [[ "$notarize" == "--notarize" ]]; then
    Scripts/verify-release-bundle.sh "$app"
    ditto -c -k --keepParent "$app" "$output/notary-input.zip"
    xcrun notarytool submit "$output/notary-input.zip" --keychain-profile "$MACCAD_NOTARY_PROFILE" --wait --output-format json > "$output/notarization.json"
    [[ "$(plutil -extract status raw "$output/notarization.json")" == "Accepted" ]]
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose=2 "$app"
fi
Scripts/verify-release-bundle.sh "$app"
ditto -c -k --keepParent "$app" "$output/MacCad.zip"
{
    printf 'Configuration: Release\nSigning: %s\nSource HEAD: ' "$signing"
    git rev-parse HEAD
    if git diff --quiet HEAD --; then echo 'Tracked checkout: clean'; else echo 'Tracked checkout: modified'; fi
    sw_vers
    xcodebuild -version
    uname -m
    sysctl hw.model hw.memsize
    pmset -g batt | head -1
    codesign -dv --verbose=4 "$app" 2>&1 | grep -E '^(Identifier|Format|CodeDirectory|Signature|Authority|TeamIdentifier|CDHash)'
    printf 'App entitlements:\n'
    codesign -d --entitlements - "$app" 2>/dev/null
    printf '\nRuntime linkage:\n'
    for binary in "$app/Contents/MacOS/MacCad" "$app/Contents/Frameworks/"*.dylib; do
        printf '%s\n' "$(basename "$binary")"
        otool -L "$binary" | sed '1d'
    done
} > "$output/Build.txt"
(cd "$output" && shasum -a 256 MacCad.zip MacCad.app/Contents/MacOS/MacCad \
    "OCCT-$OCCT_VERSION-source.tar.gz" "OCCT-$OCCT_VERSION-surface-adaptor.patch" \
    "OCCT-$OCCT_VERSION-spline-evaluation.patch" \
    "OCCT-$OCCT_VERSION-intersection-vertices.patch" > SHA256SUMS)
printf '%s\n' "$output"
