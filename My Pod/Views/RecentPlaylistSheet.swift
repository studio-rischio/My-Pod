import SwiftUI

struct RecentPlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    let root: URL
    let store: PlaylistStore
    @State private var preview: RecentPlaylists.Preview?
    @State private var expected: [URL: Data] = [:]
    @State private var error: String?
    @State private var results: [String]?
    @State private var scanning = true
    @State private var saving = false
    @State private var allowPartial = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PodBrowserHeading(title: "Detect Recent Add", systemImage: "clock.arrow.circlepath")
            if scanning {
                ProgressView("Scanning music…")
            } else if let results {
                List(results.indices, id: \.self) { Text(results[$0]) }
                    .listStyle(.inset)
            } else if let preview {
                Text("Latest file date: \(preview.reference.formatted(date: .abbreviated, time: .shortened))")
                List {
                    ForEach(preview.playlists) { playlist in
                        LabeledContent(playlist.name, value: "\(playlist.trackCount) tracks")
                    }
                    if !preview.issues.isEmpty {
                        Section("Items that could not be included") {
                            ForEach(preview.issues.indices, id: \.self) {
                                Text(preview.issues[$0]).textSelection(.enabled)
                            }
                        }
                    }
                }
                .listStyle(.inset)
                if !preview.issues.isEmpty {
                    Toggle("Use the available songs even though the scan was incomplete", isOn: $allowPartial)
                }
                Text("Existing Recent files are backed up before replacement.").foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button(results == nil ? "Cancel" : "Done") { dismiss() }
                    .podCapsuleButton(prominent: results != nil)
                    .keyboardShortcut(.cancelAction).disabled(saving)
                if let preview, results == nil {
                    Button("Update 5 Playlists") { save(preview) }
                        .podCapsuleButton(prominent: true)
                        .keyboardShortcut(.defaultAction)
                        .disabled(saving || (!preview.issues.isEmpty && !allowPartial))
                }
            }
        }
        .padding(20)
        .frame(minWidth: 570, minHeight: 390)
        .interactiveDismissDisabled(saving)
        .task { await load() }
    }

    private func load() async {
        defer { scanning = false }
        let directory = store.directory
        let library = await LibraryScanner.scan(root: root, forRecent: true)
        guard !Task.isCancelled else { return }
        do {
            let draft = try RecentPlaylists.preview(library: library, directory: directory)
            for playlist in draft.playlists {
                if store.playlists.contains(where: { $0.nameKey == playlist.nameKey && $0.fileURL != playlist.fileURL }) {
                    throw PlaylistFileError.message("Another playlist already uses the name \(playlist.name).")
                }
                do { expected[playlist.fileURL] = try Data(contentsOf: playlist.fileURL) }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile {}
            }
            preview = draft
        } catch { self.error = error.localizedDescription }
    }

    private func save(_ preview: RecentPlaylists.Preview) {
        guard preview.playlists.first?.fileURL.deletingLastPathComponent().standardizedFileURL.path ==
                store.directory.standardizedFileURL.path else {
            error = "The playlist folder changed. Reopen Detect Recent Add."
            return
        }
        saving = true
        let originals = expected
        Task {
            results = await Task.detached {
                preview.playlists.map { playlist in
                    do {
                        try PlaylistFiles.save(playlist, expected: originals[playlist.fileURL])
                        return "\(playlist.name): saved \(playlist.trackCount) tracks"
                    } catch { return "\(playlist.name): \(error.localizedDescription)" }
                }
            }.value
            store.reload()
            saving = false
        }
    }
}
