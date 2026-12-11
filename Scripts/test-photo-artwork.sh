#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 -default-isolation MainActor -module-cache-path "$scratch/cache" \
    'My Pod/Services/CoverArt.swift' 'My Pod/Services/ArtworkLocator.swift' 'My Pod/Services/PhotoArtwork.swift' 'My Pod/Log.swift' \
    Tests/PhotoArtworkChecks.swift -o "$scratch/photo-artwork-checks"
TMPDIR="$scratch" "$scratch/photo-artwork-checks"
