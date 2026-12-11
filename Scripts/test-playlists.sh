#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 6 -default-isolation MainActor -module-cache-path "$scratch/cache" \
    'My Pod/Models/MusicLibrary.swift' 'My Pod/Models/Playlist.swift' \
    'My Pod/Services/LibraryScanner.swift' 'My Pod/Services/AudioMetadataReader.swift' \
    'My Pod/Services/AudioProbe.swift' 'My Pod/Services/FLACHeader.swift' \
    'My Pod/Services/ConversionCeiling.swift' 'My Pod/Services/ConversionService.swift' 'My Pod/Services/CacheLocation.swift' 'My Pod/Services/PlaylistFixture.swift' 'My Pod/Services/CacheInventory.swift' \
    'My Pod/Services/M3UParser.swift' 'My Pod/Services/PlaylistFiles.swift' \
    'My Pod/Services/RecentPlaylists.swift' 'My Pod/Log.swift' \
    Tests/PlaylistChecks.swift -o "$scratch/playlist-checks"
TMPDIR="$scratch" "$scratch/playlist-checks"
