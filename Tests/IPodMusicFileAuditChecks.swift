import Foundation

@main
struct IPodMusicFileAuditChecks {
    static func main() throws {
        let manager = FileManager.default
        let mount = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .resolvingSymlinksInPath()
        defer { try? manager.removeItem(at: mount) }
        let music = mount.appendingPathComponent("iPod_Control/Music", isDirectory: true)
        let folder = music.appendingPathComponent("F00", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let kept = folder.appendingPathComponent("keep.m4a")
        let extra = folder.appendingPathComponent("extra.mp3")
        try Data([1]).write(to: kept)
        try Data([2]).write(to: extra)

        let references: [IPodMusicFileAudit.Reference] = [
            .init(title: "Keep", path: ":iPod_Control:Music:F00:keep.m4a"),
            .init(title: "Missing", path: ":iPod_Control:Music:F00:missing.m4a")
        ]
        let report = try IPodMusicFileAudit.inspect(mount: mount, music: music, references: references)
        precondition(report.issues.isEmpty, report.issues.joined(separator: ", "))
        precondition(report.missing.count == 1 && report.missing[0].hasPrefix("Missing"))
        precondition(report.unreferenced == ["F00/extra.mp3"], String(describing: report.unreferenced))

        let partial = try IPodMusicFileAudit.inspect(
            mount: mount, music: music,
            references: references + [.init(title: "Invalid", path: ":iPod_Control:..:outside.m4a")]
        )
        precondition(partial.issues.count == 1 && partial.unreferenced.isEmpty)
        let keptData = try Data(contentsOf: kept)
        let extraData = try Data(contentsOf: extra)
        precondition(keptData == Data([1]) && extraData == Data([2]))
        print("Read-only music file audit checks passed")
    }
}
