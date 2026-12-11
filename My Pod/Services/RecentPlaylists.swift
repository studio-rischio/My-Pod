import Foundation

nonisolated enum RecentPlaylists {
    static let names = [
        "01 - This Week",
        "02 - This Month",
        "03 - Last 3 Months",
        "04 - Last 6 Months",
        "05 - This Year"
    ]

    struct Preview: Identifiable, Sendable {
        let id = UUID()
        let reference: Date
        let playlists: [Playlist]
        let issues: [String]
    }

    static func entry(for track: LibraryTrack) -> PlaylistEntry {
        let ms = track.format.durationMS
        let seconds = ms > 0 ? Int((Double(ms) / 1000).rounded(.toNearestOrEven)) : -1
        return PlaylistEntry(path: track.url.path, extendedInfo: "\(seconds), \(track.artist) - \(track.title)")
    }

    static func preview(library: MusicLibrary, directory: URL, timeZone: TimeZone = .current) throws -> Preview {
        var issues = library.scanIssues
        let tracks = library.artists.flatMap(\.albums).flatMap(\.tracks)
        let dated = tracks.compactMap { track -> (LibraryTrack, Date)? in
            guard let date = track.fileDate else {
                issues.append("File date unavailable: \(track.url.path)")
                return nil
            }
            return (track, date)
        }.sorted { lhs, rhs in
            lhs.1 == rhs.1 ? lhs.0.url.path.utf8.lexicographicallyPrecedes(rhs.0.url.path.utf8) : lhs.1 > rhs.1
        }
        guard let reference = dated.first?.1 else {
            throw PlaylistFileError.message("No dated music files were found. Existing Recent playlists were preserved.")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        let starts = [
            calendar.dateInterval(of: .weekOfYear, for: reference)?.start,
            calendar.dateInterval(of: .month, for: reference)?.start,
            calendar.date(byAdding: .month, value: -3, to: reference),
            calendar.date(byAdding: .month, value: -6, to: reference),
            calendar.dateInterval(of: .year, for: reference)?.start
        ]
        let playlists = try zip(names, starts).map { name, start in
            guard let start else { throw PlaylistFileError.message("Could not calculate the dates for \(name).") }
            return Playlist(id: UUID(), name: name, entries: dated.filter { $0.1 >= start }.map { entry(for: $0.0) },
                            fileURL: directory.appendingPathComponent(name).appendingPathExtension("m3u8"))
        }
        return Preview(reference: reference, playlists: playlists, issues: issues)
    }
}
