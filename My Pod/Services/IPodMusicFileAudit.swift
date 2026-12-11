import Foundation

nonisolated struct IPodMusicFileAudit: Sendable {
    struct Reference: Sendable {
        let title: String
        let path: String
    }

    let missing: [String]
    let unreferenced: [String]
    let issues: [String]

    static func inspect(mount: URL, music: URL, references: [Reference]) throws -> Self {
        let manager = FileManager.default
        let musicPath = music.standardizedFileURL.path
        let volume = try mount.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        func key(_ path: String) -> String {
            let normalized = path.precomposedStringWithCanonicalMapping
            return volume.volumeSupportsCaseSensitiveNames == false ? normalized.lowercased() : normalized
        }

        let prefix = key(musicPath + "/")
        guard key(music.resolvingSymlinksInPath().path) == key(musicPath),
              try music.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: musicPath])
        }

        var issues: [String] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let files = manager.enumerator(at: music, includingPropertiesForKeys: keys,
                                             options: [.skipsHiddenFiles], errorHandler: { url, _ in
            issues.append("Couldn't scan \(url.path)")
            return true
        }) else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: musicPath])
        }

        var present: [String: URL] = [:]
        for case let file as URL in files {
            try Task.checkCancellation()
            do {
                let values = try file.resourceValues(forKeys: Set(keys))
                if values.isSymbolicLink == true { files.skipDescendants() }
                if values.isRegularFile == true, values.isSymbolicLink != true {
                    let canonical = file.standardizedFileURL
                    present[key(canonical.path)] = canonical
                }
            } catch {
                issues.append("Couldn't inspect \(file.path)")
            }
        }

        let completeScan = issues.isEmpty
        var referenced = Set<String>()
        var missing: [String] = []
        for track in references {
            try Task.checkCancellation()
            let parts = track.path.split(separator: ":")
            let label = track.title.isEmpty ? track.path : track.title
            guard !parts.isEmpty, parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.contains("/") }) else {
                issues.append("Invalid music path for \(label.isEmpty ? "an unnamed track" : label)")
                continue
            }
            let path = mount.appendingPathComponent(parts.joined(separator: "/")).standardizedFileURL.path
            let pathKey = key(path)
            guard pathKey.hasPrefix(prefix) else {
                issues.append("Music path outside the music folder for \(label)")
                continue
            }
            referenced.insert(pathKey)
            if completeScan, present[pathKey] == nil {
                if !manager.fileExists(atPath: path) {
                    missing.append("\(label) · \(track.path)")
                } else {
                    issues.append("Couldn't verify the music file for \(label)")
                }
            }
        }

        let unreferenced = issues.isEmpty ? present.compactMap { path, file -> String? in
            guard !referenced.contains(path),
                  AudioFormat.canSync(file.pathExtension) else { return nil }
            return String(file.path.dropFirst(musicPath.count + 1))
        } : []
        return Self(missing: missing.sorted(), unreferenced: unreferenced.sorted(), issues: issues.sorted())
    }
}
