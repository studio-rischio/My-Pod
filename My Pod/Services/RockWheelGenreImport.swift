import Foundation

/// RockWheel 2.2.1 can repeat an import of the same iTunesDB while retaining
/// playback statistics. Request that pass only when its existing library is
/// a complete match for the Apple database and has missing genres to fill.
nonisolated enum RockWheelGenreImport {
    enum Result: Equatable, Sendable {
        case unsupported, deferred, complete, stalled
        case scheduled(Int)
    }

    private struct AppleTrack {
        let genre: String
    }

    static func supports(_ mount: URL) -> Bool {
        let rockbox = mount.appendingPathComponent(".rockbox", isDirectory: true)
        guard (try? rockbox.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]))
            .map({ $0.isDirectory == true && $0.isSymbolicLink == false }) == true,
              let info = read(rockbox.appendingPathComponent("rockbox-info.txt")),
              let description = String(data: info, encoding: .utf8),
              description.split(whereSeparator: \.isNewline).contains("Version: 2.2.1"),
              let index = read(rockbox.appendingPathComponent("database_idx.tcd")),
              index.starts(with: [0x03, 0x44, 0x57, 0x52]) else { return false }
        return true
    }

    static func schedule(on mount: URL, previousCount: Int?) throws -> Result {
        guard supports(mount) else { return .unsupported }
        let rockbox = mount.appendingPathComponent(".rockbox", isDirectory: true)
        let apple = mount.appendingPathComponent("iPod_Control/iTunes/iTunesDB")
        let marker = rockbox.appendingPathComponent("itunesdb_imported.dat")
        let state = rockbox.appendingPathComponent("itunesdb.dat")
        let savedTags = rockbox.appendingPathComponent("itunesdb_tags.dat")

        let pendingFiles = ["itunesdb_pending.dat", "itunesdb_progress.dat", "database_tmp.tcd"]
        guard pendingFiles.allSatisfy({ !FileManager.default.fileExists(atPath: rockbox.appendingPathComponent($0).path) }),
              let db = read(apple), let tracks = appleTracks(db),
              let date = try? apple.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              let imported = read(state), let cached = read(savedTags),
              imported.starts(with: Data("RBIT".utf8)), cached.starts(with: Data("RBTG".utf8)),
              word(imported, 4) == 1, word(cached, 4) == 1,
              word(imported, 8) == db.count, word(cached, 8) == db.count,
              word(imported, 16) == tracks.count, word(cached, 16) == tracks.count,
              20 + 16 * tracks.count == imported.count,
              32 + 16 * tracks.count == cached.count,
              let stamp = word(imported, 12), stamp == word(cached, 12),
              sameFATTime(stamp, date: date),
              let record = read(marker), record.count == 12,
              let pass = word(record, 4), [1, 2].contains(pass),
              let index = read(rockbox.appendingPathComponent("database_idx.tcd")),
              let paths = strings(rockbox.appendingPathComponent("database_4.tcd")),
              let genres = strings(rockbox.appendingPathComponent("database_2.tcd")),
              let count = missingCount(index: index, paths: paths, genres: genres, tracks: tracks) else {
            return .deferred
        }

        if count == 0 { return .complete }
        // Until RockWheel completes the armed pass, a USB reconnect can still
        // show the old index. Keep the request pending in that case.
        if pass == 1 { return .scheduled(count) }
        guard previousCount.map({ count < $0 }) ?? true else { return .stalled }

        // Recheck the files used to decide whether this is the same import.
        // Never replace a marker that RockWheel or a second app has updated.
        guard read(marker) == record, read(state) == imported, read(savedTags) == cached,
              read(apple) == db,
              read(rockbox.appendingPathComponent("database_idx.tcd")) == index,
              pendingFiles.allSatisfy({ !FileManager.default.fileExists(atPath: rockbox.appendingPathComponent($0).path) })
        else { return .deferred }
        var request = record
        request[4] = 1
        try request.write(to: marker, options: .atomic)
        return .scheduled(count)
    }

    private static func read(_ url: URL) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size <= 32 * 1024 * 1024 else { return nil }
        return try? Data(contentsOf: url)
    }

    private static func sameFATTime(_ stamp: Int, date: Date) -> Bool {
        // RockWheel stores the FAT wall-clock time, while macOS supplies an
        // absolute timestamp. FAT modification times have two-second resolution.
        let local = date.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: date))
        return abs(Double(stamp) - local) < 2
    }

    private static func word(_ data: Data, _ offset: Int) -> Int? {
        guard offset >= 0, offset <= data.count - 4 else { return nil }
        return Int(data.withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        })
    }

    private static func appleTracks(_ data: Data) -> [String: AppleTrack]? {
        guard data.starts(with: Data("mhbd".utf8)), word(data, 8) == data.count,
              let header = word(data, 4), header >= 20 else { return nil }
        var section = header
        while section < data.count {
            guard let chunk = chunk(data, at: section, type: "mhsd", limit: data.count) else { return nil }
            if word(data, section + 12) == 1 {
                let list = section + chunk.header
                guard data[list..<min(list + 4, chunk.end)].elementsEqual("mhlt".utf8),
                      let listHeader = word(data, list + 4), listHeader >= 12,
                      let count = word(data, list + 8), count <= (chunk.end - list) / 20 else { return nil }
                var position = list + listHeader
                var tracks: [String: AppleTrack] = [:]
                for _ in 0..<count {
                    guard let track = Self.chunk(data, at: position, type: "mhit", limit: chunk.end),
                          let children = word(data, position + 12),
                          children <= (track.end - position - track.header) / 16 else { return nil }
                    var child = position + track.header
                    var path: String?
                    var genre = ""
                    for _ in 0..<children {
                        guard let tag = Self.chunk(data, at: child, type: "mhod", limit: track.end) else { return nil }
                        let kind = word(data, child + 12)
                        if kind == 2 || kind == 5 {
                            guard tag.end - child >= 40, word(data, child + 24) == 1,
                                  let length = word(data, child + 28), length % 2 == 0,
                                  length <= tag.end - child - 40,
                                  let value = String(data: data[(child + 40)..<(child + 40 + length)],
                                                     encoding: .utf16LittleEndian) else { return nil }
                            if kind == 2 { path = value.replacingOccurrences(of: ":", with: "/") }
                            else { genre = value.trimmingCharacters(in: .whitespacesAndNewlines) }
                        }
                        child = tag.end
                    }
                    guard child == track.end, let key = path.flatMap(normalizePath), tracks[key] == nil
                    else { return nil }
                    tracks[key] = AppleTrack(genre: genre)
                    position = track.end
                }
                return position == chunk.end ? tracks : nil
            }
            section = chunk.end
        }
        return nil
    }

    private static func chunk(_ data: Data, at start: Int, type: String, limit: Int) -> (header: Int, end: Int)? {
        guard start >= 0, start <= limit - 12, data[start..<(start + 4)].elementsEqual(type.utf8),
              let header = word(data, start + 4), let size = word(data, start + 8),
              header >= 12, size >= header, size <= limit - start else { return nil }
        return (header, start + size)
    }

    private static func strings(_ url: URL) -> [Int: String]? {
        guard let data = read(url), data.starts(with: [0x03, 0x44, 0x57, 0x52]),
              let count = word(data, 8), count <= (data.count - 12) / 8 else { return nil }
        var offset = 12
        var values: [Int: String] = [:]
        for _ in 0..<count {
            guard let length = word(data, offset), length > 0, length <= data.count - offset - 8,
                  let value = String(data: Data(data[(offset + 8)..<(offset + 8 + length)].prefix { $0 != 0 }),
                                     encoding: .utf8) else { return nil }
            values[offset] = value
            offset += 8 + length
        }
        return offset == data.count ? values : nil
    }

    private static func normalizePath(_ path: String) -> String? {
        let relative = path.hasPrefix("/<HDD0>/") ? String(path.dropFirst(7)) : path
        let key = relative.lowercased()
        return key.hasPrefix("/ipod_control/music/") ? key : nil
    }

    private static func missingCount(
        index: Data, paths: [Int: String], genres: [Int: String], tracks: [String: AppleTrack]
    ) -> Int? {
        guard index.starts(with: [0x03, 0x44, 0x57, 0x52]), let count = word(index, 8),
              32 + count * 104 == index.count else { return nil }
        var seen = Set<String>()
        var missing = 0
        for record in 0..<count {
            let offset = 32 + record * 104
            guard let flags = word(index, offset + 100) else { return nil }
            if flags & 1 != 0 { continue }
            guard let pathOffset = word(index, offset + 16), let path = paths[pathOffset],
                  let key = normalizePath(path), let track = tracks[key], seen.insert(key).inserted,
                  let genreOffset = word(index, offset + 8), let genre = genres[genreOffset] else { return nil }
            if !track.genre.isEmpty && (genre.isEmpty || genre == "<Untagged>") { missing += 1 }
        }
        return seen.count == tracks.count ? missing : nil
    }
}
