#!/bin/bash
#
# Stage the pinned Homebrew Sonoma bottles for an arm64 or x86_64 release.
# Usage: fetch-sonoma-deps.sh <arm64|x86_64> [build|--force|clean]

set -euo pipefail
cd "$(dirname "$0")/.."

ARCH="${1:?Specify arm64 or x86_64}"
case "$ARCH" in
    arm64)  PREFIX="$PWD/Vendor/arm64-sonoma-deps"; BREW_BOTTLE_PREFIX=/opt/homebrew; COLUMN=2 ;;
    x86_64) PREFIX="$PWD/Vendor/intel-deps"; BREW_BOTTLE_PREFIX=/usr/local; COLUMN=3 ;;
    *) echo "Unsupported architecture: $ARCH" >&2; exit 1 ;;
esac
LOCK="$PWD/Config/sonoma-bottles.tsv"
CACHE="$PREFIX/.bottles"
STAMP="$PREFIX/.staged-sonoma"
STAMP_VALUE="$(shasum -a 256 "$LOCK" "$0")"
FORMULAE=()
while read -r formula _; do
    case "$formula" in ""|\#*) continue ;; esac
    FORMULAE+=("$formula")
done < "$LOCK"

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
step() { printf "${GREEN}==>${NC} %s\n" "$1"; }
warn() { printf "${YELLOW}Warning:${NC} %s\n" "$1"; }
fail() { printf "${RED}Error:${NC} %s\n" "$1" >&2; exit 1; }

case "${2:-build}" in
    clean)
        step "Removing $PREFIX..."
        rm -rf "$PREFIX"
        echo "Clean complete."
        exit 0
        ;;
    --force) rm -rf "$PREFIX" ;;
    build)   ;;
    *)       fail "Unknown command: $1 (expected: build | --force | clean)" ;;
esac

if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$STAMP_VALUE" ]; then
    step "$ARCH Sonoma dependencies already staged."
    exit 0
fi

# Keep verified downloads on a retry, but discard any partially relocated files.
mkdir -p "$CACHE"
for dir in lib include share bin opt; do rm -rf "$PREFIX/$dir"; done

fetch_bottle() {
    local formula="$1" sha out got url
    sha="$(awk -v f="$formula" -v c="$COLUMN" '$1 == f {print $c}' "$LOCK")"
    [[ "$sha" =~ ^[a-f0-9]{64}$ ]] || fail "No locked checksum for $formula ($ARCH)."
    url="https://ghcr.io/v2/homebrew/core/$formula/blobs/sha256:$sha"
    out="$CACHE/$formula-$sha.tar.gz"
    if [ ! -f "$out" ]; then
        local token
        token="$(curl -fsSL --retry 2 "https://ghcr.io/token?service=ghcr.io&scope=repository:homebrew/core/$formula:pull" |
            python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])')"
        curl -fsSL --retry 2 -H "Authorization: Bearer $token" -o "$out.part" "$url"
        got="$(shasum -a 256 "$out.part" | awk '{print $1}')"
        [ "$got" = "$sha" ] || fail "Checksum mismatch for $formula."
        mv "$out.part" "$out"
    fi
    got="$(shasum -a 256 "$out" | awk '{print $1}')"
    [ "$got" = "$sha" ] || fail "Checksum mismatch for $formula."
    printf '    + %s\n' "$formula"
}

step "Downloading pinned $ARCH Sonoma bottles..."
for f in "${FORMULAE[@]}"; do fetch_bottle "$f"; done

# Bottles unpack as <formula>/<version>/{lib,include,share,...}. Flatten them
# into one prefix so a single -I/-L pair covers everything, the way a real
# Homebrew prefix does.
step "Staging into $PREFIX..."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
for f in "${FORMULAE[@]}"; do
    sha="$(awk -v f="$f" -v c="$COLUMN" '$1 == f {print $c}' "$LOCK")"
    tar -xzf "$CACHE/$f-$sha.tar.gz" -C "$WORK"
done
for cellar in "$WORK"/*/*/; do
    [ -d "$cellar" ] || continue
    for sub in lib include share bin; do
        [ -d "$cellar/$sub" ] || continue
        mkdir -p "$PREFIX/$sub"
        # -a to keep symlinks (libglib-2.0.dylib -> libglib-2.0.0.dylib) as
        # links rather than copying the target over its own alias.
        cp -a "$cellar/$sub/." "$PREFIX/$sub/"
    done
done

# Rewrite the relocation placeholders. @@HOMEBREW_PREFIX@@/opt/<formula>/lib and
# @@HOMEBREW_CELLAR@@/<formula>/<version>/lib both collapse to $PREFIX/lib here,
# because the flatten above discarded the per-formula directories.
step "Rewriting bottle placeholders to the staging prefix..."
# Not every path in a bottle is a placeholder. Intel bottles are built for
# /usr/local, and a few .pc files bake that in literally rather than going
# through @@HOMEBREW_PREFIX@@ — gdk-pixbuf-2.0.pc is one, which is how an
# unrewritten -I/usr/local/include/gdk-pixbuf-2.0 reaches the compiler and
# gdk-pixbuf.h "isn't found" despite being right there. On an Intel Homebrew
# /usr/local *is* the prefix, so every such reference belongs to Homebrew and
# rewrites the same way.
while IFS= read -r pc; do
    /usr/bin/sed -i '' \
        -e "s|@@HOMEBREW_CELLAR@@/[^/]*/[^/]*|$PREFIX|g" \
        -e "s|@@HOMEBREW_PREFIX@@/opt/[^/]*|$PREFIX|g" \
        -e "s|@@HOMEBREW_PREFIX@@|$PREFIX|g" \
        -e "s|$BREW_BOTTLE_PREFIX/opt/[^/]*|$PREFIX|g" \
        -e "s|$BREW_BOTTLE_PREFIX/Cellar/[^/]*/[^/]*|$PREFIX|g" \
        -e "s|$BREW_BOTTLE_PREFIX|$PREFIX|g" \
        "$pc"
done <<< "$(find "$PREFIX/lib/pkgconfig" -name '*.pc' 2>/dev/null)"

# Same substitution in Mach-O load commands. Every dylib's own id and each of
# its @@-prefixed dependencies become absolute paths in the staging prefix, so
# the linker resolves them and bundle-app.sh later sees ordinary absolute paths
# outside /usr/lib — exactly the shape it already knows how to bundle.
rewrote=0
while IFS= read -r lib; do
    [ -f "$lib" ] || continue          # skip the symlink aliases
    [ -L "$lib" ] && continue
    base="$(basename "$lib")"
    chmod u+w "$lib"
    install_name_tool -id "$PREFIX/lib/$base" "$lib"
    while IFS= read -r dep; do
        case "$dep" in
            @@HOMEBREW_*|"$BREW_BOTTLE_PREFIX"/*) ;;
            *) continue ;;
        esac
        install_name_tool -change "$dep" "$PREFIX/lib/$(basename "$dep")" "$lib"
    done <<< "$(otool -L "$lib" 2>/dev/null | tail -n +2 | awk '{print $1}')"
    # install_name_tool invalidates the bottle's ad-hoc signature, and an
    # unsigned x86_64 dylib won't load under Rosetta.
    codesign --force --sign - --timestamp=none "$lib"
    rewrote=$((rewrote + 1))
done <<< "$(find "$PREFIX/lib" -name '*.dylib')"
printf "    %d dylibs rewritten and re-signed\n" "$rewrote"

# libgpod's configure does PKG_CHECK_MODULES(... sqlite3 ...), but sqlite3 is a
# macOS system library with no bottle and no .pc file of its own — Homebrew
# papers over this with a private shim under Library/Homebrew/os/mac/pkgconfig/,
# whose path is pinned to the macOS major version. Rather than reach into
# Homebrew's internals, generate an equivalent. It's arch-neutral: -lsqlite3
# resolves through the SDK's .tbd stubs, which carry every slice.
step "Writing pkg-config shims for macOS system libraries..."
SDK="$(xcrun --show-sdk-path)"
# name|version|link flags|extra include subdir
SYSTEM_LIBS=(
    "sqlite3|$(/usr/bin/sqlite3 --version 2>/dev/null | awk '{print $1}')|-lsqlite3|"
    "libxml-2.0|2.9.13|-lxml2|libxml2"
    "zlib|1.2.12|-lz|"
)
for entry in "${SYSTEM_LIBS[@]}"; do
    IFS='|' read -r name version libs incdir <<< "$entry"
    cflags=""
    [ -n "$incdir" ] && cflags="-I\${includedir}/$incdir"
    cat > "$PREFIX/lib/pkgconfig/$name.pc" <<PC
# Generated by Scripts/fetch-sonoma-deps.sh. $name ships with macOS, so there is
# no bottle to stage — these flags resolve against the SDK, whose .tbd stubs
# carry every architecture, making this file arch-neutral.
prefix=$SDK/usr
includedir=\${prefix}/include

Name: $name
Description: macOS system library
Version: ${version:-1.0.0}
Libs: $libs
Cflags: $cflags
PC
done

# The xcconfig addresses Homebrew as $(BREW_PREFIX)/opt/<formula>/{include,lib},
# which is Homebrew's per-formula symlink farm. Reproducing that shape here means
# an Intel build needs no new build settings at all — BREW_PREFIX just points
# somewhere else. Each opt/<formula> is a relative link back to the flattened
# prefix, so opt/glib/lib and opt/gettext/lib both resolve to the same lib dir.
step "Adding opt/ aliases so the tree is shaped like a Homebrew prefix..."
mkdir -p "$PREFIX/opt"
for f in "${FORMULAE[@]}"; do
    ln -sfn .. "$PREFIX/opt/$f"
done

step "Verifying the staged tree is $ARCH and self-consistent..."
problems=0
for want in libglib-2.0 libgobject-2.0 libgmodule-2.0 libintl libplist-2.0 libgdk_pixbuf-2.0; do
    lib="$PREFIX/lib/$want.dylib"
    if [ ! -f "$lib" ]; then
        printf "${RED}    missing${NC} %s\n" "$want.dylib"; problems=$((problems + 1)); continue
    fi
    arch="$(lipo -archs "$lib" 2>/dev/null)"
    [ "$arch" = "$ARCH" ] || { printf "${RED}    wrong arch${NC} %s: %s\n" "$want" "$arch"; problems=$((problems + 1)); }
done
# Nothing may still carry an unrewritten placeholder — it would link here and
# fail to load anywhere.
while IFS= read -r lib; do
    [ -L "$lib" ] && continue
    if otool -L "$lib" 2>/dev/null | grep -qE "@@HOMEBREW|$BREW_BOTTLE_PREFIX"; then
        printf "${RED}    unrewritten prefix in${NC} %s\n" "$(basename "$lib")"
        problems=$((problems + 1))
    fi
done <<< "$(find "$PREFIX/lib" -name '*.dylib')"

# Same for the .pc files. A stale prefix here is worse than in a dylib: it
# doesn't fail the link, it silently drops a feature. An unrewritten
# gdk-pixbuf include path makes libgpod's configure report "gdkpixbuf support
# is disabled", which builds and runs perfectly and writes no artwork.
while IFS= read -r pc; do
    if grep -qE "@@HOMEBREW|$BREW_BOTTLE_PREFIX" "$pc"; then
        printf "${RED}    unrewritten prefix in${NC} %s\n" "$(basename "$pc")"
        problems=$((problems + 1))
    fi
done <<< "$(find "$PREFIX/lib/pkgconfig" -name '*.pc' 2>/dev/null)"

# The feature that silently disappears if the above goes wrong. Check it
# directly rather than trusting that the paths look right.
if ! PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig" PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" \
     pkg-config --exists "gdk-pixbuf-2.0 >= 2.6.0" 2>/dev/null; then
    printf "${RED}    gdk-pixbuf-2.0 does not resolve${NC} — libgpod would build without artwork support\n"
    problems=$((problems + 1))
fi
gdk_inc="$(PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig" PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" \
    pkg-config --cflags-only-I gdk-pixbuf-2.0 2>/dev/null | tr ' ' '\n' | sed 's/^-I//' | grep 'gdk-pixbuf-2.0$' | head -1)"
if [ ! -f "$gdk_inc/gdk-pixbuf/gdk-pixbuf.h" ]; then
    printf "${RED}    gdk-pixbuf.h not reachable${NC} via the include path pkg-config reports\n"
    problems=$((problems + 1))
fi

[ "$problems" -eq 0 ] || fail "$problems problem(s) in the staged tree."

printf '%s\n' "$STAMP_VALUE" > "$STAMP"
step "Staged $(find "$PREFIX/lib" -name '*.dylib' -not -type l | wc -l | tr -d ' ') $ARCH dylibs in $PREFIX"
