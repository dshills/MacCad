#!/bin/bash
set -euo pipefail

if [[ $# != 1 ]]; then
    echo "Usage: $0 MacCad.app" >&2
    exit 2
fi
app="$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")"
contents="$app/Contents"
frameworks="$contents/Frameworks"
resources="$contents/Resources"
binary="$contents/MacOS/MacCad"
test -x "$binary"
test -s "$resources/default.metallib"
test -s "$resources/Notices/LICENSE_LGPL_21.txt"
test -s "$resources/Notices/OCCT_LGPL_EXCEPTION.txt"
test -s "$resources/OCCT/build-inventory.txt"
test -s "$resources/Notices/OCCT.txt"

source "$(dirname "$0")/../Dependencies/occt.env"
grep -Fq "$OCCT_SHA256" "$resources/OCCT/build-inventory.txt"
minimum="$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$contents/Info.plist")"
[[ "$minimum" == "15.0" ]]

app_signature="$(codesign -dv --verbose=4 "$app" 2>&1)"
team="$(printf '%s\n' "$app_signature" | sed -n 's/^TeamIdentifier=//p')"
if [[ -z "$team" || "$team" == "not set" ]] || ! printf '%s\n' "$app_signature" | grep 'flags=.*(runtime)' >/dev/null; then
    echo "The hardened Release app needs a team signature before it can load its libraries." >&2
    exit 1
fi

check_binary() {
    local binary="$1" dependency leaf path links
    [[ "$(lipo -archs "$binary")" == "arm64" ]]
    links="$(otool -L "$binary")"
    while IFS= read -r dependency; do
        case "$dependency" in
            /System/Library/*|/usr/lib/*) continue ;;
            @rpath/*) path="$frameworks" ;;
            @loader_path/*) path="$(dirname "$binary")" ;;
            *)
                echo "Unexpected dependency: $dependency" >&2
                exit 1
                ;;
        esac
        leaf="${dependency#*/}"
        [[ "$leaf" != */* && -f "$path/$leaf" ]] || {
            echo "Missing bundled dependency: $dependency" >&2
            exit 1
        }
    done < <(printf '%s\n' "$links" | awk 'NR > 1 { print $1 }')
    if otool -l "$binary" | awk '/cmd LC_RPATH/ { want=1; next } want && $1=="path" {print $2; want=0}' |
        grep -vE '^(/usr/lib/swift|@loader_path|@executable_path/\.\./Frameworks)$' | grep -q .; then
        echo "Unexpected runtime search path in $(basename "$binary")." >&2
        exit 1
    fi
}

check_binary "$binary"
for library in "$frameworks"/*.dylib; do
    check_binary "$library"
    library_team="$(codesign -dv --verbose=4 "$library" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    if [[ "$library_team" != "$team" ]]; then
        echo "Team signature mismatch in $(basename "$library")." >&2
        exit 1
    fi
done
otool -l "$binary" | grep -F 'path @executable_path/../Frameworks' >/dev/null
codesign --verify --deep --strict "$app"
printf 'Verified arm64 executable, macOS %s deployment target, hardened team signatures, bundled libraries, Metal shaders and OCCT notices.\n' "$minimum"
