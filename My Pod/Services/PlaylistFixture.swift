import Darwin
import Foundation

/// The UI smoke test runs a separately signed copy with its own preferences,
/// cache and folders. The normal bundle can never enable this mode.
nonisolated enum PlaylistFixture {
    static let root: URL? = {
        guard Bundle.main.bundleIdentifier == "studio.rischio.mypod.playlist-test" else { return nil }
        guard let path = ProcessInfo.processInfo.environment["MYPOD_PLAYLIST_FIXTURE"] else {
            fatalError("Missing playlist fixture path.")
        }
        guard let canonical = realpath(path, nil) else { fatalError("Invalid playlist fixture path.") }
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        let temporary = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        guard root.deletingLastPathComponent().path == temporary.path,
              root.lastPathComponent.hasPrefix("mypod-ui."),
              FileManager.default.fileExists(atPath: root.appendingPathComponent(".fixture").path) else {
            fatalError("Invalid playlist fixture.")
        }
        return root
    }()
}
