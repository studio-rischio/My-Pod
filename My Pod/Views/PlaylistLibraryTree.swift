import SwiftUI

/// A library picker with its own checkboxes, separate from the iPod's selections.
struct PlaylistLibraryTree: View {
    let artists: [LibraryArtist]
    let search: String
    @Binding var selection: Set<URL>

    private enum Branch: Hashable {
        case artist(String)
        case album(URL)
    }

    @State private var expanded: Set<Branch> = []
    @State private var collapsedSearchResults: Set<Branch> = []

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var visibleArtists: [LibraryArtist] {
        guard !query.isEmpty else { return artists }
        return artists.compactMap { artist in
            var match = artist
            match.albums = artist.albums.compactMap { album in
                var result = album
                result.tracks = album.tracks.filter {
                    "\($0.title) \(artist.name) \(album.name)".localizedStandardContains(query)
                }
                return result.tracks.isEmpty ? nil : result
            }
            return match.albums.isEmpty ? nil : match
        }
    }

    var body: some View {
        let results = visibleArtists
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(results) { artist in
                    let artistBranch = Branch.artist(artist.id)
                    let artistTracks = artist.albums.flatMap(\.tracks)
                    row(0, branch: artistBranch, title: artist.name, tracks: artistTracks) {
                        PodBrowserIcon(systemImage: "music.mic")
                        Text(artist.name).fontWeight(.medium).lineLimit(1)
                        Spacer()
                        Text("\(artist.trackCount)").treeDetail()
                    }
                    if isExpanded(artistBranch) {
                        ForEach(artist.albums, id: \.directory) { album in
                            let albumBranch = Branch.album(album.directory)
                            row(1, branch: albumBranch, title: album.name, tracks: album.tracks) {
                                PodBrowserIcon(systemImage: "opticaldisc", tint: .indigo)
                                Text(album.name).lineLimit(1)
                                Spacer()
                                Text(size(album.sizeBytes)).treeDetail()
                            }
                            if isExpanded(albumBranch) {
                                ForEach(album.tracks) { track in
                                    row(2, title: track.displayName, tracks: [track]) {
                                        Text(track.displayName).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(track.fileExtension.uppercased())
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(.quaternary))
                                        Text(size(track.sizeBytes)).treeDetail()
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(8)
        }
        .overlay {
            if results.isEmpty {
                Text(query.isEmpty ? "No songs in the library" : "No matching songs")
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: query) { _, _ in collapsedSearchResults.removeAll() }
    }

    private func row<Label: View>(
        _ indent: Int, branch: Branch? = nil, title: String, tracks: [LibraryTrack],
        @ViewBuilder label: () -> Label
    ) -> some View {
        let ids = tracks.map(\.id)
        let count = ids.count(where: selection.contains)
        let state: SelectionCheckState = count == 0 ? .off : count == ids.count ? .on : .mixed
        let chevron = branch.map { branch in
            TreeChevron(isExpanded: isExpanded(branch)) {
                if query.isEmpty {
                    if expanded.remove(branch) == nil { expanded.insert(branch) }
                } else {
                    if collapsedSearchResults.remove(branch) == nil { collapsedSearchResults.insert(branch) }
                }
            }
        }

        let rowLabel = HStack(spacing: 8, content: label)
        return LibraryTreeRowLayout(
            indentLevel: indent, chevron: chevron,
            checkbox: TristateCheckbox(state: state) { toggle(ids, state: state) }
        ) {
            EmptyView()
        } label: {
            Button {
                if let chevron { chevron.toggle() } else { toggle(ids, state: state) }
            } label: {
                rowLabel.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
        }
        .podBrowserRow(highlighted: state != .off)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func toggle(_ ids: [URL], state: SelectionCheckState) {
        if state == .on { selection.subtract(ids) }
        else { selection.formUnion(ids) }
    }

    private func isExpanded(_ branch: Branch) -> Bool {
        query.isEmpty ? expanded.contains(branch) : !collapsedSearchResults.contains(branch)
    }

    private func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }
}

private extension Text {
    func treeDetail() -> some View {
        font(.caption).foregroundStyle(.secondary).monospacedDigit()
    }
}
