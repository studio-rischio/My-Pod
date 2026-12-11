import SwiftUI

private enum BetaTab: String, CaseIterable, Identifiable {
    case general = "General"
    case music = "Music"
    case playlists = "Playlists"
    case manual = "Manual"

    var id: Self { self }

    var icon: String {
        switch self {
        case .general: "info.circle"
        case .music: "music.note"
        case .playlists: "music.note.list"
        case .manual: "hand.draw"
        }
    }
}

private enum Management: String, CaseIterable, Identifiable {
    case library = "Library mode"
    case manual = "Manual mode"

    var id: Self { self }
}

struct BetaContentView: View {
    @State private var tab: BetaTab = .general
    @State private var management: Management = .library
    @State private var connected = true
    @State private var albumSelection: Set<String> = ["Night Signals", "Coastal Lines"]
    @State private var playlistSelection: Set<String> = ["Late Night Drive"]
    @State private var queued = false
    @State private var plan: BetaSyncPlan?

    @Namespace private var activeTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let albums: [SampleItem] = [
        .init("Night Signals", detail: "Harbor Lights", tracks: 10, tint: .indigo),
        .init("Coastal Lines", detail: "Sunday Transit", tracks: 8, tint: .teal),
        .init("Soft Focus", detail: "Julian Park", tracks: 6, tint: .purple)
    ]

    private let playlists: [SampleItem] = [
        .init("Late Night Drive", detail: "Library playlist", tracks: 10, tint: .purple),
        .init("Sunday Morning", detail: "Library playlist", tracks: 8, tint: .teal)
    ]

    private var tabs: [BetaTab] {
        management == .manual ? [.general, .manual] : [.general, .music, .playlists]
    }

    private var actionTitle: String { management == .manual ? "Transfer" : "Sync" }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                deviceHeader
                navigation
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
            .background {
                LinearGradient(
                    colors: [.blue.opacity(0.09), .blue.opacity(0.02), .indigo.opacity(0.10)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }

            Divider()

            ScrollView {
                Group {
                    switch tab {
                    case .general:
                        general
                    case .music:
                        sampleList("Music Library", items: albums, selection: $albumSelection, icon: "music.note")
                    case .playlists:
                        sampleList("Playlists", items: playlists, selection: $playlistSelection, icon: "music.note.list")
                    case .manual:
                        manual
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxHeight: .infinity)

            Divider()

            footer
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(minWidth: 680, minHeight: 416)
        .onChange(of: management) {
            if !tabs.contains(tab) { tab = .general }
        }
        .sheet(item: $plan) { plan in
            BetaSyncSheet(plan: plan) {
                if plan.manual { queued = false }
            }
        }
    }

    private var deviceHeader: some View {
        HStack(spacing: 16) {
            Image(systemName: connected ? "ipod" : "cable.connector")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.blue.gradient)
                .frame(width: 44)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(connected ? "iPod classic" : "No sample iPod connected")
                    .font(.title2.weight(.semibold))
                Text(connected ? "7th generation · 160 GB · 4,218 tracks" : "Connect the sample iPod to try Sync.")
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Label(
                connected ? "Sample iPod · Connected" : "Sample iPod · Disconnected",
                systemImage: connected ? "checkmark.circle.fill" : "circle"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
            .symbolRenderingMode(.hierarchical)

            Button {
                connected.toggle()
            } label: {
                Label(connected ? "Eject" : "Connect", systemImage: connected ? "eject.fill" : "cable.connector")
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .help(connected ? "Eject the sample iPod" : "Connect the sample iPod")
        }
    }

    private var navigation: some View {
        HStack(spacing: 4) {
            ForEach(tabs) { item in
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) { tab = item }
                } label: {
                    Label(item.rawValue, systemImage: item.icon)
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background {
                            if tab == item {
                                Capsule()
                                    .fill(Color.accentColor.opacity(0.16))
                                    .overlay {
                                        Capsule().strokeBorder(Color.accentColor.opacity(0.16), lineWidth: 1)
                                    }
                                    .matchedGeometryEffect(id: "selection", in: activeTab)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
                .help(item.rawValue)
            }
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Main tabs")
    }

    private var general: some View {
        HStack(alignment: .top, spacing: 16) {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    detail("Volume", connected ? "/Volumes/SAMPLE IPOD" : "—")
                    detail("Capacity", connected ? "160 GB" : "—")
                    detail("Tracks on iPod", connected ? "4,218" : "—")
                }
                .padding(12)
            } label: {
                Label("Device", systemImage: "internaldrive")
            }
            .frame(maxWidth: .infinity)

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    detail("Music folder", "Music / Library")
                    detail("Audio quality", "ALAC · 48 kHz")
                    Divider()
                    Picker("Management", selection: $management) {
                        ForEach(Management.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.radioGroup)
                }
                .padding(12)
            } label: {
                Label("Library", systemImage: "folder")
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).fontWeight(.medium)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func sampleList(
        _ title: String,
        items: [SampleItem],
        selection: Binding<Set<String>>,
        icon: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            GroupBox {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        if item.id != items.first?.id { Divider() }
                        sampleRow(item, icon: icon, selection: selection)
                    }
                }
                .padding(.horizontal, 8)
            }
        }
    }

    private func sampleRow(
        _ item: SampleItem,
        icon: String,
        selection: Binding<Set<String>>
    ) -> some View {
        Toggle(isOn: Binding(
            get: { selection.wrappedValue.contains(item.id) },
            set: { selected in
                if selected { selection.wrappedValue.insert(item.id) }
                else { selection.wrappedValue.remove(item.id) }
            }
        )) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(item.tint)
                    .frame(width: 32, height: 32)
                    .background(item.tint.opacity(0.12), in: .rect(cornerRadius: 8))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.id).fontWeight(.medium)
                    Text(item.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(item.tracks) tracks")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 8)
    }

    private var manual: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Manual Transfer").font(.headline)
            GroupBox {
                HStack {
                    Text(queued ? "Night Signals.m4a" : "No files queued.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Add Sample File", systemImage: "plus") { queued = true }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .disabled(queued)
                }
                .padding(12)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Storage").fontWeight(.medium)
                    Spacer()
                    Text(connected ? "91.6 GB free of 160 GB" : "No sample device")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.caption)

                if connected {
                    storageBar
                        .accessibilityLabel("64.8 GB audio, 3.6 GB other, 91.6 GB free")

                    HStack(spacing: 12) {
                        storageKey("Audio", color: .blue)
                        storageKey("Other", color: .purple)
                        storageKey("Free", color: .secondary.opacity(0.22))
                    }
                }
            }

            Button(actionTitle, systemImage: "arrow.triangle.2.circlepath", action: showPlan)
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .disabled(!connected || (management == .manual && !queued))
                .help("Review the simulated \(actionTitle.lowercased()) plan")
        }
    }

    private var storageBar: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                Rectangle().fill(.blue)
                    .frame(width: geometry.size.width * 0.405)
                Rectangle().fill(.purple)
                    .frame(width: geometry.size.width * 0.0225)
                Rectangle().fill(.secondary.opacity(0.22))
            }
            .clipShape(.capsule)
        }
        .frame(height: 8)
        .accessibilityElement()
    }

    private func storageKey(_ title: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }

    private func showPlan() {
        let manual = management == .manual
        let selectedTracks = albums.filter { albumSelection.contains($0.id) }.map(\.tracks).reduce(0, +)
        plan = BetaSyncPlan(manual: manual, tracks: manual ? 1 : selectedTracks, playlists: playlistSelection.count)
    }
}

private struct SampleItem: Identifiable {
    let id: String
    let detail: String
    let tracks: Int
    let tint: Color

    init(_ id: String, detail: String, tracks: Int, tint: Color) {
        self.id = id
        self.detail = detail
        self.tracks = tracks
        self.tint = tint
    }
}
