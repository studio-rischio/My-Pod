#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
deps="$PWD/Vendor/$(uname -m)-sonoma-deps"
archive="${1:-$PWD/core/libgpod/src/.libs/libgpod.a}"

export PKG_CONFIG_PATH="$deps/lib/pkgconfig"
# shellcheck disable=SC2046
clang -Wno-deprecated-declarations $(pkg-config --cflags glib-2.0 gdk-pixbuf-2.0) \
    -Icore/libgpod/src -Icore/ipod-api Tests/IPodChecksumChecks.c core/ipod-api/ipod-api.c \
    "$archive" -L"$deps/lib" -Wl,-rpath,"$deps/lib" \
    -lglib-2.0 -lgobject-2.0 -lgmodule-2.0 -lintl -lplist-2.0 -lxml2 -lgdk_pixbuf-2.0 -lsqlite3 -lz \
    -o "$scratch/checksum"
mkdir "$scratch/ipod"
"$scratch/checksum" "$scratch/ipod"

swiftc -swift-version 5 -default-isolation MainActor -module-cache-path "$scratch/cache" \
    'My Pod/Services/ConversionService.swift' 'My Pod/Services/AudioProbe.swift' 'My Pod/Services/ConversionCeiling.swift' \
    'My Pod/Services/CacheInventory.swift' 'My Pod/Services/CacheLocation.swift' \
    'My Pod/Services/PlaylistFixture.swift' 'My Pod/Log.swift' \
    'My Pod/Models/MusicLibrary.swift' 'My Pod/Services/IPodMusicFileAudit.swift' Tests/IPodMusicFileAuditChecks.swift -o "$scratch/audit"
TMPDIR="$scratch" "$scratch/audit"
