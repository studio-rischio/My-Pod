#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source_app="${1:-build/Build/Products/Debug/My Pod.app}"
test -x "$source_app/Contents/MacOS/My Pod"
# Never launch older builds that lack isolated fixture routing.
if ! LC_ALL=C grep -a -l 'MYPOD_PLAYLIST_FIXTURE' "$source_app/Contents/MacOS/"* >/dev/null; then
    echo "Build My Pod with playlist fixture support before running this script." >&2
    exit 1
fi
fixture="$(mktemp -d /private/tmp/mypod-ui.XXXXXXXX)"
touch "$fixture/.fixture"
mkdir "$fixture/Playlists"

python3 - "$fixture" <<'PY'
from pathlib import Path
import sys
import wave

root = Path(sys.argv[1])
album = root / "Music/Fixture Artist/Fixture Album"
album.mkdir(parents=True)
names = ["Tuesday Signal", "Monday Signal", "Month Marker", "Three Month Marker",
         "Six Month Marker", "Year Marker", "Prior Year"]
for index, title in enumerate(names, 1):
    with wave.open(str(album / f"{index:02d} - {title}.wav"), "wb") as song:
        song.setparams((1, 2, 44100, 44100, "NONE", "not compressed"))
        song.writeframes(bytes(88200))

playlists = root / "Playlists"
entry = album / "01 - Tuesday Signal.wav"
(playlists / "Fixture Mix.m3u8").write_text(f"#EXTM3U\n#EXTINF:1, Fixture Artist - Tuesday Signal\n{entry}\n")
(playlists / "01 - This Week.m3u8").write_text("#EXTM3U\n")
PY

album="$fixture/Music/Fixture Artist/Fixture Album"
SetFile -d '11/24/2026 12:00:00' "$album/01 - Tuesday Signal.wav"
SetFile -d '11/23/2026 12:00:00' "$album/02 - Monday Signal.wav"
SetFile -d '11/01/2026 12:00:00' "$album/03 - Month Marker.wav"
SetFile -d '08/24/2026 12:00:00' "$album/04 - Three Month Marker.wav"
SetFile -d '05/24/2026 12:00:00' "$album/05 - Six Month Marker.wav"
SetFile -d '01/01/2026 12:00:00' "$album/06 - Year Marker.wav"
SetFile -d '12/31/2025 12:00:00' "$album/07 - Prior Year.wav"

app="$fixture/My Pod Playlist Test.app"
ditto "$source_app" "$app"
plutil -replace CFBundleIdentifier -string studio.rischio.mypod.playlist-test "$app/Contents/Info.plist"
codesign --force --sign - "$app"
printf '%s\n' "$fixture"
open -n -F -a "$app" --stderr "$fixture/app.log" --env "MYPOD_PLAYLIST_FIXTURE=$fixture" --args "${@:2}"
