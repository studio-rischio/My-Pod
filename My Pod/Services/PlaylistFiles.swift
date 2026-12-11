import Darwin
import Foundation

nonisolated enum PlaylistFileError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): text }
    }
}

nonisolated enum PlaylistFiles {
    static func validatedName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..", !name.hasPrefix("."),
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil else {
            throw PlaylistFileError.message("Enter a playlist name without slashes, colons, or control characters.")
        }
        return name
    }

    /// A nil expected value creates a new file. An edit must match the bytes
    /// read when its draft was opened.
    static func save(_ playlist: Playlist, expected: Data?) throws {
        let data = try M3UParser.encoded(playlist)
        let url = playlist.fileURL
        let directory = url.deletingLastPathComponent()
        let lock = directory.appendingPathComponent(".\(url.lastPathComponent).lock")
        let fd = open(lock.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else {
            throw PlaylistFileError.message("Could not lock \(url.lastPathComponent) for writing (errno \(errno)).")
        }
        close(fd)
        defer { try? FileManager.default.removeItem(at: lock) }

        var attributes = stat()
        let exists = lstat(url.path, &attributes) == 0
        if !exists && errno != ENOENT {
            throw PlaylistFileError.message("Could not check \(url.lastPathComponent).")
        }
        if exists {
            guard (attributes.st_mode & S_IFMT) == S_IFREG else {
                throw PlaylistFileError.message("Choose a regular playlist file.")
            }
            guard let expected, try Data(contentsOf: url) == expected else {
                throw PlaylistFileError.message("\(url.lastPathComponent) already exists or changed. Reopen it before saving.")
            }
            guard data != expected else { return }
            try backup(expected, of: url)
            try data.write(to: url, options: .atomic)
        } else if expected != nil {
            throw PlaylistFileError.message("\(url.lastPathComponent) was removed. Reopen the playlist folder.")
        } else {
            // Publish the complete file with an exclusive link so a competing
            // create cannot be overwritten even if it doesn't honor our lock.
            let temp = directory.appendingPathComponent(".mypod-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temp) }
            try data.write(to: temp, options: .withoutOverwriting)
            guard link(temp.path, url.path) == 0 else {
                throw PlaylistFileError.message("Could not create \(url.lastPathComponent) (errno \(errno)).")
            }
        }
    }

    private static func backup(_ data: Data, of url: URL) throws {
        for index in 0..<10_000 {
            let suffix = index == 0 ? "bak" : "bak.\(index)"
            do {
                try data.write(to: url.appendingPathExtension(suffix), options: .withoutOverwriting)
                return
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw PlaylistFileError.message("No backup filename is available for \(url.lastPathComponent).")
    }
}
