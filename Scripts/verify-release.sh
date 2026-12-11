#!/bin/bash
# Reject a release that cannot resolve its own non-system dependencies on macOS 14.
set -euo pipefail
app="${1:?Specify the app bundle}"
arch="${2:?Specify the release architecture}"
binary="$app/Contents/MacOS/My Pod"
frameworks="$app/Contents/Frameworks"
fail() { printf 'Release verification failed: %s\n' "$*" >&2; exit 1; }

[ "$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")" = "14.0" ] ||
    fail "the bundle does not declare macOS 14.0"
[ -d "$frameworks" ] || fail "missing bundled frameworks"
codesign --verify --deep --strict "$app"

for file in "$binary" "$frameworks"/*.dylib; do
    [ -f "$file" ] || fail "missing Mach-O: $file"
    [ "$(lipo -archs "$file")" = "$arch" ] || fail "wrong architecture: $file"
    build="$(vtool -show-build "$file")"
    minimum="$(awk '$1 == "cmd" {legacy=($2 == "LC_VERSION_MIN_MACOSX")} $1 == "minos" || (legacy && $1 == "version") {print $2}' <<< "$build")"
    if ! awk -F. 'NF >= 2 && ($1 < 14 || ($1 == 14 && ($2 + 0) == 0 && ($3 + 0) == 0)) {ok=1} END {exit !ok}' <<< "$minimum"; then
        fail "$(basename "$file") sets macOS $minimum as its minimum"
    fi
    if [ "$file" = "$binary" ]; then
        [ "$minimum" = "14.0" ] || fail "the executable must target macOS 14.0"
    fi

    while IFS= read -r dependency; do
        case "$dependency" in
            /System/*|/usr/lib/*) ;;
            @rpath/*) [ -f "$frameworks/${dependency#@rpath/}" ] || fail "missing $dependency (referenced by $file)" ;;
            *) fail "unexpected dependency $dependency in $file" ;;
        esac
    done <<< "$(otool -L "$file" | sed '1d; s/^[[:space:]]*//; s/ (compatibility version.*$//')"

    if otool -l "$file" | awk '$2 == "LC_RPATH" {r=1; next} r && $1 == "path" {if ($2 ~ /^\// && $2 !~ /^\/(System|usr\/lib)\//) bad=1; r=0} END {exit !bad}'; then
        fail "external runtime search path in $file"
    fi
    printf '%s: %s, macOS %s\n' "$(basename "$file")" "$arch" "$minimum"
done
