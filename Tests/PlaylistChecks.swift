import AVFoundation
import Darwin
import Foundation

@main
struct PlaylistChecks {
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mypod-playlists-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Music")
        let albumFolder = root.appendingPathComponent("Artist/Album")
        try FileManager.default.createDirectory(at: albumFolder, withIntermediateDirectories: true)
        let song = albumFolder.appendingPathComponent("01 - เพลง.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        do {
            let audio = try AVAudioFile(forWriting: song, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
            buffer.frameLength = 44_100
            buffer.floatChannelData![0].initialize(repeating: 0, count: Int(buffer.frameLength))
            try audio.write(from: buffer)
        }

        let corrupt = albumFolder.appendingPathComponent("02 - Corrupt.wav")
        try Data("invalid audio".utf8).write(to: corrupt)
        let cloud = albumFolder.appendingPathComponent(".03 - Cloud.wav.icloud")
        try Data().write(to: cloud)

        let scanned = await LibraryScanner.scan(root: root, forRecent: true)
        precondition(scanned.totalTracks == 1 && scanned.scanIssues.count == 2, "\(scanned.scanIssues)")
        let track = scanned.artists[0].albums[0].tracks[0]
        precondition(track.fileDate != nil && track.format.durationMS == 1000)
        let recent = try RecentPlaylists.preview(library: scanned, directory: folder)
        precondition(recent.playlists.count == 5 && recent.playlists.allSatisfy { $0.trackCount == 1 })
        precondition(recent.issues.count == 2)

        let stamp = ISO8601DateFormatter()
        func dated(_ name: String, _ iso: String) -> LibraryTrack {
            LibraryTrack(id: albumFolder.appendingPathComponent(name), artist: "Artist", album: "Album",
                         trackNumber: 0, title: name, fileExtension: "wav", sizeBytes: 1,
                         fileDate: stamp.date(from: iso)!, format: SourceFormat())
        }
        var calendarLibrary = scanned
        calendarLibrary.artists[0].albums[0].tracks = [
            dated("z.wav", "2024-05-31T12:00:00Z"), dated("a.wav", "2024-05-31T12:00:00Z"),
            dated("monday.wav", "2024-05-27T00:00:00Z"), dated("sunday.wav", "2024-05-26T23:59:59Z"),
            dated("leap.wav", "2024-02-29T12:00:00Z"), dated("before.wav", "2024-02-29T11:59:59Z"),
            dated("prior-year.wav", "2023-12-31T00:00:00Z")
        ]
        let calendar = try RecentPlaylists.preview(library: calendarLibrary, directory: folder, timeZone: TimeZone(secondsFromGMT: 0)!)
        let recentNames = ["01 - This Week", "02 - This Month", "03 - Last 3 Months", "04 - Last 6 Months", "05 - This Year"]
        precondition(calendar.playlists.map(\.name) == recentNames)
        precondition(calendar.playlists.map { $0.fileURL.lastPathComponent } == recentNames.map { $0 + ".m3u8" })
        precondition(calendar.playlists.map(\.trackCount) == [3, 4, 5, 7, 6])
        for playlist in calendar.playlists {
            try PlaylistFiles.save(playlist, expected: nil)
            let parsed = try M3UParser.parse(playlist.fileURL)
            precondition(parsed.entries.map(\.path) == playlist.entries.map(\.path))
        }
        precondition(calendar.playlists[0].entries.map { URL(fileURLWithPath: $0.path).lastPathComponent } ==
                     ["a.wav", "z.wav", "monday.wav"])
        do {
            _ = try RecentPlaylists.preview(library: .empty, directory: folder)
            fatalError("An empty scan must not produce a write plan")
        } catch is PlaylistFileError {}

        let relative = Data("\u{FEFF}#EXTM3U\r\n#EXTINF:1, Artist - เพลง\r\nMusic/Artist/Album/01 - เพลง.wav\r\n".utf8)
        let imported = try M3UParser.parse(relative, relativeTo: folder)
        let legacy = try M3UParser.parse(relative)
        precondition(imported.entries[0].path == song.path)
        precondition(legacy.entries[0].resolvedURL(libraryRoot: folder).path == song.path)
        precondition(imported.entries[0].extendedInfo == "1, Artist - เพลง")

        var manual = Playlist(id: UUID(), name: "Test", entries: imported.entries,
                              fileURL: folder.appendingPathComponent("Test.m3u8"))
        try PlaylistFiles.save(manual, expected: nil)
        let original = try Data(contentsOf: manual.fileURL)
        precondition(String(decoding: original, as: UTF8.self).hasPrefix("#EXTM3U\n"))
        manual.entries.append(PlaylistEntry(path: "/missing.wav"))
        try PlaylistFiles.save(manual, expected: original)
        let updated = try Data(contentsOf: manual.fileURL)
        let backup = try Data(contentsOf: manual.fileURL.appendingPathExtension("bak"))
        precondition(backup == original && updated != original)
        do {
            try PlaylistFiles.save(manual, expected: original)
            fatalError("A stale draft must not replace the current file")
        } catch is PlaylistFileError {}
        manual.entries.reverse()
        try PlaylistFiles.save(manual, expected: updated)
        let secondBackup = try Data(contentsOf: manual.fileURL.appendingPathExtension("bak.1"))
        let reread = try M3UParser.parse(manual.fileURL)
        precondition(secondBackup == updated && reread.entries.map(\.path) == ["/missing.wav", song.path])
        print("Playlist checks passed: synthetic WAV scan, five Recent windows, import, reorder, backups, and stale drafts.")
    }
}
