import Darwin
import Foundation

/// Walks a Plex-structured root (`Root/<Artist>/<Album>/<Track>`), groups files
/// into a `MusicLibrary`. Album uses the embedded tag when up to two sampled
/// tracks agree; artist stays with the directory, and title/track number stay with the
/// filename. This is a deliberate first step toward tag-based metadata; moving
/// the remaining fields would also need a consistent identity and playlist
/// migration. `nonisolated` because scanning runs on a
/// detached background task — overrides the project-wide MainActor default.
nonisolated enum LibraryScanner {
    /// Takes no conversion ceiling. The scan records what each file *is*, and
    /// whether that's out of spec is decided per-iPod at the point of use — see
    /// `SourceFormat`. One scan therefore serves every connected device, and
    /// changing a quality setting no longer means walking the library again.
    static func scan(root: URL, forRecent: Bool = false) async -> MusicLibrary {
        await Task.detached(priority: .userInitiated) {
            await scanSync(root: root, forRecent: forRecent)
        }.value
    }

    private static func scanSync(root: URL, forRecent: Bool) async -> MusicLibrary {
        let fm = FileManager.default
        var artists: [LibraryArtist] = []
        var totalTracks = 0
        var issues: [String] = []

        guard let artistDirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return MusicLibrary(root: root, artists: [], totalTracks: 0, scannedAt: Date(), scanIssues: ["Could not read \(root.path)."])
        }

        for artistURL in artistDirs.sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }) {
            guard isDirectory(artistURL), !shouldSkip(artistURL) else { continue }
            let artistName = artistURL.lastPathComponent

            guard let albumDirs = try? fm.contentsOfDirectory(
                at: artistURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                issues.append("Could not read \(artistURL.path).")
                continue
            }

            var albums: [LibraryAlbum] = []
            for albumURL in albumDirs.sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }) {
                guard isDirectory(albumURL), !shouldSkip(albumURL) else { continue }
                let (albumName, tracks, albumIssues) = await scanAlbum(albumURL: albumURL, artist: artistName, forRecent: forRecent)
                issues.append(contentsOf: albumIssues)
                guard !tracks.isEmpty else { continue }
                albums.append(LibraryAlbum(
                    artist: artistName,
                    name: albumName,
                    directory: albumURL,
                    createdAt: creationDate(albumURL),
                    tracks: tracks
                ))
                totalTracks += tracks.count
            }

            if !albums.isEmpty {
                artists.append(LibraryArtist(name: artistName, albums: albums))
            }
        }

        return MusicLibrary(root: root, artists: artists, totalTracks: totalTracks, scannedAt: Date(), scanIssues: issues)
    }

    private static func scanAlbum(albumURL: URL, artist: String, forRecent: Bool) async -> (String, [LibraryTrack], [String]) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: albumURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        ) else { return (albumURL.lastPathComponent, [], ["Could not read \(albumURL.path)."]) }

        var issues: [String] = []
        let playable = files.filter { url in
            let name = url.lastPathComponent
            if name.hasPrefix("."), url.pathExtension.lowercased() == "icloud",
               AudioFormat.canSync(url.deletingPathExtension().pathExtension) {
                issues.append("Download from iCloud: \(url.path)")
                return false
            }
            guard !name.hasPrefix("."), AudioFormat.canSync(url.pathExtension) else { return false }
            var info = stat()
            guard stat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_size > 0, access(url.path, R_OK) == 0 else {
                issues.append("Could not read \(url.path).")
                return false
            }
            guard (info.st_flags & 0x40000000) == 0 else {
                issues.append("Download from iCloud: \(url.path)")
                return false
            }
            return true
        }

        let folderName = albumURL.lastPathComponent
        let albumName = await embeddedAlbumName(in: playable) ?? folderName
        if albumName != folderName {
            Log.library.debug("album name from tag: \(folderName) → \(albumName)")
        }
        var tracks: [LibraryTrack] = []
        for fileURL in playable {
            let ext = fileURL.pathExtension

            let baseName = fileURL.deletingPathExtension().lastPathComponent
            let (trackNumber, title) = parseFilename(baseName)
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
            let size = UInt64(values?.fileSize ?? 0)

            // The extension can't see inside the container: a 24-bit/96 kHz
            // ALAC and a 256k AAC are both `.m4a`. Probe the ones that could
            // plausibly be out of spec, and reuse that single read for the
            // duration below rather than opening the file twice.
            let probe = AudioFormat.shouldProbe(ext) ? AudioProbe.read(fileURL) : nil
            var format = AudioFormat.sourceFormat(ext: ext, probe: probe)

            // FLAC and friends have no CoreAudio probe, so their rate, depth and
            // length come from the container header instead — one open() per
            // file, and only for files that convert at every ceiling anyway.
            // Natives that pass `alwaysConverts` were already covered by `probe`.
            if format.alwaysConverts, probe == nil {
                let flac = FLACHeader.streamInfo(of: fileURL)
                format.sampleRate = flac.sampleRate
                format.bitDepth = flac.bitDepth
                format.durationMS = flac.durationMS
            }

            // Logged at the strictest rung, which is the superset: anything that
            // converts under any ceiling converts under this one.
            if let probe, format.needsConversion(under: .aac44) {
                Log.library.debug("out of spec at 44.1 kHz AAC: \(fileURL.lastPathComponent) — \(probe.summary)")
            }

            if forRecent, format.durationMS <= 0 {
                format.durationMS = await AudioMetadataReader.read(fileURL).durationMS
                if format.durationMS <= 0, !format.alwaysConverts || ext.lowercased() == "flac" {
                    issues.append("Could not read audio: \(fileURL.path)")
                    continue
                }
            }

            tracks.append(LibraryTrack(
                id: fileURL,
                artist: artist,
                album: albumName,
                trackNumber: trackNumber,
                title: title,
                fileExtension: ext.lowercased(),
                sizeBytes: size,
                fileDate: values?.creationDate ?? values?.contentModificationDate,
                format: format
            ))
        }
        // Sort: by track number ascending (with 0/no-number after), then by name.
        tracks.sort { lhs, rhs in
            switch (lhs.trackNumber, rhs.trackNumber) {
            case (0, 0): return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            case (0, _): return false
            case (_, 0): return true
            default:
                if lhs.trackNumber != rhs.trackNumber { return lhs.trackNumber < rhs.trackNumber }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }
        return (albumName, tracks, issues)
    }

    /// Sample the first two playable files in filename order. Their album tags
    /// must agree before one name replaces the folder name; a missing or
    /// conflicting tag falls back to the folder. Single-track albums need only
    /// their one tag. This avoids opening every file during a library scan.
    private static func embeddedAlbumName(in files: [URL]) async -> String? {
        let sample = files.filter { AudioFormat.canSync($0.pathExtension) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .prefix(2)
        guard let first = sample.first,
              let name = await AudioMetadataReader.albumName(first) else { return nil }
        if sample.count == 2 {
            guard let second = await AudioMetadataReader.albumName(sample[sample.index(after: sample.startIndex)]),
                  name.precomposedStringWithCanonicalMapping == second.precomposedStringWithCanonicalMapping else {
                return nil
            }
        }
        return name
    }

    /// Mirrors the regex from ipod-sync.c:
    ///   `01 - Track Title`  → (1, "Track Title")
    ///   `01. Track Title`   → (1, "Track Title")
    ///   `01 Track Title`    → (1, "Track Title")
    ///   `Track Title`       → (0, "Track Title")
    static func parseFilename(_ base: String) -> (Int, String) {
        var i = base.startIndex
        // Read leading digits.
        var digits = ""
        while i < base.endIndex, base[i].isNumber {
            digits.append(base[i])
            i = base.index(after: i)
        }
        guard let n = Int(digits), !digits.isEmpty else {
            return (0, base)
        }
        // Skip a separator: optional "." or "-" surrounded by spaces, or a single space.
        var j = i
        while j < base.endIndex, base[j].isWhitespace { j = base.index(after: j) }
        if j < base.endIndex, "-.".contains(base[j]) {
            j = base.index(after: j)
            while j < base.endIndex, base[j].isWhitespace { j = base.index(after: j) }
        }
        let title = String(base[j...]).trimmingCharacters(in: .whitespaces)
        return (n, title.isEmpty ? base : title)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func creationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }

    private static func shouldSkip(_ url: URL) -> Bool {
        let n = url.lastPathComponent
        return n.hasPrefix(".") || n.caseInsensitiveCompare("Playlists") == .orderedSame
    }
}
