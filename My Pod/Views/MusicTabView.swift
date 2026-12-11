import SwiftUI

struct MusicTabView: View {
    @Bindable var store: MusicLibraryStore

    var body: some View {
        if store.libraryRoot == nil {
            chooseRootEmptyState
        } else {
            HSplitView {
                libraryPane
                    .padding(.leading, 16)
                    .padding(.trailing, 8)
                    .padding(.vertical, 16)
                    .frame(minWidth: 360)
                ScrollView {
                    detailPanel
                }
                .frame(minWidth: 240)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    private var libraryPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                PodBrowserHeading(title: "Music Library", systemImage: "music.note")
                Spacer(minLength: 4)
                switch store.scanState {
                case .ready, .empty: rescanButton
                case .idle, .scanning: EmptyView()
                }
            }
            .padding(12)

            Divider()

            LibraryTreeView(store: store)

            if store.newTrackCount > 0 || store.scanState != .idle {
                Divider()
                scanStatus
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .podDetailCard(inset: 0)
    }

    private var rescanButton: some View {
        Button("Rescan", systemImage: "arrow.clockwise") { store.rescan() }
            .podCapsuleButton()
            .controlSize(.small)
            .fixedSize()
    }

    private var scanStatus: some View {
        HStack(spacing: 8) {
            switch store.scanState {
            case .scanning:
                ProgressView().controlSize(.small)
                Text("Scanning…")
            case .ready(let date):
                Text("Scanned \(date.formatted(.relative(presentation: .numeric)))")
            case .empty:
                Text("No tracks found")
            case .idle:
                EmptyView()
            }
            Spacer(minLength: 4)
            if store.newTrackCount > 0 {
                Label("\(store.newTrackCount) new", systemImage: "circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .imageScale(.small)
                    .monospacedDigit()
                    .help("Tracks in your library that aren't on the iPod yet")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var chooseRootEmptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 56))
                .foregroundStyle(.tertiary)
            Text("No music library selected")
                .font(.title3)
            Text("Pick a Plex-structured folder: Library/Artist/Album/Track")
                .foregroundStyle(.secondary)
            Button("Choose Library Folder…") { pickRoot() }
                .podCapsuleButton(prominent: true)
                .controlSize(.large)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var detailPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            syncSelection
            SelectionInspectorView(store: store)
        }
        .padding(.leading, 8)
        .padding(.trailing, 16)
        .padding(.vertical, 16)
    }

    private var syncSelection: some View {
        VStack(alignment: .leading, spacing: 12) {
            PodDetailHeading(title: "Sync Selection", systemImage: "checkmark.circle")
            Divider()

            HStack {
                Text("Tracks:")
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(store.selectionTrackCount) of \(store.library.totalTracks)")
                    .fontWeight(.medium)
                    .monospacedDigit()
            }
            HStack {
                Text("Size:")
                    .foregroundStyle(.secondary)
                Spacer()
                Text(byteCount(store.selectionSize))
                    .fontWeight(.medium)
                    .monospacedDigit()
            }

            HStack(spacing: 8) {
                Button("Select All") { store.selectAll() }
                    .podCapsuleButton()
                    .disabled(store.library.totalTracks == 0 || store.selectionIsLocked)
                Button("Clear") { store.clearSelection() }
                    .podCapsuleButton()
                    .disabled(store.selectedTrackPaths.isEmpty || store.selectionIsLocked)
            }
            .controlSize(.small)

            if store.selectionIsLocked {
                Text("Syncing your entire music library. Change this in General to pick what syncs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .podDetailCard()
    }

    private func pickRoot() {
        if let url = FolderPicker.chooseLibraryRoot() {
            store.chooseRoot(url)
        }
    }
}

private func byteCount(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
}
