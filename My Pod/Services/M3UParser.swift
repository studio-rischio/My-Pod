import Foundation

nonisolated enum M3UParser {
    struct Parsed {
        var name: String?
        var entries: [PlaylistEntry]
    }

    static func parse(_ url: URL, relativeTo base: URL? = nil) throws -> Parsed {
        try parse(Data(contentsOf: url), relativeTo: base)
    }

    static func parse(_ data: Data, relativeTo base: URL? = nil) throws -> Parsed {
        guard var text = String(data: data, encoding: .utf8) else {
            throw PlaylistFileError.message("The playlist is not valid UTF-8.")
        }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        var result = Parsed(name: nil, entries: [])
        var info: String?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            if line.uppercased().hasPrefix("#PLAYLIST:") {
                result.name = String(line.dropFirst(10)).trimmingCharacters(in: .whitespaces)
            } else if line.uppercased().hasPrefix("#EXTINF:") {
                info = String(line.dropFirst(8))
            } else if !line.hasPrefix("#") {
                var path = line
                if let base, !path.hasPrefix("/"), !path.contains("://") {
                    path = base.appendingPathComponent(path).standardizedFileURL.path
                }
                result.entries.append(PlaylistEntry(path: path, extendedInfo: info))
                info = nil
            }
        }
        return result
    }

    static func encoded(_ playlist: Playlist) throws -> Data {
        func singleLine(_ text: String) -> String {
            String(text.map { $0.isNewline ? " " : $0 })
        }
        var lines = ["#EXTM3U", "#PLAYLIST:\(singleLine(playlist.name))"]
        for entry in playlist.entries {
            guard !entry.path.isEmpty, !entry.path.hasPrefix("#"), !entry.path.contains(where: \.isNewline) else {
                throw PlaylistFileError.message("An entry has a path that cannot be written to an M3U playlist.")
            }
            if let info = entry.extendedInfo {
                lines.append("#EXTINF:\(singleLine(info))")
            } else if playlist.fileURL.pathExtension.lowercased() == "m3u8" {
                lines.append("#EXTINF:-1, \(singleLine(entry.displayTitle))")
            }
            lines.append(entry.path)
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    static func write(_ playlist: Playlist) throws {
        try encoded(playlist).write(to: playlist.fileURL, options: .atomic)
    }
}
