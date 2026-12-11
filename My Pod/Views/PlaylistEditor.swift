import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PlaylistDraft: Identifiable {
    let id = UUID()
    let name: String
    let entries: [PlaylistEntry]
    let directory: URL
    var original: Playlist?
    var originalBytes: Data?
}

struct PlaylistEditor: View {
    @Environment(\.dismiss) private var dismiss
    let draft: PlaylistDraft
    let store: PlaylistStore
    private let libraryRoot: URL
    private let artists: [LibraryArtist]
    private let tracks: [LibraryTrack]
    private let tracksByPath: [String: LibraryTrack]
    @FocusState private var focus: Field?
    private enum Field { case name, search }
    @State private var name: String
    @State private var entries: [PlaylistEntry]
    @State private var search = ""
    @State private var songs: Set<URL> = []
    @State private var selected: Set<UUID> = []
    @State private var problem: String?
    @State private var confirmSave = false
    @State private var saving = false

    init(draft: PlaylistDraft, store: PlaylistStore, library: MusicLibrary) {
        self.draft = draft
        self.store = store
        libraryRoot = library.root
        artists = library.artists
        let tracks = library.artists.flatMap(\.albums).flatMap(\.tracks)
        self.tracks = tracks
        tracksByPath = Dictionary(tracks.map { ($0.url.standardizedFileURL.path, $0) },
                                  uniquingKeysWith: { first, _ in first })
        _name = State(initialValue: draft.name)
        _entries = State(initialValue: draft.entries)
    }

    private var editingOriginal: Bool {
        draft.original?.name == name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            HSplitView {
                libraryPane
                    .padding(.trailing, 8)
                    .frame(minWidth: 340, idealWidth: 410)
                playlistPane
                    .padding(.leading, 8)
                    .frame(minWidth: 300, idealWidth: 340)
            }
            .frame(maxHeight: .infinity)
            footer
        }
        .padding(20)
        .frame(minWidth: 760, minHeight: 490)
        .defaultFocus($focus, draft.original == nil ? .name : .search)
        .interactiveDismissDisabled()
        .confirmationDialog("Replace this playlist? A backup will be saved.", isPresented: $confirmSave) {
            Button("Back Up and Replace", action: save)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            PodBrowserHeading(
                title: draft.original == nil ? "New Playlist" : "Edit Playlist",
                systemImage: "music.note.list"
            )
            HStack(spacing: 12) {
                Text("Playlist name")
                TextField("Playlist name", text: $name)
                    .labelsHidden()
                    .focused($focus, equals: .name)
            }
        }
    }

    private var libraryPane: some View {
        VStack(spacing: 0) {
            paneHeading("Music Library", icon: "music.note")
            Divider()
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search songs, artists, and albums", text: $search)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .search)
                    .onExitCommand {
                        if !search.isEmpty { search = "" }
                        else { dismiss() }
                    }
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Clear search")
                    .accessibilityLabel("Clear Search")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.quaternary, in: .capsule)
            .padding(8)
            Divider()
            PlaylistLibraryTree(artists: artists, search: search, selection: $songs)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 8) {
                Text("\(songs.count) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button(action: add) {
                    Label("Add to Playlist", systemImage: "arrow.right")
                        .labelStyle(.titleAndIcon)
                }
                .podCapsuleButton()
                .disabled(songs.isEmpty)
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
        }
        .podDetailCard(inset: 0)
    }

    private var playlistPane: some View {
        VStack(spacing: 0) {
            paneHeading("Playlist", icon: "music.note.list", detail: songCount)
            Divider()
            Group {
                if entries.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "music.note.list")
                            .font(.title)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("No songs yet").font(.headline)
                        Text("Select songs in Music Library, then click Add to Playlist.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $selected) {
                        ForEach(entries) { entry in
                            entryRow(entry).tag(entry.id)
                        }
                        .onMove { entries.move(fromOffsets: $0, toOffset: $1) }
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 8) {
                Button("Remove") {
                    entries.removeAll { selected.contains($0.id) }
                    selected.removeAll()
                }
                .podCapsuleButton()
                .help("Remove the selected songs from this playlist")
                .disabled(selected.isEmpty)
                Spacer()
                Button { move(-1) } label: { Image(systemName: "arrow.up") }
                    .podCapsuleButton()
                    .accessibilityLabel("Move Up")
                    .help("Move the selected song up")
                    .disabled(!canMove(-1))
                Button { move(1) } label: { Image(systemName: "arrow.down") }
                    .podCapsuleButton()
                    .accessibilityLabel("Move Down")
                    .help("Move the selected song down")
                    .disabled(!canMove(1))
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
        }
        .podDetailCard(inset: 0)
    }

    private func paneHeading(_ title: String, icon: String, detail: String? = nil) -> some View {
        HStack(spacing: 8) {
            PodBrowserHeading(title: title, systemImage: icon)
            Spacer()
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .textSelection(.enabled)
            }
            Spacer()
            Button("Cancel") { dismiss() }
                .podCapsuleButton()
                .keyboardShortcut(.cancelAction)
                .disabled(saving)
            Button(draft.original != nil && !editingOriginal ? "Save a Copy" : "Save Playlist") {
                if editingOriginal { confirmSave = true } else { save() }
            }
            .podCapsuleButton(prominent: true)
            .keyboardShortcut(.defaultAction)
            .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var songCount: String {
        entries.count == 1 ? "1 song" : "\(entries.count) songs"
    }

    private func entryRow(_ entry: PlaylistEntry) -> some View {
        let path = absolute(entry)
        let track = tracksByPath[path]
        return HStack(spacing: 8) {
            PodBrowserIcon(systemImage: "music.note", tint: .indigo)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.displayTitle)
                    .lineLimit(1)
                if let track {
                    Text("\(track.artist) — \(track.album)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(FileManager.default.fileExists(atPath: path) ? "Outside the scanned library" : "File missing")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .help(entry.path)
        .contextMenu { Button("Relink…") { relink(entry) } }
    }

    private func absolute(_ entry: PlaylistEntry) -> String {
        entry.resolvedURL(libraryRoot: libraryRoot).standardizedFileURL.path
    }

    private func add() {
        var existing = Set(entries.map(absolute))
        for track in tracks where songs.contains(track.id) && existing.insert(track.url.standardizedFileURL.path).inserted {
            entries.append(RecentPlaylists.entry(for: track))
        }
        songs.removeAll()
    }

    private var selectedIndex: Int? {
        guard selected.count == 1 else { return nil }
        return entries.firstIndex { selected.contains($0.id) }
    }

    private func canMove(_ offset: Int) -> Bool {
        selectedIndex.map { entries.indices.contains($0 + offset) } ?? false
    }

    private func move(_ offset: Int) {
        guard let index = selectedIndex, canMove(offset) else { return }
        entries.swapAt(index, index + offset)
    }

    private func relink(_ entry: PlaylistEntry) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        guard panel.runModal() == .OK, let url = panel.url,
              let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].path = url.path
        entries[index].extendedInfo = tracks.first { $0.url.path == url.path }.flatMap { RecentPlaylists.entry(for: $0).extendedInfo }
    }

    private func save() {
        do {
            guard store.directory == draft.directory else {
                throw PlaylistFileError.message("The playlist folder changed. Reopen the editor.")
            }
            let clean = try PlaylistFiles.validatedName(name)
            let destination = editingOriginal ? draft.original?.fileURL : nil
            if destination == nil {
                let key = Playlist.nameKey(clean)
                guard !RecentPlaylists.names.contains(where: { Playlist.nameKey($0) == key }),
                      !store.playlists.contains(where: { $0.nameKey == key }) else {
                    throw PlaylistFileError.message("This name is already used or reserved for Recent.")
                }
            }
            let url = destination ?? draft.directory.appendingPathComponent(clean).appendingPathExtension("m3u8")
            let outputEntries = destination == nil ? entries.map { entry in
                guard !entry.isAbsolute, !entry.path.contains("://"), libraryRoot.path != "/" else { return entry }
                var copy = entry
                copy.path = absolute(entry)
                return copy
            } : entries
            let playlist = Playlist(id: UUID(), name: clean, entries: outputEntries, fileURL: url)
            let expected = editingOriginal ? draft.originalBytes : nil
            saving = true
            Task {
                do {
                    try await Task.detached { try PlaylistFiles.save(playlist, expected: expected) }.value
                    store.reload()
                    dismiss()
                } catch {
                    problem = error.localizedDescription
                    saving = false
                }
            }
        } catch { problem = error.localizedDescription }
    }
}
